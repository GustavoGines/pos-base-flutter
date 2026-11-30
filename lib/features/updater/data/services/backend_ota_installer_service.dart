import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'win32_silent_process.dart';

/// Resultado estructurado de la instalación interna de Backend OTA (Fase 2).
class BackendOtaInstallResult {
  final bool success;
  final bool uacCancelled;
  final int? win32ErrorCode;
  final String? errorDetail;
  final String fullLog;

  const BackendOtaInstallResult({
    required this.success,
    this.uacCancelled = false,
    this.win32ErrorCode,
    this.errorDetail,
    required this.fullLog,
  });
}

/// Callback de progreso en vivo hacia `UpdateDialog`.
typedef BackendOtaProgressCallback = void Function({
  required double progress,
  required String status,
  required String recentLog,
});

/// Runner inyectable de procesos ocultos para pruebas unitarias deterministas.
typedef HiddenProcessRunner = Future<SilentProcessResult> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
  Duration timeout,
});

/// Runner inyectable de comandos elevados puntuales (`schtasks`) para pruebas unitarias.
typedef ElevatedCmdRunner = Future<ElevatedLaunchResult> Function(
  String cmdCommand, {
  String? workingDirectory,
});

/// Servicio interno de actualización OTA de **Backend (Fase 2)** que corre 100% dentro de
/// `Sistema_POS.exe` sin invocar `updater.exe` ni scripts `.ps1` / `powershell.exe`:
/// - Descompresión y extracción diferencial rápida en un `Isolate` secundario (60fps UI).
/// - Ejecución silenciosa `CREATE_NO_WINDOW` de `php.exe`, `mysqldump.exe` y `schtasks.exe`.
/// - 0 prompts UAC adicionales cuando `Sistema_POS.exe` ya viene elevado tras Fase 1;
///   fallback puntual con `ShellExecuteExW("runas", "C:\Windows\System32\cmd.exe")` solo para
///   `schtasks.exe` cuando se ejecuta manualmente desde una sesión estándar no elevada.
class BackendOtaInstallerService {
  static const List<String> kScheduledTasks = <String>[
    'SistemaPOS_Schedule',
    'SistemaPOS_Queue',
    'SistemaPOS_Reverb',
  ];

  static const List<String> kScheduledTasksStartOrder = <String>[
    'SistemaPOS_Reverb',
    'SistemaPOS_Queue',
    'SistemaPOS_Schedule',
  ];

  final HiddenProcessRunner _runHidden;
  final ElevatedCmdRunner _runElevatedCmd;
  final bool Function() _isProcessElevated;
  final String? _programDataDirOverride;

  BackendOtaInstallerService({
    HiddenProcessRunner? hiddenRunner,
    ElevatedCmdRunner? elevatedCmdRunner,
    bool Function()? isProcessElevated,
    String? programDataDir,
  })  : _runHidden = hiddenRunner ?? Win32SilentProcess.runHidden,
        _runElevatedCmd = elevatedCmdRunner ?? _defaultElevatedCmdRunner,
        _isProcessElevated =
            isProcessElevated ?? Win32SilentProcess.isCurrentProcessElevated,
        _programDataDirOverride = programDataDir;

  static Future<ElevatedLaunchResult> _defaultElevatedCmdRunner(
    String cmdCommand, {
    String? workingDirectory,
  }) {
    final sysRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final cmdExe = p.join(sysRoot, 'System32', 'cmd.exe');
    return Win32SilentProcess.runElevated(
      executable: cmdExe,
      parameters: '/d /s /c "$cmdCommand"',
      workingDirectory: workingDirectory,
      showCmd: 0, // SW_HIDE
      waitForExit: true,
    );
  }

  /// Resuelve `php.exe` priorizando `[php] Version=` en `C:\laragon\usr\laragon.ini`,
  /// luego `C:\laragon\bin\php\*\php.exe` y finalmente `php` en `PATH`.
  static String resolvePhpExecutable({String laragonRoot = r'C:\laragon'}) {
    try {
      final iniFile = File(p.join(laragonRoot, 'usr', 'laragon.ini'));
      if (iniFile.existsSync()) {
        String section = '';
        for (final raw in iniFile.readAsLinesSync()) {
          final line = raw.trim();
          if (line.isEmpty || line.startsWith(';') || line.startsWith('#')) {
            continue;
          }
          if (line.startsWith('[') && line.endsWith(']')) {
            section = line.toLowerCase();
            continue;
          }
          if (section == '[php]') {
            final eq = line.indexOf('=');
            if (eq > 0 &&
                line.substring(0, eq).trim().toLowerCase() == 'version') {
              final verDir = line.substring(eq + 1).trim();
              if (verDir.isNotEmpty) {
                final candidate =
                    File(p.join(laragonRoot, 'bin', 'php', verDir, 'php.exe'));
                if (candidate.existsSync()) {
                  return candidate.path;
                }
              }
            }
          }
        }
      }

      final phpBase = Directory(p.join(laragonRoot, 'bin', 'php'));
      if (phpBase.existsSync()) {
        final dirs = phpBase.listSync().whereType<Directory>().toList()
          ..sort((a, b) => b.path.compareTo(a.path));
        for (final dir in dirs) {
          final candidate = File(p.join(dir.path, 'php.exe'));
          if (candidate.existsSync()) {
            return candidate.path;
          }
        }
      }
    } catch (_) {}
    return 'php';
  }

  /// Purga con `dart:io` puro todos los archivos `.php` y `.tmp` en `<targetDir>/bootstrap/cache/`
  /// (conservando `.gitignore`) y `<targetDir>/storage/framework/ota_cache_stamp.txt` ANTES de `artisan`.
  static int purgeBackendBootstrapCacheSync(String targetDir) {
    int deleted = 0;
    try {
      final cacheDir = Directory(p.join(targetDir, 'bootstrap', 'cache'));
      if (cacheDir.existsSync()) {
        for (final entity in cacheDir.listSync(followLinks: false)) {
          if (entity is! File) continue;
          final name = p.basename(entity.path).toLowerCase();
          if (name == '.gitignore') continue;
          if (name.endsWith('.php') || name.endsWith('.tmp')) {
            try {
              entity.deleteSync();
              deleted++;
            } catch (_) {}
          }
        }
      }
      final stampFile = File(
        p.join(targetDir, 'storage', 'framework', 'ota_cache_stamp.txt'),
      );
      if (stampFile.existsSync()) {
        try {
          stampFile.deleteSync();
          deleted++;
        } catch (_) {}
      }
    } catch (_) {}
    return deleted;
  }

  /// Saneamiento idempotente de `.env` preservando intactos `APP_KEY`, `DB_*`, `APP_URL`, etc.
  static int ensureBackendEnvVariablesSync(String targetDir) {
    final envFile = File(p.join(targetDir, '.env'));
    if (!envFile.existsSync()) return 0;

    try {
      var content = envFile.readAsStringSync();
      int changesCount = 0;

      const legacyPromotions = <String, Map<String, String>>{
        'BROADCAST_CONNECTION': {'log': 'reverb', 'null': 'reverb'},
        'QUEUE_CONNECTION': {'sync': 'database'},
        'APP_LOCALE': {'en': 'es'},
        'LICENSE_SERVER_URL': {
          'http://pos-license-server.test':
              'https://pos-license-server-2jma.onrender.com',
        },
        'RESCUE_MIGRATE_SECRET': {
          'your-secret-token-here': 'pos-rescue-2026-GGLabs',
        },
      };

      for (final promo in legacyPromotions.entries) {
        final key = promo.key;
        for (final rule in promo.value.entries) {
          final escapedKey = RegExp.escape(key);
          final escapedOld = RegExp.escape(rule.key);
          final lineRegex = RegExp(
            '^(\\s*$escapedKey\\s*=\\s*)(?:"$escapedOld"|\'$escapedOld\'|$escapedOld)\\s*\$',
            multiLine: true,
          );
          if (lineRegex.hasMatch(content)) {
            content = content.replaceAllMapped(
              lineRegex,
              (m) => '${m.group(1)}${rule.value}',
            );
            changesCount++;
          }
        }
      }

      const requiredDefaults = <String, String>{
        'APP_LOCALE': 'es',
        'QUEUE_CONNECTION': 'database',
        'BROADCAST_CONNECTION': 'reverb',
        'REVERB_APP_ID': '110434',
        'REVERB_APP_KEY': 'kz786cdfeldnzispymxq',
        'REVERB_APP_SECRET': 'eizqkp4itcvqit97npqn',
        'REVERB_HOST': '127.0.0.1',
        'REVERB_PORT': '8080',
        'REVERB_SCHEME': 'http',
        'VITE_REVERB_APP_KEY': r'"${REVERB_APP_KEY}"',
        'VITE_REVERB_HOST': r'"${REVERB_HOST}"',
        'VITE_REVERB_PORT': r'"${REVERB_PORT}"',
        'VITE_REVERB_SCHEME': r'"${REVERB_SCHEME}"',
        'LICENSE_SERVER_URL': 'https://pos-license-server-2jma.onrender.com',
        'RESCUE_MIGRATE_SECRET': 'pos-rescue-2026-GGLabs',
      };

      final missingLines = <String>[];
      for (final entry in requiredDefaults.entries) {
        final regex = RegExp(
          r'^\s*' + RegExp.escape(entry.key) + r'\s*=',
          multiLine: true,
        );
        if (!regex.hasMatch(content)) {
          missingLines.add('${entry.key}=${entry.value}');
          changesCount++;
        }
      }

      if (changesCount == 0) return 0;

      if (missingLines.isNotEmpty) {
        final sep = content.endsWith('\n') ? '' : '\n';
        content = [
          '$content$sep# Variables agregadas automáticamente por Caja4U OTA',
          ...missingLines,
          '',
        ].join('\n');
      }

      envFile.writeAsStringSync(content, flush: true);
      return changesCount;
    } catch (_) {
      return 0;
    }
  }

  static bool _looksLikeAccessDenied(SilentProcessResult res) {
    if (res.exitCode == 0) return false;
    final combined = '${res.stdout}\n${res.stderr}'.toLowerCase();
    return combined.contains('acceso denegado') ||
        combined.contains('access is denied') ||
        combined.contains('0x80070005');
  }

  /// Ejecuta de principio a fin la actualización atómica del Servidor Local (Fase 2).
  Future<BackendOtaInstallResult> installBackendUpdate({
    required String zipPath,
    required String targetDir,
    required String targetVersion,
    String? incomingVendorHash,
    String? installPathForCleanup,
    BackendOtaProgressCallback? onProgress,
  }) async {
    final logLines = <String>[];
    final logFile = File(p.join(targetDir, 'updater_log.txt'));
    File? historyFile;
    try {
      if (Platform.isWindows || _programDataDirOverride != null) {
        final progData = _programDataDirOverride ??
            Platform.environment['ProgramData'] ??
            r'C:\ProgramData';
        final histDir = Directory(p.join(progData, 'Dev4U', 'Caja4U', 'logs'));
        histDir.createSync(recursive: true);
        historyFile = File(p.join(histDir.path, 'updater_history.log'));
      }
    } catch (_) {}

    String tsNow() {
      final n = DateTime.now();
      String p2(int v) => v.toString().padLeft(2, '0');
      return '${p2(n.hour)}:${p2(n.minute)}:${p2(n.second)}.${n.millisecond.toString().padLeft(3, '0')}';
    }

    try {
      final header = [
        '=' * 60,
        'Caja4U — Actualizador Interno de Servidor Local (v2.2.7+)',
        'Fecha/Hora : ${DateTime.now()}',
        'Versión    : $targetVersion',
        'ZIP        : $zipPath',
        'Destino    : $targetDir',
        '=' * 60,
        '',
      ].join('\n');
      logFile.writeAsStringSync(header, mode: FileMode.write);
      historyFile?.writeAsStringSync('\n$header', mode: FileMode.append);
    } catch (_) {}

    double lastProgress = 0.02;
    String lastStatus = 'Preparando actualización del Servidor Local...';

    void emitLog(
      String msg, {
      bool isError = false,
      double? progress,
      String? status,
    }) {
      final prefix = isError ? '[ERROR]' : '[INFO ]';
      final line = '$prefix [${tsNow()}] $msg';
      logLines.add(line);
      try {
        logFile.writeAsStringSync('$line\n', mode: FileMode.append);
      } catch (_) {}
      try {
        historyFile?.writeAsStringSync('$line\n', mode: FileMode.append);
      } catch (_) {}
      if (progress != null) lastProgress = progress;
      if (status != null) lastStatus = status;
      if (onProgress != null) {
        final tail = logLines.length > 14
            ? logLines.sublist(logLines.length - 14)
            : logLines;
        onProgress(
          progress: lastProgress,
          status: lastStatus,
          recentLog: tail.join('\n'),
        );
      }
    }

    final zipFile = File(zipPath);
    if (!zipFile.existsSync()) {
      emitLog('El paquete ZIP no existe en $zipPath', isError: true);
      return BackendOtaInstallResult(
        success: false,
        errorDetail: 'No se encontró el paquete descargado ($zipPath).',
        fullLog: logLines.join('\n'),
      );
    }

    final phpExe = resolvePhpExecutable();
    final phpDir = phpExe != 'php' ? p.dirname(phpExe) : '';
    final Map<String, String> phpEnv = <String, String>{
      if (phpDir.isNotEmpty)
        'PATH': '$phpDir;${Platform.environment['PATH'] ?? ''}',
    };
    emitLog('PHP detectado para CLI: $phpExe');

    bool tasksTouched = false;
    bool requiresElevatedSchtasks = false;
    bool migrationSucceeded = false;
    String? errorDetail;

    try {
      // ── a) Suspender temporalmente tareas programadas y workers ───────────
      emitLog(
        'Deteniendo temporalmente tareas en segundo plano (Schedule / Queue / Reverb)...',
        progress: 0.05,
        status: 'Deteniendo servicios en segundo plano...',
      );

      final artisanPath = p.join(targetDir, 'artisan');
      if (File(artisanPath).existsSync()) {
        for (final sig in const ['queue:restart', 'reverb:restart']) {
          try {
            await _runHidden(
              phpExe,
              [artisanPath, sig],
              workingDirectory: targetDir,
              environment: phpEnv.isNotEmpty ? phpEnv : null,
              timeout: const Duration(seconds: 15),
            );
          } catch (_) {}
        }
      }

      // Sondear primero directamente con CREATE_NO_WINDOW (0 UAC cuando Sistema_POS.exe ya viene elevado)
      final probeDisable = await _runHidden(
        'schtasks',
        ['/Change', '/TN', 'SistemaPOS_Schedule', '/Disable'],
        timeout: const Duration(seconds: 15),
      );

      if (_looksLikeAccessDenied(probeDisable) && !_isProcessElevated()) {
        requiresElevatedSchtasks = true;
        emitLog(
          'Sesión estándar detectada para tareas programadas — solicitando autorización puntual para schtasks.exe...',
          status: 'Aceptá el permiso de Administrador para pausar tareas...',
        );
        final stopBatch = [
          for (final t in kScheduledTasks)
            'schtasks /Change /TN $t /Disable >nul 2>&1',
          for (final t in kScheduledTasks) 'schtasks /End /TN $t >nul 2>&1',
          'taskkill /F /IM php-win.exe /T >nul 2>&1',
          'exit /b 0',
        ].join(' & ');

        final elevRes = await _runElevatedCmd(
          stopBatch,
          workingDirectory: targetDir,
        );
        if (!elevRes.launched) {
          if (elevRes.uacCancelled) {
            emitLog(
              'Permiso de Administrador (UAC) cancelado por el usuario (Win32 code=1223).',
              isError: true,
            );
            return BackendOtaInstallResult(
              success: false,
              uacCancelled: true,
              win32ErrorCode: Win32SilentProcess.kErrorCancelled,
              errorDetail:
                  'Se canceló el permiso de Administrador (UAC). Aceptá el permiso al reintentar.',
              fullLog: logLines.join('\n'),
            );
          }
          emitLog(
            'No se pudo elevar schtasks.exe (Win32 code=${elevRes.win32ErrorCode}).',
            isError: true,
          );
          return BackendOtaInstallResult(
            success: false,
            win32ErrorCode: elevRes.win32ErrorCode,
            errorDetail:
                'Error Win32 ${elevRes.win32ErrorCode} al preparar tareas programadas.',
            fullLog: logLines.join('\n'),
          );
        }
        tasksTouched = true;
        emitLog('Tareas en segundo plano pausadas correctamente (elevación puntual).');
      } else {
        tasksTouched = true;
        if (probeDisable.exitCode == 0) {
          emitLog('  schtasks /Disable SistemaPOS_Schedule: OK (token directo sin UAC extra)');
        }
        for (final taskName in const ['SistemaPOS_Queue', 'SistemaPOS_Reverb']) {
          final r = await _runHidden(
            'schtasks',
            ['/Change', '/TN', taskName, '/Disable'],
            timeout: const Duration(seconds: 15),
          );
          if (r.exitCode == 0) {
            emitLog('  schtasks /Disable $taskName: OK');
          }
        }
        for (final taskName in kScheduledTasks) {
          await _runHidden(
            'schtasks',
            ['/End', '/TN', taskName],
            timeout: const Duration(seconds: 10),
          );
        }
        await _runHidden(
          'taskkill',
          ['/F', '/IM', 'php-win.exe', '/T'],
          timeout: const Duration(seconds: 10),
        );
      }

      await Future<void>.delayed(const Duration(milliseconds: 900));

      // Leer vendor_hash previo local si existe para acelerar vendor/ sin cambios
      String? previousVendorHash;
      for (final mName in const ['ota_backend_manifest.json', '.ota_manifest.json']) {
        try {
          final mf = File(p.join(targetDir, mName));
          if (mf.existsSync()) {
            final decoded = jsonDecode(mf.readAsStringSync());
            if (decoded is Map<String, dynamic>) {
              final vh = decoded['vendor_hash']?.toString().trim();
              if (vh != null && vh.isNotEmpty) {
                previousVendorHash = vh;
                break;
              }
            }
          }
        } catch (_) {}
      }

      // ── b) Extracción diferencial en Isolate secundario (60fps UI) ────────
      emitLog(
        'Iniciando verificación y extracción diferencial en segundo plano...',
        progress: 0.10,
        status: 'Extrayendo archivos del Servidor Local...',
      );

      final extractionResult = await _runExtractionInIsolate(
        zipPath: zipPath,
        targetDir: targetDir,
        previousVendorHash: previousVendorHash,
        incomingVendorHash: incomingVendorHash,
        onIsolateEvent: (int processed, int total, int extracted, int unchanged, String line) {
          final frac = total > 0 ? (processed / total).clamp(0.0, 1.0) : 0.0;
          emitLog(
            line,
            progress: 0.10 + (frac * 0.52),
            status: 'Instalando paquete del servidor ($processed / $total)...',
          );
        },
      );

      if (!extractionResult.extractionOk) {
        errorDetail =
            extractionResult.errorMessage ?? 'Falló la extracción diferencial del paquete.';
        emitLog(errorDetail, isError: true);
        return BackendOtaInstallResult(
          success: false,
          errorDetail: errorDetail,
          fullLog: logLines.join('\n'),
        );
      }

      emitLog(
        'Extracción completada: ${extractionResult.filesExtracted} actualizados/nuevos, '
        '${extractionResult.filesUnchanged} sin cambios.',
        progress: 0.64,
        status: 'Preparando Base de Datos y entorno...',
      );

      // ── c) Respaldo automático de BD con mysqldump (soporta DB_PASSWORD= vacío) ──
      await _createPreMigrationBackup(
        targetDir: targetDir,
        version: targetVersion,
        emitLog: emitLog,
      );

      // ── d) Saneamiento idempotente de variables .env ──────────────────────
      final envChanges = ensureBackendEnvVariablesSync(targetDir);
      if (envChanges > 0) {
        emitLog('Saneamiento .env completado ($envChanges ajuste(s) aplicado(s)).');
      }

      // ── e) CRÍTICO ANTES DE ARTISAN: Purgar bootstrap/cache/*.php y *.tmp ─
      final purgedCount = purgeBackendBootstrapCacheSync(targetDir);
      emitLog(
        'Manifiestos previos de bootstrap/cache eliminados antes de ejecutar artisan ($purgedCount archivo(s)).',
        progress: 0.70,
        status: 'Limpiando cachés previas del servidor...',
      );

      // ── f) Ejecutar secuencia Artisan oculta (CREATE_NO_WINDOW) ───────────
      final artisanCommands = <({List<String> args, String label, double prog, bool allowAlreadyExists})>[
        (
          args: [artisanPath, 'optimize:clear'],
          label: 'Limpiando cachés del framework (optimize:clear)...',
          prog: 0.74,
          allowAlreadyExists: false,
        ),
        (
          args: [artisanPath, 'package:discover', '--ansi'],
          label: 'Descubriendo paquetes de producción (package:discover)...',
          prog: 0.80,
          allowAlreadyExists: false,
        ),
        (
          args: [artisanPath, 'migrate', '--force'],
          label: 'Sincronizando migraciones de Base de Datos (migrate --force)...',
          prog: 0.88,
          allowAlreadyExists: false,
        ),
        (
          args: [artisanPath, 'storage:link'],
          label: 'Verificando enlace público de archivos (storage:link)...',
          prog: 0.93,
          allowAlreadyExists: true,
        ),
      ];

      bool artisanFailed = false;
      for (final step in artisanCommands) {
        final cmdName = 'artisan ${step.args.sublist(1).join(' ')}';
        emitLog(
          'Ejecutando: $cmdName',
          progress: step.prog,
          status: step.label,
        );

        final res = await _runHidden(
          phpExe,
          step.args,
          workingDirectory: targetDir,
          environment: phpEnv.isNotEmpty ? phpEnv : null,
          timeout: const Duration(minutes: 8),
        );

        final outTrim = res.stdout.trim();
        final errTrim = res.stderr.trim();
        if (outTrim.isNotEmpty) {
          emitLog('  STDOUT: $outTrim');
        }
        if (errTrim.isNotEmpty && res.exitCode != 0) {
          emitLog('  STDERR: $errTrim', isError: !step.allowAlreadyExists);
        }

        if (res.exitCode != 0) {
          final combinedLower = '$outTrim $errTrim'.toLowerCase();
          final isLinkAlreadyExists = step.allowAlreadyExists &&
              (combinedLower.contains('already exists') ||
                  combinedLower.contains('ya existe') ||
                  FileSystemEntity.typeSync(
                        p.join(targetDir, 'public', 'storage'),
                        followLinks: false,
                      ) !=
                      FileSystemEntityType.notFound);
          if (isLinkAlreadyExists) {
            emitLog('  $cmdName: enlace public/storage ya existente (OK).');
          } else {
            artisanFailed = true;
            errorDetail =
                'Falló "$cmdName" (código ${res.exitCode}). Revisá el log para más detalle.';
            emitLog('  $cmdName retornó exitCode=${res.exitCode}', isError: true);
            break;
          }
        } else {
          emitLog('  $cmdName: OK');
        }
      }

      if (artisanFailed) {
        emitLog(
          'Se omitió la actualización de public/version.txt debido al error anterior (permite reintentar de forma segura).',
          isError: true,
        );
        return BackendOtaInstallResult(
          success: false,
          errorDetail: errorDetail,
          fullLog: logLines.join('\n'),
        );
      }

      // ── g) Commit atómico final: podar obsoletos, escribir version.txt y manifiesto ──
      final pruned = _pruneObsoleteAndWriteManifestSync(
        targetDir: targetDir,
        newManifestBytes: extractionResult.newManifestBytes,
        targetVersion: targetVersion,
        incomingVendorHash: incomingVendorHash,
      );
      if (pruned > 0) {
        emitLog('Limpieza OTA: $pruned archivo(s) obsoleto(s) eliminado(s).');
      }

      final versionTxtFile = File(p.join(targetDir, 'public', 'version.txt'));
      versionTxtFile.createSync(recursive: true);
      final versionBytes = extractionResult.deferredVersionTxtBytes;
      final finalVersionText = (versionBytes != null && versionBytes.isNotEmpty)
          ? utf8.decode(versionBytes).trim()
          : targetVersion.trim();
      versionTxtFile.writeAsStringSync('$finalVersionText\n', flush: true);
      emitLog(
        'public/version.txt actualizado a $finalVersionText.',
        progress: 0.97,
        status: 'Reactivando servicios en segundo plano...',
      );

      // Limpiar ZIP temporal y archivos de estado pendientes
      try {
        if (zipFile.existsSync()) zipFile.deleteSync();
      } catch (_) {}
      if (installPathForCleanup != null && installPathForCleanup.isNotEmpty) {
        for (final name in const ['ota_pending.json', 'ota_result.txt']) {
          try {
            final f = File(p.join(installPathForCleanup, name));
            if (f.existsSync()) f.deleteSync();
          } catch (_) {}
        }
      }
      try {
        final oldBackendRes = File(p.join(targetDir, 'ota_result.txt'));
        if (oldBackendRes.existsSync()) oldBackendRes.deleteSync();
      } catch (_) {}

      migrationSucceeded = true;
      emitLog('✅ Actualización del Servidor Local completada exitosamente.');
      return BackendOtaInstallResult(
        success: true,
        fullLog: logLines.join('\n'),
      );
    } catch (e) {
      emitLog('Excepción inesperada en BackendOtaInstallerService: $e', isError: true);
      return BackendOtaInstallResult(
        success: false,
        errorDetail: e.toString(),
        fullLog: logLines.join('\n'),
      );
    } finally {
      // ── h) Bloque finally garantizado: reactivar e iniciar tareas BG ──────
      if (tasksTouched) {
        emitLog('Reactivando tareas en segundo plano (Reverb / Queue / Schedule)...');
        final bgBat = File(p.join(targetDir, 'instalar_tareas_bg.bat'));

        if (requiresElevatedSchtasks) {
          final restoreCmds = <String>[
            for (final t in kScheduledTasks)
              'schtasks /Change /TN $t /Enable >nul 2>&1',
            if (migrationSucceeded && bgBat.existsSync())
              'call "${bgBat.path}" >nul 2>&1',
            for (final t in kScheduledTasksStartOrder)
              'schtasks /Run /TN $t >nul 2>&1',
            'exit /b 0',
          ].join(' & ');
          try {
            await _runElevatedCmd(restoreCmds, workingDirectory: targetDir);
          } catch (_) {}
        } else {
          for (final t in kScheduledTasks) {
            try {
              await _runHidden(
                'schtasks',
                ['/Change', '/TN', t, '/Enable'],
                timeout: const Duration(seconds: 15),
              );
            } catch (_) {}
          }

          bool startedByBat = false;
          if (migrationSucceeded && bgBat.existsSync()) {
            try {
              final batRes = await _runHidden(
                'cmd.exe',
                ['/d', '/c', bgBat.path],
                workingDirectory: targetDir,
                environment: phpEnv.isNotEmpty ? phpEnv : null,
                timeout: const Duration(seconds: 45),
              );
              if (batRes.exitCode == 0) {
                startedByBat = true;
                emitLog('  instalar_tareas_bg.bat ejecutado correctamente.');
              }
            } catch (_) {}
          }

          if (!startedByBat) {
            for (final t in kScheduledTasksStartOrder) {
              try {
                await _runHidden(
                  'schtasks',
                  ['/Run', '/TN', t],
                  timeout: const Duration(seconds: 15),
                );
              } catch (_) {}
            }
          }
        }
      }
    }
  }

  Future<void> _createPreMigrationBackup({
    required String targetDir,
    required String version,
    required void Function(String msg, {bool isError, double? progress, String? status})
        emitLog,
  }) async {
    try {
      String dbName = 'sistema_pos';
      String dbUser = 'root';
      String dbPass = '';
      String dbHost = '127.0.0.1';
      String dbPort = '3306';

      final envFile = File(p.join(targetDir, '.env'));
      if (envFile.existsSync()) {
        for (final raw in envFile.readAsLinesSync()) {
          final line = raw.trim();
          if (line.isEmpty || line.startsWith('#')) continue;
          final eq = line.indexOf('=');
          if (eq <= 0) continue;
          final k = line.substring(0, eq).trim();
          var v = line.substring(eq + 1).trim();
          if ((v.startsWith('"') && v.endsWith('"')) ||
              (v.startsWith("'") && v.endsWith("'"))) {
            v = v.substring(1, v.length - 1);
          }
          if (k == 'DB_DATABASE' && v.isNotEmpty) dbName = v;
          if (k == 'DB_USERNAME' && v.isNotEmpty) dbUser = v;
          if (k == 'DB_PASSWORD') dbPass = v;
          if (k == 'DB_HOST' && v.isNotEmpty) dbHost = v;
          if (k == 'DB_PORT' && v.isNotEmpty) dbPort = v;
        }
      }

      String? mysqldumpExe;
      final mysqlBase = Directory(r'C:\laragon\bin\mysql');
      if (mysqlBase.existsSync()) {
        final dirs = mysqlBase.listSync().whereType<Directory>().toList()
          ..sort((a, b) => b.path.compareTo(a.path));
        for (final dir in dirs) {
          final candidate = File(p.join(dir.path, 'bin', 'mysqldump.exe'));
          if (candidate.existsSync()) {
            mysqldumpExe = candidate.path;
            break;
          }
        }
      }
      if (mysqldumpExe == null) {
        emitLog('mysqldump.exe no localizado — se omite backup previo.');
        return;
      }

      final progData = _programDataDirOverride ??
          Platform.environment['ProgramData'] ??
          r'C:\ProgramData';
      Directory backupDir =
          Directory(p.join(progData, 'Dev4U', 'Caja4U', 'backups'));
      try {
        backupDir.createSync(recursive: true);
      } catch (_) {
        backupDir = Directory(p.join(targetDir, 'storage', 'app', 'backups'))
          ..createSync(recursive: true);
      }

      if (envFile.existsSync()) {
        try {
          envFile.copySync(p.join(backupDir.path, '.env.backup'));
        } catch (_) {}
      }

      final n = DateTime.now();
      String p2(int v) => v.toString().padLeft(2, '0');
      final ts =
          '${n.year}${p2(n.month)}${p2(n.day)}_${p2(n.hour)}${p2(n.minute)}${p2(n.second)}';
      final safeVer = version.replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '_');
      final dumpPath = p.join(backupDir.path, 'pre_ota_v${safeVer}_$ts.sql');

      final args = <String>[
        '-h',
        dbHost,
        '-P',
        dbPort,
        '-u',
        dbUser,
        if (dbPass.isNotEmpty) '-p$dbPass',
        '--single-transaction',
        '--routines',
        '--triggers',
        '--result-file=$dumpPath',
        dbName,
      ];

      emitLog(
        'Generando respaldo preventivo de BD ($dbName)...',
        progress: 0.66,
        status: 'Respaldando Base de Datos local...',
      );
      final dumpRes = await _runHidden(
        mysqldumpExe,
        args,
        timeout: const Duration(minutes: 4),
      );
      final dumpFile = File(dumpPath);
      if (dumpRes.exitCode == 0 &&
          dumpFile.existsSync() &&
          dumpFile.lengthSync() > 0) {
        final mb = (dumpFile.lengthSync() / 1024 / 1024).toStringAsFixed(2);
        emitLog('  ✓ Respaldo de BD completado ($mb MB).');
        final dumps = backupDir
            .listSync()
            .whereType<File>()
            .where((f) =>
                p.basename(f.path).startsWith('pre_ota_') &&
                f.path.endsWith('.sql'))
            .toList()
          ..sort(
              (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
        if (dumps.length > 10) {
          for (final old in dumps.sublist(10)) {
            try {
              old.deleteSync();
            } catch (_) {}
          }
        }
      } else {
        emitLog(
          '  Advertencia: mysqldump retornó exitCode=${dumpRes.exitCode} (${dumpRes.stderr.trim()})',
        );
      }
    } catch (e) {
      emitLog('  Advertencia generando respaldo previo de BD: $e');
    }
  }

  static Future<_IsolateExtractionResponse> _runExtractionInIsolate({
    required String zipPath,
    required String targetDir,
    required String? previousVendorHash,
    required String? incomingVendorHash,
    required void Function(
      int processed,
      int total,
      int extracted,
      int unchanged,
      String line,
    ) onIsolateEvent,
  }) async {
    final receivePort = ReceivePort();
    final completer = Completer<_IsolateExtractionResponse>();

    late final StreamSubscription<dynamic> sub;
    sub = receivePort.listen((dynamic message) {
      if (message is Map) {
        final type = message['type'];
        if (type == 'progress') {
          onIsolateEvent(
            message['processed'] as int,
            message['total'] as int,
            message['extracted'] as int,
            message['unchanged'] as int,
            message['line'] as String,
          );
        } else if (type == 'done') {
          if (!completer.isCompleted) {
            completer.complete(
              _IsolateExtractionResponse(
                extractionOk: message['ok'] as bool,
                filesExtracted: message['extracted'] as int,
                filesUnchanged: message['unchanged'] as int,
                filesSkipped: message['skipped'] as int,
                errorMessage: message['error'] as String?,
                deferredVersionTxtBytes:
                    message['versionBytes'] as Uint8List?,
                newManifestBytes: message['manifestBytes'] as Uint8List?,
              ),
            );
          }
          sub.cancel();
          receivePort.close();
        }
      }
    });

    try {
      await Isolate.spawn<_IsolateExtractionRequest>(
        _backendExtractionIsolateMain,
        _IsolateExtractionRequest(
          sendPort: receivePort.sendPort,
          zipPath: zipPath,
          targetDir: targetDir,
          previousVendorHash: previousVendorHash,
          incomingVendorHash: incomingVendorHash,
        ),
      );
    } catch (e) {
      await sub.cancel();
      receivePort.close();
      return _IsolateExtractionResponse(
        extractionOk: false,
        filesExtracted: 0,
        filesUnchanged: 0,
        filesSkipped: 1,
        errorMessage: 'No se pudo iniciar Isolate de extracción: $e',
      );
    }

    return completer.future;
  }

  static int _pruneObsoleteAndWriteManifestSync({
    required String targetDir,
    required Uint8List? newManifestBytes,
    required String targetVersion,
    required String? incomingVendorHash,
  }) {
    if (newManifestBytes == null || newManifestBytes.isEmpty) return 0;

    Map<String, dynamic> newManifest;
    try {
      final decoded = jsonDecode(utf8.decode(newManifestBytes));
      if (decoded is! Map<String, dynamic>) return 0;
      newManifest = decoded;
    } catch (_) {
      return 0;
    }

    final rawFiles = newManifest['files'];
    if (rawFiles is! List) return 0;

    final scope =
        (newManifest['scope']?.toString().trim().toLowerCase() ?? 'full');
    final isAppScope = scope == 'app';

    final newNormalized = <String>[];
    final newLowerSet = <String>{};
    for (final item in rawFiles) {
      if (item is! String) continue;
      final norm = _normalizeRelPath(item);
      if (norm.isEmpty) continue;
      newNormalized.add(norm);
      newLowerSet.add(norm.toLowerCase());
    }

    File? prevFile;
    for (final candidateName in const ['ota_backend_manifest.json', '.ota_manifest.json']) {
      final f = File(p.join(targetDir, candidateName));
      if (f.existsSync()) {
        prevFile = f;
        break;
      }
    }

    int deletedCount = 0;
    String? previousVendorHash;
    final preservedVendorFiles = <String>[];

    if (prevFile != null) {
      try {
        final prevDecoded = jsonDecode(prevFile.readAsStringSync());
        if (prevDecoded is Map<String, dynamic>) {
          previousVendorHash = prevDecoded['vendor_hash']?.toString();
          if (prevDecoded['files'] is List) {
            for (final rawOld in (prevDecoded['files'] as List)) {
              if (rawOld is! String) continue;
              final normOld = _normalizeRelPath(rawOld);
              if (normOld.isEmpty) continue;
              final lowerOld = normOld.toLowerCase();

              final isVendorOutsideComposer = lowerOld.startsWith('vendor/') &&
                  !lowerOld.startsWith('vendor/composer/');
              if (isAppScope && isVendorOutsideComposer) {
                preservedVendorFiles.add(normOld);
                continue;
              }

              if (!newLowerSet.contains(lowerOld) &&
                  !_isProtectedBackendPath(normOld) &&
                  _isSafeRelPath(targetDir, normOld)) {
                final f = File(p.join(targetDir, normOld));
                if (f.existsSync()) {
                  try {
                    f.deleteSync();
                    deletedCount++;
                  } catch (_) {}
                }
              }
            }
          }
        }
      } catch (_) {}
    }

    final manifestVendorHash = newManifest['vendor_hash']?.toString().trim();
    final effectiveVendorHash =
        (incomingVendorHash != null && incomingVendorHash.trim().isNotEmpty)
            ? incomingVendorHash.trim()
            : ((manifestVendorHash != null && manifestVendorHash.isNotEmpty)
                ? manifestVendorHash
                : previousVendorHash);

    final manifestToSave = <String, dynamic>{
      'version': newManifest['version'] ?? targetVersion,
      'component': 'backend',
      'scope': isAppScope && preservedVendorFiles.isNotEmpty ? 'full' : scope,
      if (newManifest['channel'] != null) 'channel': newManifest['channel'],
      if (effectiveVendorHash != null && effectiveVendorHash.isNotEmpty)
        'vendor_hash': effectiveVendorHash,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
      'files': <String>[...newNormalized, ...preservedVendorFiles],
    };

    final encoded = jsonEncode(manifestToSave);
    for (final outName in const ['ota_backend_manifest.json', '.ota_manifest.json']) {
      try {
        File(p.join(targetDir, outName)).writeAsStringSync(encoded, flush: true);
      } catch (_) {}
    }

    return deletedCount;
  }
}

class _IsolateExtractionRequest {
  final SendPort sendPort;
  final String zipPath;
  final String targetDir;
  final String? previousVendorHash;
  final String? incomingVendorHash;

  const _IsolateExtractionRequest({
    required this.sendPort,
    required this.zipPath,
    required this.targetDir,
    required this.previousVendorHash,
    required this.incomingVendorHash,
  });
}

class _IsolateExtractionResponse {
  final bool extractionOk;
  final int filesExtracted;
  final int filesUnchanged;
  final int filesSkipped;
  final String? errorMessage;
  final Uint8List? deferredVersionTxtBytes;
  final Uint8List? newManifestBytes;

  const _IsolateExtractionResponse({
    required this.extractionOk,
    required this.filesExtracted,
    required this.filesUnchanged,
    required this.filesSkipped,
    this.errorMessage,
    this.deferredVersionTxtBytes,
    this.newManifestBytes,
  });
}

String _normalizeRelPath(String rawPath) {
  var norm = rawPath.trim().replaceAll('\\', '/');
  while (norm.startsWith('./')) {
    norm = norm.substring(2);
  }
  while (norm.startsWith('/')) {
    norm = norm.substring(1);
  }
  while (norm.endsWith('/') && norm.length > 1) {
    norm = norm.substring(0, norm.length - 1);
  }
  return norm;
}

bool _isSafeRelPath(String targetDir, String relativePath) {
  final norm = _normalizeRelPath(relativePath);
  if (norm.isEmpty || norm.contains(':')) return false;
  if (norm.split('/').any((s) => s == '..')) return false;
  final fullPath = p.normalize(p.join(targetDir, norm));
  final normTarget = p.normalize(targetDir);
  return p.equals(normTarget, fullPath) || p.isWithin(normTarget, fullPath);
}

bool _isProtectedBackendPath(String relativePath) {
  final norm = _normalizeRelPath(relativePath).toLowerCase();
  if (norm.isEmpty) return true;
  const exact = <String>{
    '.env',
    '.env.example',
    '.env.backup',
    '.env.production',
    'public/version.txt',
    'updater_log.txt',
    'ota_result.txt',
    'ota_pending.json',
    '.ota_manifest.json',
    'ota_manifest.json',
    'ota_backend_manifest.json',
  };
  if (exact.contains(norm)) return true;
  final base = p.posix.basename(norm);
  if (base == '.env' || base.startsWith('.env.')) return true;
  for (final prefix in const [
    'storage/',
    'public/storage/',
    'public/mobile/',
    'public/hot',
    'bootstrap/cache/',
    '.git/',
  ]) {
    if (norm.startsWith(prefix)) return true;
  }
  if (norm.endsWith('.apk')) return true;
  if (norm.startsWith('database/') &&
      (norm.endsWith('.sqlite') ||
          norm.contains('.sqlite-') ||
          norm.endsWith('.db'))) {
    return true;
  }
  return false;
}

@pragma('vm:entry-point')
void _backendExtractionIsolateMain(_IsolateExtractionRequest req) {
  int filesExtracted = 0;
  int filesUnchanged = 0;
  int filesSkipped = 0;
  Uint8List? deferredVersionTxtBytes;
  Uint8List? newManifestBytes;

  final Archive archive;
  try {
    final zipBytes = File(req.zipPath).readAsBytesSync();
    archive = ZipDecoder().decodeBytes(zipBytes);
  } catch (e) {
    req.sendPort.send({
      'type': 'done',
      'ok': false,
      'extracted': 0,
      'unchanged': 0,
      'skipped': 1,
      'error': 'Error decodificando el archivo ZIP del servidor: $e',
      'versionBytes': null,
      'manifestBytes': null,
    });
    return;
  }

  final int totalEntries = archive.length;
  int processed = 0;
  final String sessionTag = DateTime.now().millisecondsSinceEpoch.toString();
  final Map<String, String> sessionBackups = <String, String>{};
  final List<String> newlyCreatedFiles = <String>[];

  String? effectiveIncomingVendorHash = req.incomingVendorHash?.trim();
  if (effectiveIncomingVendorHash == null ||
      effectiveIncomingVendorHash.isEmpty) {
    try {
      final manifestEntry = archive.findFile('ota_manifest.json') ??
          archive.findFile('.ota_manifest.json');
      if (manifestEntry != null && manifestEntry.isFile) {
        final raw = utf8.decode(manifestEntry.content as List<int>);
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final vh = decoded['vendor_hash']?.toString().trim();
          if (vh != null && vh.isNotEmpty) {
            effectiveIncomingVendorHash = vh;
          }
        }
      }
    } catch (_) {}
  }

  final bool canFastSkipUnchangedVendor = req.previousVendorHash != null &&
      effectiveIncomingVendorHash != null &&
      req.previousVendorHash!.trim().isNotEmpty &&
      req.previousVendorHash!.trim() == effectiveIncomingVendorHash;

  void emitTickIfNeeded({bool force = false}) {
    if (force || (processed > 0 && processed % 450 == 0)) {
      req.sendPort.send({
        'type': 'progress',
        'processed': processed,
        'total': totalEntries,
        'extracted': filesExtracted,
        'unchanged': filesUnchanged,
        'line':
            '  → Verificando e instalando: $processed / $totalEntries archivos '
            '($filesExtracted actualizados, $filesUnchanged sin cambios)...',
      });
    }
  }

  for (final entry in archive) {
    processed++;
    final normName = _normalizeRelPath(entry.name);
    if (normName.isEmpty || !_isSafeRelPath(req.targetDir, normName)) {
      entry.clear();
      emitTickIfNeeded();
      continue;
    }

    final lowerName = normName.toLowerCase();
    if (!entry.isFile) {
      try {
        Directory(p.join(req.targetDir, normName)).createSync(recursive: true);
      } catch (_) {}
      emitTickIfNeeded();
      continue;
    }

    if (lowerName == 'ota_manifest.json' ||
        lowerName == '.ota_manifest.json') {
      newManifestBytes = Uint8List.fromList(entry.content as List<int>);
      entry.clear();
      emitTickIfNeeded();
      continue;
    }

    if (lowerName == 'public/version.txt') {
      deferredVersionTxtBytes = Uint8List.fromList(entry.content as List<int>);
      entry.clear();
      emitTickIfNeeded();
      continue;
    }

    // Nunca sobrescribir .env* ni storage/ del cliente aunque vinieran en un ZIP
    if (lowerName == '.env' ||
        p.posix.basename(lowerName).startsWith('.env.') &&
            lowerName != '.env.example') {
      entry.clear();
      emitTickIfNeeded();
      continue;
    }

    final destPath = p.join(req.targetDir, normName);
    final destFile = File(destPath);
    final stat = FileStat.statSync(destPath);
    final existedBefore = stat.type != FileSystemEntityType.notFound;

    if (existedBefore &&
        stat.type == FileSystemEntityType.file &&
        stat.size == entry.size) {
      final isVendorImmutable = lowerName.startsWith('vendor/') &&
          !lowerName.startsWith('vendor/composer/');
      if (isVendorImmutable && canFastSkipUnchangedVendor) {
        filesUnchanged++;
        entry.clear();
        emitTickIfNeeded();
        continue;
      }
      if (entry.crc32 != null) {
        try {
          final localCrc = getCrc32(destFile.readAsBytesSync());
          if (localCrc == entry.crc32) {
            filesUnchanged++;
            entry.clear();
            emitTickIfNeeded();
            continue;
          }
        } catch (_) {}
      }
    }

    final data = entry.content as List<int>;
    final tmpPath = '$destPath.ota_tmp_$sessionTag';
    final tmpFile = File(tmpPath);
    bool written = false;

    for (int attempt = 1; attempt <= 3; attempt++) {
      try {
        tmpFile.parent.createSync(recursive: true);
        tmpFile.writeAsBytesSync(data, flush: true);
        if (tmpFile.existsSync() && tmpFile.lengthSync() == data.length) {
          written = true;
          break;
        }
      } catch (_) {
        if (attempt < 3) sleep(Duration(milliseconds: 150 * attempt));
      }
    }

    if (!written) {
      try {
        if (tmpFile.existsSync()) tmpFile.deleteSync();
      } catch (_) {}
      filesSkipped++;
      entry.clear();
      emitTickIfNeeded();
      continue;
    }

    bool promoted = false;
    final bakPath = '$destPath.ota_bak_$sessionTag';
    for (int attempt = 1; attempt <= 3; attempt++) {
      try {
        if (destFile.existsSync()) {
          if (!sessionBackups.containsKey(destPath)) {
            final bakFile = File(bakPath);
            if (bakFile.existsSync()) bakFile.deleteSync();
            destFile.renameSync(bakPath);
            sessionBackups[destPath] = bakPath;
          } else {
            destFile.deleteSync();
          }
        }
        tmpFile.renameSync(destPath);
        promoted = true;
        break;
      } catch (_) {
        try {
          if (!destFile.existsSync() && File(bakPath).existsSync()) {
            File(bakPath).renameSync(destPath);
            sessionBackups.remove(destPath);
          }
        } catch (_) {}
        if (attempt < 3) sleep(Duration(milliseconds: 200 * attempt));
      }
    }

    if (promoted) {
      if (!existedBefore) newlyCreatedFiles.add(destPath);
      filesExtracted++;
    } else {
      try {
        if (tmpFile.existsSync()) tmpFile.deleteSync();
      } catch (_) {}
      filesSkipped++;
    }
    entry.clear();
    emitTickIfNeeded();
  }

  if (filesSkipped == 0) {
    for (final bakPath in sessionBackups.values) {
      try {
        final f = File(bakPath);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  } else {
    for (final entry in sessionBackups.entries) {
      try {
        final bakFile = File(entry.value);
        if (bakFile.existsSync()) {
          final orig = File(entry.key);
          if (orig.existsSync()) orig.deleteSync();
          bakFile.renameSync(entry.key);
        }
      } catch (_) {}
    }
    for (final created in newlyCreatedFiles) {
      try {
        final f = File(created);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  req.sendPort.send({
    'type': 'done',
    'ok': filesSkipped == 0,
    'extracted': filesExtracted,
    'unchanged': filesUnchanged,
    'skipped': filesSkipped,
    'error': filesSkipped == 0
        ? null
        : '$filesSkipped archivo(s) bloqueados durante la extracción; se revirtieron los cambios parciales.',
    'versionBytes': deferredVersionTxtBytes,
    'manifestBytes': newManifestBytes,
  });
}
