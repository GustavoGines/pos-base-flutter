import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

/// Resultado de la última operación OTA leída desde disco.
class OtaStartupResult {
  final bool success;
  final String component;
  final String version;
  final String logContent;
  final bool wasPending;
  final String? channel;

  const OtaStartupResult({
    required this.success,
    required this.component,
    required this.version,
    required this.logContent,
    required this.wasPending,
    this.channel,
  });
}

/// Servicio que se ejecuta al arrancar la app para verificar si el updater
/// corrió mientras la app estaba cerrada y qué resultado tuvo.
///
/// Archivos que chequea en el directorio de instalación:
///   - ota_result.txt   → JSON: {"status":"SUCCESS","version":"1.3.0","component":"frontend"}
///   - ota_pending.json → info del update que se intentó instalar (fallback)
///   - updater_log.txt  → log completo para diagnóstico
class OtaStartupChecker {
  static final String _installPath =
      File(Platform.resolvedExecutable).parent.path;

  static File get _resultFile =>
      File(p.join(_installPath, 'ota_result.txt'));
  static File get _pendingFile =>
      File(p.join(_installPath, 'ota_pending.json'));
  static File get _logFile =>
      File(p.join(_installPath, 'updater_log.txt'));

  /// Revisa si hay un resultado OTA pendiente de mostrar al usuario.
  /// Retorna null si no hay nada que mostrar.
  static OtaStartupResult? check() {
    try {
      if (!_resultFile.existsSync()) return null;

      final resultRaw = _resultFile.readAsStringSync().trim();

      // ── Parseo del resultado ─────────────────────────────────────────
      // Formato nuevo (updater v3+): JSON  {"status":"SUCCESS","version":"1.3.0","component":"frontend"}
      // Formato viejo (compatibilidad): texto plano "SUCCESS" o "FAILED"
      bool success = false;
      String version = 'desconocida';
      String component = 'frontend';
      bool wasPending = false;
      String? channel;

      if (resultRaw.startsWith('{')) {
        // Formato JSON — updater.exe OTA v3+
        try {
          final data = jsonDecode(resultRaw) as Map<String, dynamic>;
          success = data['status']?.toString() == 'SUCCESS';
          version = data['version']?.toString() ?? 'desconocida';
          component = data['component']?.toString() ?? 'frontend';
          final rawCh = data['channel']?.toString().trim().toLowerCase();
          if (rawCh == 'beta' || rawCh == 'stable') {
            channel = rawCh;
          }
        } catch (_) {
          // Si el JSON está corrupto, intentamos el texto plano
          success = resultRaw.contains('SUCCESS');
        }
      } else {
        // Formato legacy (actualizaciones anteriores a OTA v3)
        success = resultRaw == 'SUCCESS';

        // Intentar obtener versión/componente desde ota_pending.json
        if (_pendingFile.existsSync()) {
          try {
            final data =
                jsonDecode(_pendingFile.readAsStringSync()) as Map<String, dynamic>;
            component = data['component']?.toString() ?? 'frontend';
            version = data['version']?.toString() ?? 'desconocida';
            wasPending = true;
          } catch (_) {}
        }
      }

      channel ??= readInstalledManifestChannel(
        installDir: _installPath,
        expectedVersion: version != 'desconocida' ? version : null,
      );

      // ── Leer las últimas 40 líneas del log ───────────────────────────
      String logContent = '';
      if (_logFile.existsSync()) {
        try {
          final lines = _logFile.readAsStringSync().split('\n');
          final tail =
              lines.length > 40 ? lines.sublist(lines.length - 40) : lines;
          logContent = tail.join('\n').trim();
        } catch (_) {}
      }

      if (success && Platform.isWindows) {
        Process.run('ie4uinit.exe', ['-show']).ignore();
      }

      return OtaStartupResult(
        success: success,
        component: component,
        version: version,
        logContent: logContent,
        wasPending: wasPending,
        channel: channel,
      );
    } catch (_) {
      return null;
    }
  }

  /// Lee el canal (`beta` | `stable`) declarado en `.ota_manifest.json` o `ota_manifest.json`
  /// dentro de [installDir] (extraído tanto por el updater moderno como por el updater legado v1.8.5).
  static String? readInstalledManifestChannel({
    String? installDir,
    String? expectedVersion,
  }) {
    final baseDir = installDir ?? _installPath;
    for (final fileName in const ['.ota_manifest.json', 'ota_manifest.json']) {
      try {
        final file = File(p.join(baseDir, fileName));
        if (!file.existsSync()) continue;
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is! Map<String, dynamic>) continue;
        if (expectedVersion != null && expectedVersion.trim().isNotEmpty) {
          final manifestVer = decoded['version']
                  ?.toString()
                  .trim()
                  .replaceFirst(RegExp(r'^[vV]'), '') ??
              '';
          final cleanExpected =
              expectedVersion.trim().replaceFirst(RegExp(r'^[vV]'), '');
          if (manifestVer.isNotEmpty && manifestVer != cleanExpected) {
            continue;
          }
        }
        final ch = decoded['channel']?.toString().trim().toLowerCase();
        if (ch == 'beta' || ch == 'stable') {
          return ch;
        }
      } catch (_) {}
    }
    return null;
  }

  static final RegExp _kResidualBackupPattern = RegExp(
    r'\.(?:bak-\d+|ota_bak_\d+|ota_tmp_\d+)$',
    caseSensitive: false,
  );

  /// Limpia archivos residuales `.bak-<ts>` / `.ota_bak_<ts>` si el directorio es escribible.
  static int cleanupResidualBackupFilesInDir([String? customDir]) {
    int deleted = 0;
    try {
      final dir = Directory(customDir ?? _installPath);
      if (!dir.existsSync()) return 0;
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        if (_kResidualBackupPattern.hasMatch(p.basename(entity.path))) {
          try {
            entity.deleteSync();
            deleted++;
          } catch (_) {}
        }
      }
    } catch (_) {}
    return deleted;
  }

  /// Reconcilia de forma determinista el mapa de preferencias legadas (`com.example\frontend_desktop`)
  /// hacia `Dev4U\Caja4U`, garantizando que cambios hechos en `v1.8.5` (como activar `update_channel = beta`
  /// o ajustar `pos_api` / `backend_install_path`) prevalezcan incluso si `Dev4U\Caja4U` ya existía sucio
  /// con `caja4u_desktop_brand_v3_migrated = true`, sin pisar cambios futuros hechos dentro de `v2.2.4+`.
  static bool reconcileLegacyPreferencesMap({
    required Map<String, dynamic> legacyMap,
    required Map<String, dynamic> newMap,
    required int legacyMtimeMs,
    required bool legacyIsNewer,
    bool forceLegacySync = false,
  }) {
    bool changed = false;
    final int? lastSyncedMtimeMs =
        (newMap['flutter.legacy_prefs_synced_mtime_ms'] as num?)?.toInt();

    final bool legacyUpdatedSinceLastSync = lastSyncedMtimeMs == null
        ? (legacyIsNewer || forceLegacySync)
        : (legacyMtimeMs > lastSyncedMtimeMs);

    const reconciledKeys = <String>{
      'flutter.pos_api',
      'flutter.pos_api_local',
      'flutter.pos_api_remote',
      'flutter.backend_install_path',
      'flutter.assigned_register_id',
      'flutter.assigned_cash_register_id',
      'flutter.update_channel',
      'flutter.license_ota_token',
    };

    for (final entry in legacyMap.entries) {
      final key = entry.key;
      final legacyVal = entry.value;
      if (!newMap.containsKey(key)) {
        if (legacyVal != null) {
          newMap[key] = legacyVal;
          changed = true;
        }
      } else if (reconciledKeys.contains(key) && legacyVal != null) {
        final currentNewVal = newMap[key]?.toString() ?? '';
        final legacyValStr = legacyVal.toString().trim();
        if (legacyValStr.isEmpty) continue;

        final bool newIsFactoryDefault =
            (key == 'flutter.pos_api' || key == 'flutter.pos_api_local') &&
                currentNewVal.contains('192.168.1.200');

        if (currentNewVal != legacyVal.toString() &&
            (newIsFactoryDefault || legacyUpdatedSinceLastSync)) {
          newMap[key] = legacyVal;
          changed = true;
        }
      }
    }

    if (lastSyncedMtimeMs != legacyMtimeMs &&
        (changed || lastSyncedMtimeMs == null || legacyUpdatedSinceLastSync)) {
      newMap['flutter.legacy_prefs_synced_mtime_ms'] = legacyMtimeMs;
      changed = true;
    }

    return changed;
  }

  /// Limpia los archivos de estado OTA tras mostrar el resultado al usuario.
  /// El updater_log.txt NO se elimina — queda para soporte técnico.
  static void clearState() {
    for (final file in [_resultFile, _pendingFile]) {
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
    }
  }

  /// Path absoluto del log para que el soporte técnico lo encuentre fácilmente.
  static String get logPath => _logFile.path;
}
