import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;
import '../../../../core/config/app_config.dart';
import '../../../../core/presentation/widgets/app_modal_shell.dart';
import '../../../../core/theme/app_theme.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../../data/models/update_info.dart';
import '../../data/services/update_service.dart';

class UpdateDialog extends StatefulWidget {
  /// Indica si actualmente hay un `UpdateDialog` montado en pantalla (evita diálogos duplicados
  /// entre el Auto-Resume de `main.dart` y la guardia Anti-Split-Brain de `LoginScreen`).
  static bool isDialogActive = false;

  final UpdateInfo updateInfo;
  final bool isFullSystemUpdate;
  final bool autoStart;
  /// Si no es null, indica que este diálogo está ejecutando automáticamente la Fase 2
  /// (continuación integral del Servidor Local desde `bridgeFromVersion` hacia `updateInfo.version`).
  final String? bridgeFromVersion;
  /// Callback opcional disparado inmediatamente cuando la actualización del Servidor Local
  /// finaliza con éxito y verifica la nueva versión en `/api/version-check`, permitiendo
  /// refrescar la pantalla subyacente antes de que el usuario cierre el aviso de confirmación.
  final Future<void> Function()? onBackendSyncCompleted;

  const UpdateDialog({
    super.key,
    required this.updateInfo,
    this.isFullSystemUpdate = false,
    this.autoStart = false,
    this.bridgeFromVersion,
    this.onBackendSyncCompleted,
  });

  /// Determina si la URL de la API (`pos_api`) apunta a ESTA misma computadora
  /// (`localhost`, `127.0.0.1`, `::1` o cualquiera de las direcciones IPv4/IPv6
  /// de las interfaces de red locales de esta máquina).
  static Future<bool> doesApiUrlPointToThisMachine(String apiUrl) =>
      UpdateService.doesApiUrlPointToThisMachine(apiUrl);

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _isDownloading = false;
  bool _isComplete = false;
  double _progress = 0.0;
  String _status = 'Listo para actualizar';
  // Log del updater para actualizaciones de backend
  String _backendLog = '';
  bool _showLog = false;
  String? _backendTargetDir; // guardado para leer el log al finalizar

  @override
  void initState() {
    super.initState();
    UpdateDialog.isDialogActive = true;
    if (widget.bridgeFromVersion != null &&
        widget.bridgeFromVersion!.trim().isNotEmpty) {
      _status =
          'Finalizando actualización integral del Servidor Local (v${widget.bridgeFromVersion} → v${widget.updateInfo.version})...';
    }
    if (widget.autoStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _startUpdate();
      });
    }
  }

  @override
  void dispose() {
    UpdateDialog.isDialogActive = false;
    super.dispose();
  }

  bool get _isFrontend => widget.updateInfo.component == 'frontend';
  bool get _isFull => widget.isFullSystemUpdate;

  Future<void> _startUpdate() async {
    if (!widget.updateInfo.canAutoUpdate ||
        widget.updateInfo.effectiveDownloadUrl.trim().isEmpty) {
      setState(() {
        _isDownloading = false;
        _status =
            '🔒 Esta actualización no está habilitada para descarga automática en tu licencia actual.';
      });
      return;
    }

    if (kDebugMode) {
      setState(() {
        _isDownloading = false;
        _status =
            '🛡️ Modo Debug: vista previa segura activa. La descarga e instalación OTA real están bloqueadas en compilación debug para proteger tu entorno.';
      });
      return;
    }

    setState(() {
      _isDownloading = true;
      _status = 'Descargando actualización...';
    });

    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(minutes: 10),
      ));

      // ─────────────────────────────────────────────────────────────────
      // ESTRATEGIA DE ALMACENAMIENTO DEL ZIP (diferente por componente):
      //
      // FRONTEND → directorio de instalación (C:\Program Files\Sistema POS\)
      //   Motivo: la app hace exit(0) antes de que el updater termine.
      //   El ZIP debe sobrevivir al cierre del proceso padre. %TEMP% puede
      //   ser limpiado por Windows al reiniciar. installPath garantiza
      //   persistencia. El updater corre con UAC (admin) y puede leer/borrar.
      //
      // BACKEND → %TEMP% del sistema (Directory.systemTemp)
      //   Motivo: la app NO se cierra durante la actualización del backend.
      //   %TEMP% es siempre escribible por el usuario actual SIN privilegios
      //   de admin. Escribir en C:\Program Files\ desde Flutter (sin elevar)
      //   falla con errno=5 (Acceso denegado). El updater (elevado con UAC)
      //   puede leer desde %TEMP% sin problemas.
      // ─────────────────────────────────────────────────────────────────
      final installPath = File(Platform.resolvedExecutable).parent.path;
      final updaterPath = p.join(installPath, 'updater.exe');
      final prefs = await SharedPreferences.getInstance();
      String? resolvedBackendPath;

      // ─────────────────────────────────────────────────────────────────
      // PROTECCIÓN MULTI-CAJA LAN (Resolver y verificar si esta PC es la PC Servidor ANTES de descargar)
      // ─────────────────────────────────────────────────────────────────
      if (!_isFrontend) {
        final currentApiUrl = prefs.getString('pos_api') ?? AppConfig.kApiBaseUrl;

        // 0. Verificar si pos_api apunta a OTRA computadora de la red (Caja Secundaria).
        // Incluso si esta notebook tiene una carpeta C:\laragon local, si la app está
        // conectada a la IP de otra máquina (ej. 192.168.1.150 y la IP de esta PC no es .150),
        // NO debemos actualizar el Laragon local de la notebook.
        final bool pointsToThisMachine =
            await UpdateDialog.doesApiUrlPointToThisMachine(currentApiUrl);
        if (!pointsToThisMachine) {
          final remoteHost = Uri.tryParse(currentApiUrl)?.host ?? currentApiUrl;
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _status =
                  '⚠️ Esta terminal está conectada al Servidor remoto ($remoteHost).\n\nLa actualización del Servidor debe ejecutarse directamente desde la PC Servidor principal ($remoteHost).';
            });
          }
          return;
        }

        // 1. Intentar obtener la ruta real y absoluta desde el backend (con hasta 3 reintentos a 500ms
        //    para tolerar HTTP 500 transitorios de bootstrap/cache/services.php en v1.8.5).
        final sessionToken = prefs.getString('pos_session_token');
        for (int attempt = 1; attempt <= 3; attempt++) {
          try {
            final response = await http
                .get(
                  Uri.parse(
                    '$currentApiUrl/system/install-path?t=${DateTime.now().millisecondsSinceEpoch}_$attempt',
                  ),
                  headers: {
                    'Accept': 'application/json',
                    if (sessionToken != null && sessionToken.isNotEmpty) ...{
                      'X-Session-Token': sessionToken,
                      'Authorization': 'Bearer $sessionToken',
                    },
                  },
                )
                .timeout(const Duration(seconds: 4));

            if (response.statusCode == 200) {
              final data = json.decode(response.body);
              resolvedBackendPath = data['backend_path'] as String?;
              debugPrint(
                  '[UpdateDialog] Ruta backend (vía API, intento $attempt): $resolvedBackendPath');
              break;
            }
            if (response.statusCode >= 500 && attempt < 3) {
              await Future.delayed(const Duration(milliseconds: 500));
              continue;
            }
            break;
          } catch (e) {
            debugPrint(
                '[UpdateDialog] Intento $attempt consultando API de install-path falló: $e');
            if (attempt < 3) {
              await Future.delayed(const Duration(milliseconds: 500));
            }
          }
        }

        // 2. Fallbacks tradicionales si la API falla o estamos offline
        if (resolvedBackendPath == null || resolvedBackendPath.isEmpty) {
          final configuredBackendPath = prefs.getString('backend_install_path');
          if (configuredBackendPath != null && configuredBackendPath.isNotEmpty) {
            resolvedBackendPath = configuredBackendPath;
            debugPrint('[UpdateDialog] Ruta backend (manual): $resolvedBackendPath');
          } else if (Directory(r'C:\laragon\www\Sistema_POS\pos-backend')
              .existsSync()) {
            resolvedBackendPath = r'C:\laragon\www\Sistema_POS\pos-backend';
            debugPrint(
                '[UpdateDialog] Ruta backend (Laragon canónico): $resolvedBackendPath');
          } else {
            final relPath = p.join(
              File(Platform.resolvedExecutable).parent.parent.path,
              'pos-backend',
            );
            if (Directory(relPath).existsSync()) {
              resolvedBackendPath = relPath;
              debugPrint('[UpdateDialog] Ruta backend (auto-detectada): $resolvedBackendPath');
            }
          }
        }

        if (resolvedBackendPath == null || resolvedBackendPath.isEmpty) {
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _status =
                  '❌ Ruta del backend no configurada.\n\nAndá a Ajustes → Red y Terminales → "Ruta del Backend" y escribí la ruta de instalación del servidor.\nEjemplo: C:\\laragon\\www\\Sistema_POS\\pos-backend';
            });
          }
          return;
        }

        // 3. Verificar que el directorio del backend exista físicamente en ESTA PC (protección Caja Secundaria LAN)
        final localArtisanFile = File(p.join(resolvedBackendPath, 'artisan'));
        if (!localArtisanFile.existsSync()) {
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _status =
                  '⚠️ Esta terminal es una Caja Secundaria conectada por red.\n\nEl Servidor (Backend) debe actualizarse directamente desde la PC Servidor principal donde está instalado Laragon.';
            });
          }
          return;
        }
      }

      final bool useLightweight = widget.updateInfo.useLightweightAppPackage;
      final zipName = _isFrontend
          ? 'update_v${widget.updateInfo.version}.zip'
          : useLightweight
              ? 'update_backend_app_v${widget.updateInfo.version}.zip'
              : 'update_backend_v${widget.updateInfo.version}.zip';
      // Tanto Frontend como Backend usan %TEMP% para evitar errno=5 (Acceso denegado)
      // al escribir en C:\Program Files sin permisos de administrador.
      // El updater.exe (elevado) podrá leer desde %TEMP% sin problemas.
      final zipDir = Directory.systemTemp.path;
      final zipPath = p.join(zipDir, zipName);
      final downloadUrl = widget.updateInfo.effectiveDownloadUrl;

      debugPrint('[UpdateDialog] Guardando ZIP en: $zipPath (URL: $downloadUrl, liviano: $useLightweight)');

      await dio.download(
        downloadUrl,
        zipPath,
        onReceiveProgress: (received, total) {
          if (total != -1 && mounted) {
            setState(() {
              _progress = received / total;
              final mb = (received / 1024 / 1024).toStringAsFixed(1);
              final totalMb = (total / 1024 / 1024).toStringAsFixed(1);
              _status = 'Descargando... $mb / $totalMb MB';
            });
          }
        },
      );

      // L-14: Verificación criptográfica SHA-256 del paquete descargado (si el servidor suministró hash)
      if (widget.updateInfo.effectiveSha256Checksum != null) {
        if (mounted) {
          setState(() => _status = 'Verificando integridad del paquete (SHA-256)...');
        }
        final downloadedFile = File(zipPath);
        final isIntegrityValid = await widget.updateInfo.verifyFileIntegrity(downloadedFile);
        if (!isIntegrityValid) {
          try {
            if (downloadedFile.existsSync()) downloadedFile.deleteSync();
          } catch (_) {}
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _status = '❌ Error de seguridad: El archivo descargado está corrupto o su firma SHA-256 no coincide.';
            });
          }
          return;
        }
      }

      if (mounted) {
        setState(() => _status = 'Preparando actualización...');
      }

      final targetDir = _isFrontend ? installPath : resolvedBackendPath!;
      final componentArg = _isFrontend ? 'frontend' : 'backend';

      debugPrint('[UpdateDialog] targetDir para $componentArg: $targetDir');

      // Verificar que updater.exe exista físicamente en el directorio de instalación antes de continuar
      if (!File(updaterPath).existsSync()) {
        try {
          final downloadedFile = File(zipPath);
          if (downloadedFile.existsSync()) downloadedFile.deleteSync();
        } catch (_) {}
        if (mounted) {
          setState(() {
            _isDownloading = false;
            _isComplete = false;
            _status =
                '❌ No se encontró el actualizador (updater.exe) en $installPath.\n'
                'Verificá que Seguridad de Windows o el antivirus no lo haya bloqueado o puesto en cuarentena.';
          });
        }
        return;
      }

      // ─────────────────────────────────────────────────────────────────
      // GUARDAR ESTADO PENDIENTE antes de lanzar el updater.
      // Si la app se cierra y el updater falla, al abrir de nuevo sabremos
      // exactamente qué versión se estaba intentando instalar y mostraremos
      // el log de error al usuario.
      // ─────────────────────────────────────────────────────────────────
      await _writePendingState(
        installPath: installPath,
        component: componentArg,
        version: widget.updateInfo.version,
        zipPath: zipPath,
        targetDir: targetDir,
      );

      // Limpiar resultado anterior para que el startup-check no muestre el
      // resultado viejo mientras el updater está trabajando.
      try {
        final oldResult = File(p.join(targetDir, 'ota_result.txt'));
        if (oldResult.existsSync()) oldResult.deleteSync();
      } catch (_) {}

      // ─────────────────────────────────────────────────────────────────
      // LANZAR UPDATER — Técnica de desacoplamiento total del proceso padre.
      //
      // PROBLEMA ANTERIOR: Process.start() crea PowerShell como hijo de
      // Flutter. En Windows 11, cuando Flutter hace exit(0), Windows mata
      // todos los procesos del Job Object (incluidos los hijos). Esto
      // causaba que el updater se cerrara junto con la app antes de hacer
      // nada.
      //
      // SOLUCIÓN: Escribimos un .bat con los comandos y lo lanzamos con
      // ProcessStartMode.detached. Dart marca el proceso con
      // CREATE_NO_WINDOW | DETACHED_PROCESS: el proceso BAT/CMD queda
      // completamente fuera del árbol de procesos de Flutter y sobrevive
      // al exit(0).
      //
      // Flujo resultante:
      //   Flutter → cmd /c launcher.bat (DETACHED) → powershell Start-Process
      //             -Verb RunAs → updater.exe (elevado, independiente)
      // ─────────────────────────────────────────────────────────────────
      await _launchUpdaterDetached(
        updaterPath: updaterPath,
        componentArg: componentArg,
        targetDir: targetDir,
        zipPath: zipPath,
        // FRONTEND: necesita admin para escribir en C:\Program Files\
        // BACKEND:  también solicita elevación UAC en la PC Servidor para poder refrescar
        //           `instalar_tareas_bg.bat` (-RestartCount 999) y relanzar las tareas
        //           programadas bajo SYSTEM (`SistemaPOS_Reverb` y `SistemaPOS_Queue`)
        //           sin error de Access Denied.
        requireElevation: true,
      );

      if (_isFrontend) {
        // Mostrar countdown para que el usuario tenga tiempo de aceptar el UAC
        for (int i = 5; i >= 1; i--) {
          if (mounted) {
            setState(() {
              _status = _isFull
                  ? '⚠️ Aceptá el permiso de Administrador.\nAl reiniciar, el Servidor se actualizará automáticamente.\nCerrando en $i segundo${i != 1 ? 's' : ''}...'
                  : '⚠️ Aceptá el permiso de Administrador que aparecerá.\nCerrando en $i segundo${i != 1 ? 's' : ''}...';
            });
          }
          await Future.delayed(const Duration(seconds: 1));
        }
        // Salir — el updater ya está completamente desacoplado
        exit(0);
      } else {
        // ── BACKEND: esperar resultado del updater con logs en vivo ──────
        _backendTargetDir = targetDir;
        final logFile = File(p.join(targetDir, 'updater_log.txt'));
        final resultFile = File(p.join(targetDir, 'ota_result.txt'));

        if (mounted) {
          setState(() => _status = '⏳ Iniciando actualizador del servidor...');
        }

        bool resultFound = false;
        // Esperamos hasta 20 minutos (600 iteraciones de 2s) para servidores lentos con miles de archivos
        for (int i = 0; i < 600; i++) {
          await Future.delayed(const Duration(seconds: 2));
          if (!mounted) return;

          // ── Leer últimas líneas del log en vivo ───────────────────────
          if (logFile.existsSync()) {
            try {
              final lines = logFile.readAsStringSync().split('\n');
              final tail = lines.length > 12 ? lines.sublist(lines.length - 12) : lines;
              final lastLine = tail.lastWhere((l) => l.trim().isNotEmpty, orElse: () => '');
              if (mounted) {
                setState(() {
                  _backendLog = tail.join('\n').trim();
                  // Extraer estado del último log para el status visible
                  if (lastLine.contains('[ERROR]') || lastLine.contains('[WARN]')) {
                    _status = '⚠️ Procesando... (${i * 2}s) — revisá el log';
                  } else {
                    _status = '⏳ Aplicando... (${i * 2}s)';
                  }
                });
              }
            } catch (_) {}
          }

          if (resultFile.existsSync()) {
            resultFound = true;
            break;
          }
        }

        // ── Leer log completo al finalizar ───────────────────────────────
        String fullLog = '';
        if (logFile.existsSync()) {
          try {
            final lines = logFile.readAsStringSync().split('\n');
            final tail = lines.length > 50 ? lines.sublist(lines.length - 50) : lines;
            fullLog = tail.join('\n').trim();
          } catch (_) {}
        }

        String finalStatus;
        bool success = false;
        String? failureReason;
        String? failureDetail;
        if (!resultFound) {
          finalStatus = '⚠️ Tiempo de espera agotado (20 min).';
        } else {
          final resultRaw = resultFile
              .readAsStringSync()
              .replaceAll('\uFEFF', '')
              .trim();
          if (resultRaw.startsWith('{')) {
            try {
              final data = json.decode(resultRaw);
              success = data['status'] == 'SUCCESS';
              failureReason = data['reason']?.toString();
              failureDetail = data['detail']?.toString().trim();
            } catch (_) {
              success = false;
            }
          } else {
            success = resultRaw == 'SUCCESS';
          }
          if (success) {
            finalStatus = (widget.bridgeFromVersion != null &&
                    widget.bridgeFromVersion!.trim().isNotEmpty)
                ? '✅ ¡Actualización integral a v${widget.updateInfo.version} instalada correctamente! La App, el Servidor Local y la Base de Datos ya están sincronizados y listos para operar.'
                : '✅ Servidor actualizado exitosamente a v${widget.updateInfo.version}.';
          } else if (failureReason == 'UAC_CANCELLED') {
            finalStatus =
                '⚠️ Se canceló el permiso de Administrador (UAC). Aceptá el permiso al reintentar para completar la actualización del Servidor Local.';
          } else if (failureReason == 'LAUNCH_ERROR') {
            final detailMsg = (failureDetail != null && failureDetail.isNotEmpty)
                ? '\nDetalle: $failureDetail'
                : '';
            finalStatus =
                '❌ No se pudo iniciar updater.exe para actualizar el Servidor Local.$detailMsg';
          } else {
            finalStatus =
                '❌ Error durante la actualización. Revisá el log para más detalles.';
          }
        }

        if (success) {
          if (mounted) {
            setState(() {
              _status = 'Reiniciando servidor... (por favor espere)';
            });
          }
          
          // Esperar hasta que el servidor local vuelva a estar online y reporte la nueva versión (max ~30 segs)
          final currentApiUrl = prefs.getString('pos_api') ?? AppConfig.kApiBaseUrl;
          for (int i = 0; i < 15; i++) {
            try {
              final pingUri = Uri.parse('$currentApiUrl/version-check?t=${DateTime.now().millisecondsSinceEpoch}');
              final pingRes = await http.get(pingUri).timeout(const Duration(seconds: 2));
              if (pingRes.statusCode == 200) {
                final pingData = json.decode(pingRes.body);
                if (pingData['version'] == widget.updateInfo.version) {
                  break; // El servidor ya reinició y reporta la versión correcta
                }
              }
            } catch (_) {}
            await Future.delayed(const Duration(seconds: 2));
          }

          await prefs.setString('backend_version', widget.updateInfo.version);
          await prefs.remove(UpdateService.kPendingBackendOtaTargetPrefKey);
          await prefs.remove(UpdateService.kPendingBackendOtaChannelHintPrefKey);
          await _clearPendingState(installPath);
          try {
            if (resultFile.existsSync()) resultFile.deleteSync();
          } catch (_) {}
          try {
            await UpdateService().checkUpdate(throwErrors: false);
          } catch (_) {}
          if (widget.onBackendSyncCompleted != null) {
            try {
              await widget.onBackendSyncCompleted!();
            } catch (_) {}
          }
        }

        if (mounted) {
          setState(() {
            _isDownloading = false;
            _isComplete = success;
            _progress = 1.0;
            _status = finalStatus;
            _backendLog = fullLog;
            _showLog = !success; // Auto-expandir log si hay error
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isDownloading = false;
          _status = 'Error: $e';
        });
      }
    }
  }

  /// Arquitectura de lanzamiento OTA compatible con Windows 10/11 y Antivirus (Avast / Defender):
  ///
  /// - [requireElevation] = false (BACKEND):
  ///   La aplicación Flutter permanece abierta esperando el resultado y Laragon
  ///   es escribible sin UAC (o hereda el token elevado durante el Auto-Resume
  ///   de Fase 2). Lanzamos `updater.exe` DIRECTAMENTE como proceso nativo
  ///   (`Process.start(..., workingDirectory: updaterDir, mode: ProcessStartMode.detached)`),
  ///   sin invocar `cmd.exe` ni `powershell.exe`.
  ///
  /// - [requireElevation] = true (FRONTEND):
  ///   Necesita elevación UAC (`Start-Process -Verb RunAs`) para escribir en
  ///   `C:\Program Files\` y sobrevivir al `exit(0)` de Flutter.
  ///   IMPORTANTE: NO usar `-WindowStyle Hidden` en `updater.exe`. La consola
  ///   debe mantenerse VISIBLE (`-WindowStyle Normal`) mostrando el aviso de
  ///   actualización en curso para evitar que el cajero vea el escritorio vacío
  ///   y abra `Caja4U` manualmente a mitad de la extracción (QuickEdit Mode ya
  ///   se desactiva vía Win32 FFI dentro de `updater.exe`).
  Future<void> _launchUpdaterDetached({
    required String updaterPath,
    required String componentArg,
    required String targetDir,
    required String zipPath,
    required bool requireElevation,
  }) async {
    final updaterDir = p.dirname(updaterPath);

    if (!requireElevation) {
      await Process.start(
        updaterPath,
        [
          '--component=$componentArg',
          '--target-dir=$targetDir',
          '--zip-path=$zipPath',
        ],
        workingDirectory: updaterDir,
        mode: ProcessStartMode.detached,
        runInShell: false,
      );
      debugPrint('[UpdateDialog] Updater de Backend lanzado directamente sin PowerShell/CMD.');
      return;
    }

    // En PowerShell, ' es literal dentro de strings single-quoted.
    // Para incluir una ' dentro de ese string se duplica ('').
    String psQ(String s) => s.replaceAll("'", "''");

    final String psWindowStyle =
        componentArg == 'backend' ? 'Hidden' : 'Normal';

    final String ps1Content = [
      '# OTA Launcher — Frontend con consola visible; Backend oculto en segundo plano (seguimiento integrado en UI)',
      "\$updaterFile = '${psQ(updaterPath)}'",
      "\$utf8NoBom = New-Object System.Text.UTF8Encoding(\$false)",
      "\$logTarget = Join-Path '${psQ(targetDir)}' 'updater_log.txt'",
      "\$resTarget = Join-Path '${psQ(targetDir)}' 'ota_result.txt'",
      "if (-not (Test-Path -LiteralPath \$updaterFile)) {",
      "  \$missingMsg = \"updater.exe no se encontró en el directorio de instalación (\$updaterFile).\"",
      "  try {",
      "    [System.IO.File]::AppendAllText(\$logTarget, \"[ERROR] \$missingMsg`r`n\", \$utf8NoBom)",
      "    if ('$componentArg' -eq 'backend') {",
      "      \$missingJson = @{ status = 'FAILED'; component = 'backend'; reason = 'LAUNCH_ERROR'; detail = \$missingMsg } | ConvertTo-Json -Compress",
      "      [System.IO.File]::WriteAllText(\$resTarget, \$missingJson, \$utf8NoBom)",
      "    }",
      "  } catch {}",
      "  Remove-Item -LiteralPath \$MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue",
      "  exit 1",
      "}",
      "\$argStr = '--component=$componentArg \"--target-dir=${psQ(targetDir)}\" \"--zip-path=${psQ(zipPath)}\"'",
      "try {",
      "  Start-Process -FilePath \$updaterFile -ArgumentList \$argStr -WorkingDirectory '${psQ(updaterDir)}' -WindowStyle $psWindowStyle -Verb RunAs -ErrorAction Stop",
      "} catch {",
      "  \$win32Code = \$null",
      "  if (\$_.Exception.InnerException -and \$_.Exception.InnerException.PSObject.Properties['NativeErrorCode']) {",
      "    \$win32Code = \$_.Exception.InnerException.NativeErrorCode",
      "  } elseif (\$_.Exception.PSObject.Properties['NativeErrorCode']) {",
      "    \$win32Code = \$_.Exception.NativeErrorCode",
      "  }",
      "  \$errMsg = \$_.Exception.Message",
      "  if ('$componentArg' -eq 'backend') {",
      "    if (\$win32Code -eq 1223) {",
      "      [System.IO.File]::AppendAllText(\$logTarget, \"[ERROR] Permiso de Administrador (UAC) cancelado por el usuario (code=1223).`r`n\", \$utf8NoBom)",
      "      \$uacJson = @{ status = 'FAILED'; component = 'backend'; reason = 'UAC_CANCELLED'; detail = \$errMsg } | ConvertTo-Json -Compress",
      "      [System.IO.File]::WriteAllText(\$resTarget, \$uacJson, \$utf8NoBom)",
      "    } else {",
      "      [System.IO.File]::AppendAllText(\$logTarget, \"[ERROR] No se pudo iniciar updater.exe (code=\$win32Code): \$errMsg`r`n\", \$utf8NoBom)",
      "      \$errJson = @{ status = 'FAILED'; component = 'backend'; reason = 'LAUNCH_ERROR'; detail = \"(code=\$win32Code) \$errMsg\" } | ConvertTo-Json -Compress",
      "      [System.IO.File]::WriteAllText(\$resTarget, \$errJson, \$utf8NoBom)",
      "    }",
      "  }",
      "} finally {",
      "  Remove-Item -LiteralPath \$MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue",
      "}",
    ].join('\r\n');

    // Escribir .ps1 en %TEMP% (no requiere permisos de admin).
    final ps1Path = p.join(
        Directory.systemTemp.path,
        '_ota_launcher_${DateTime.now().millisecondsSinceEpoch}.ps1');
    try {
      File(ps1Path).writeAsStringSync(ps1Content);
      debugPrint('[UpdateDialog] PS1 (ELEVADO) escrito en: $ps1Path');
    } catch (e) {
      debugPrint('[UpdateDialog] Error escribiendo PS1: $e');
      rethrow;
    }

    // cmd.exe = proceso DETACHED (capa 1) → sobrevive al exit(0) de Flutter.
    // Llama a powershell -File (capa 2) → sin problemas de quoting/espacios.
    await Process.start(
      'cmd',
      ['/c', 'powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-NonInteractive', '-File', ps1Path],
      mode: ProcessStartMode.detached,
      runInShell: false,
    );

    debugPrint('[UpdateDialog] Launcher elevado lanzado: cmd → powershell -File (DETACHED).');
  }

  /// Persiste info del update pendiente en disco para diagnóstico post-crash.
  Future<void> _writePendingState({
    required String installPath,
    required String component,
    required String version,
    required String zipPath,
    required String targetDir,
  }) async {
    try {
      final pendingFile = File(p.join(installPath, 'ota_pending.json'));
      pendingFile.writeAsStringSync(jsonEncode({
        'component': component,
        'version': version,
        'zip_path': zipPath,
        'target_dir': targetDir,
        'started_at': DateTime.now().toIso8601String(),
      }));
    } catch (_) {}
  }

  /// Elimina el archivo de estado pendiente tras un resultado exitoso.
  Future<void> _clearPendingState(String installPath) async {
    try {
      final f = File(p.join(installPath, 'ota_pending.json'));
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final Color componentColor = _isFull
        ? AppColors.indigo
        : _isFrontend
            ? AppColors.primary
            : AppColors.teal;
    final IconData componentIcon = _isFull
        ? Icons.auto_mode_rounded
        : _isFrontend
            ? Icons.monitor
            : Icons.dns_rounded;
    final bool isBridgeContinuation = widget.bridgeFromVersion != null &&
        widget.bridgeFromVersion!.trim().isNotEmpty;
    final String componentLabel = isBridgeContinuation
        ? 'Servidor Local (v${widget.bridgeFromVersion} → v${widget.updateInfo.version})'
        : _isFull
            ? 'Actualización Integral del Sistema'
            : _isFrontend
                ? 'App (Frontend)'
                : 'Servidor (Backend)';
    final String componentDescription = isBridgeContinuation
        ? 'Finalizando actualización integral del Servidor Local (v${widget.bridgeFromVersion} → v${widget.updateInfo.version}). Se aplicarán automáticamente paquetes, variables .env, migraciones de Base de Datos y tareas en segundo plano.'
        : _isFull
            ? 'Esta actualización sincronizada actualizará tanto la App como el Servidor. Se descargará la App primero y, tras reiniciarse, se completará la actualización del Servidor automáticamente.'
            : _isFrontend
                ? 'Esta actualización reemplaza la aplicación y requiere reinicio.'
                : 'Esta actualización se aplica en segundo plano al servidor local.';

    return PopScope(
      canPop: (widget.updateInfo.isCritical || isBridgeContinuation)
          ? (!_isDownloading && !_isComplete ? true : _isComplete)
          : !_isDownloading,
      child: AppModalShell(
        title: _isComplete
            ? '¡Actualización Instalada!'
            : (isBridgeContinuation
                ? 'Finalizando Actualización Integral'
                : _isFull
                    ? 'Actualización del Sistema'
                    : 'Actualización Disponible'),
        subtitle: _isComplete
            ? 'Versión ${widget.updateInfo.version} lista para operar'
            : (isBridgeContinuation
                ? componentLabel
                : '$componentLabel • Versión ${widget.updateInfo.version}'),
        icon: _isComplete
            ? Icons.check_circle_rounded
            : (_isFull ? Icons.system_update_rounded : componentIcon),
        accent: _isComplete
            ? AppModalAccent.emerald
            : (_isFull
                ? AppModalAccent.indigo
                : (_isFrontend ? AppModalAccent.blue : AppModalAccent.teal)),
        showCloseButton: !_isDownloading && !widget.updateInfo.isCritical,
        onClose: () => Navigator.of(context).pop(_isComplete),
        compact: true,
        maxWidth: 520,
        bodyPadding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: componentColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: componentColor.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(componentIcon, size: 14, color: componentColor),
                      const SizedBox(width: 6),
                      Text(
                        componentLabel,
                        style: TextStyle(
                          fontSize: 12,
                          color: componentColor,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Text(
                  'v${widget.updateInfo.version}',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: componentColor,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              componentDescription,
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.textSecondary,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              'Novedades:',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.surfaceMuted,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.border),
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.32,
                ),
                child: SingleChildScrollView(
                  child: Text(
                    widget.updateInfo.changelog,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textPrimary,
                      height: 1.45,
                    ),
                  ),
                ),
              ),
            ),
            if (_isDownloading) ...[
              const SizedBox(height: 18),
              LinearProgressIndicator(
                value: _progress > 0 ? _progress : null,
                backgroundColor: AppColors.surfaceAlt,
                color: componentColor,
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 8),
              Center(
                child: Text(
                  _status,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ] else if (_status != 'Listo para actualizar') ...[
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.surfaceMuted,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.border),
                ),
                child: Text(
                  _status,
                  style: TextStyle(
                    color: _status.startsWith('Error') ||
                            _status.startsWith('❌')
                        ? AppColors.danger
                        : _status.startsWith('⚠️')
                            ? AppColors.amber
                            : Colors.green.shade700,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
            // ── Log del backend (en vivo y al finalizar) ───────────────
            if (!_isFrontend && _backendLog.isNotEmpty) ...[
              const SizedBox(height: 12),
              GestureDetector(
                onTap: () => setState(() => _showLog = !_showLog),
                child: Row(
                  children: [
                    Icon(
                      _showLog ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _showLog
                          ? 'Ocultar log del actualizador'
                          : 'Ver log del actualizador',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ],
                ),
              ),
              if (_showLog) ...[
                const SizedBox(height: 8),
                Container(
                  height: 180,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: (_isComplete
                              ? Colors.green.shade700
                              : Colors.orange.shade700)
                          .withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: const BoxDecoration(
                          color: Colors.black26,
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(8),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.terminal,
                              size: 12,
                              color: Colors.grey.shade400,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'updater_log.txt — ${_backendTargetDir ?? ''}',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey.shade400,
                                  fontFamily: 'monospace',
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (_isDownloading)
                              SizedBox(
                                width: 10,
                                height: 10,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.5,
                                  color: Colors.grey.shade400,
                                ),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Scrollbar(
                          thumbVisibility: true,
                          child: SingleChildScrollView(
                            reverse: true, // auto-scroll al final (log más reciente)
                            padding: const EdgeInsets.all(8),
                            child: SelectableText(
                              _backendLog,
                              style: const TextStyle(
                                fontSize: 10,
                                color: Color(0xFFCBD5E1),
                                fontFamily: 'monospace',
                                height: 1.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ],
        ),
        footerActions: [
          if (!_isDownloading && !_isComplete)
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text(
                'Cerrar',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            ),
          if (!_isDownloading && _isComplete)
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.green.shade600,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
              label: const Text('CONTINUAR AL SISTEMA'),
            ),
          if (!_isDownloading && !_isComplete)
            FilledButton.icon(
              onPressed: _startUpdate,
              style: FilledButton.styleFrom(
                backgroundColor: componentColor,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              icon: const Icon(Icons.download_rounded, size: 18),
              label: Text(_isFull ? 'ACTUALIZAR SISTEMA' : 'ACTUALIZAR AHORA'),
            ),
        ],
      ),
    );
  }
}
