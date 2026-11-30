import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/config/app_config.dart';
import '../../../../core/presentation/widgets/app_modal_shell.dart';
import '../../../../core/theme/app_theme.dart';
import '../../data/models/update_info.dart';
import '../../data/services/backend_ota_installer_service.dart';
import '../../data/services/update_service.dart';
import '../../data/services/win32_silent_process.dart';

class UpdateDialog extends StatefulWidget {
  /// Indica si actualmente hay un `UpdateDialog` montado en pantalla (evita diálogos duplicados).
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
  String _backendLog = '';
  bool _showLog = false;
  String? _backendTargetDir;
  String? _effectiveBridgeFromVersion;

  @override
  void initState() {
    super.initState();
    UpdateDialog.isDialogActive = true;
    _effectiveBridgeFromVersion = widget.bridgeFromVersion;
    if (_effectiveBridgeFromVersion != null &&
        _effectiveBridgeFromVersion!.trim().isNotEmpty) {
      final fromLabel =
          UpdateService.formatVersionTag(_effectiveBridgeFromVersion);
      _status =
          'Finalizando actualización integral del Servidor Local ($fromLabel → v${widget.updateInfo.version})...';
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
      _progress = 0.0;
      _status = 'Descargando actualización...';
    });

    try {
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(minutes: 10),
        ),
      );

      final installPath = File(Platform.resolvedExecutable).parent.path;
      final updaterPath = p.join(installPath, 'updater.exe');
      final prefs = await SharedPreferences.getInstance();
      String? resolvedBackendPath;

      // ─────────────────────────────────────────────────────────────────
      // PROTECCIÓN MULTI-CAJA LAN Y RESOLUCIÓN DE RUTA DEL SERVIDOR LOCAL
      // ─────────────────────────────────────────────────────────────────
      if (!_isFrontend) {
        final currentApiUrl =
            prefs.getString('pos_api') ?? AppConfig.kApiBaseUrl;

        final bool pointsToThisMachine =
            await UpdateDialog.doesApiUrlPointToThisMachine(currentApiUrl);
        if (!pointsToThisMachine) {
          final remoteHost = Uri.tryParse(currentApiUrl)?.host ?? currentApiUrl;
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _status =
                  '⚠️ Esta terminal está conectada al Servidor remoto ($remoteHost).\n\n'
                  'La actualización del Servidor debe ejecutarse directamente desde la PC Servidor principal ($remoteHost).';
            });
          }
          return;
        }

        // Si el label inicial de origen no era numérico, refrescarlo desde /version-check
        if (_effectiveBridgeFromVersion != null &&
            !UpdateService.isNumericVersion(_effectiveBridgeFromVersion)) {
          final probed =
              await UpdateService().probeLocalBackendVersion(prefsOverride: prefs);
          if (UpdateService.isNumericVersion(probed) && mounted) {
            setState(() => _effectiveBridgeFromVersion = probed);
          }
        }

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
              break;
            }
            if (response.statusCode >= 500 && attempt < 3) {
              await Future<void>.delayed(const Duration(milliseconds: 500));
              continue;
            }
            break;
          } catch (_) {
            if (attempt < 3) {
              await Future<void>.delayed(const Duration(milliseconds: 500));
            }
          }
        }

        if (resolvedBackendPath == null || resolvedBackendPath.isEmpty) {
          final configuredBackendPath = prefs.getString('backend_install_path');
          if (configuredBackendPath != null &&
              configuredBackendPath.isNotEmpty) {
            resolvedBackendPath = configuredBackendPath;
          } else if (Directory(r'C:\laragon\www\Sistema_POS\pos-backend')
              .existsSync()) {
            resolvedBackendPath = r'C:\laragon\www\Sistema_POS\pos-backend';
          } else {
            final relPath = p.join(
              File(Platform.resolvedExecutable).parent.parent.path,
              'pos-backend',
            );
            if (Directory(relPath).existsSync()) {
              resolvedBackendPath = relPath;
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

        final localArtisanFile = File(p.join(resolvedBackendPath, 'artisan'));
        if (!localArtisanFile.existsSync()) {
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _status =
                  '⚠️ Esta terminal es una Caja Secundaria conectada por red.\n\n'
                  'El Servidor (Backend) debe actualizarse directamente desde la PC Servidor principal donde está instalado Laragon.';
            });
          }
          return;
        }
      } else {
        // FRONTEND (Fase 1): requiere updater.exe nativo C++ en installPath
        if (!File(updaterPath).existsSync()) {
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _isComplete = false;
              _status =
                  '❌ No se encontró el actualizador nativo (updater.exe) en $installPath.';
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
      final zipPath = p.join(Directory.systemTemp.path, zipName);
      final downloadUrl = widget.updateInfo.effectiveDownloadUrl;

      await dio.download(
        downloadUrl,
        zipPath,
        onReceiveProgress: (received, total) {
          if (total != -1 && mounted) {
            final dlFrac = received / total;
            setState(() {
              _progress = _isFrontend ? dlFrac : (dlFrac * 0.40);
              final mb = (received / 1024 / 1024).toStringAsFixed(1);
              final totalMb = (total / 1024 / 1024).toStringAsFixed(1);
              _status = 'Descargando paquete... $mb / $totalMb MB';
            });
          }
        },
      );

      // Verificación criptográfica SHA-256 del paquete descargado
      if (widget.updateInfo.effectiveSha256Checksum != null) {
        if (mounted) {
          setState(
            () => _status = 'Verificando integridad del paquete (SHA-256)...',
          );
        }
        final downloadedFile = File(zipPath);
        final isIntegrityValid =
            await widget.updateInfo.verifyFileIntegrity(downloadedFile);
        if (!isIntegrityValid) {
          try {
            if (downloadedFile.existsSync()) downloadedFile.deleteSync();
          } catch (_) {}
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _status =
                  '❌ Error de seguridad: El archivo descargado está corrupto o su firma SHA-256 no coincide.';
            });
          }
          return;
        }
      }

      final targetDir = _isFrontend ? installPath : resolvedBackendPath!;
      final componentArg = _isFrontend ? 'frontend' : 'backend';

      await _writePendingState(
        installPath: installPath,
        component: componentArg,
        version: widget.updateInfo.version,
        zipPath: zipPath,
        targetDir: targetDir,
      );

      if (_isFrontend) {
        // ───────────────────────────────────────────────────────────────
        // FASE 1 (FRONTEND): Lanzar updater.exe C++ WIN32 directamente vía
        // ShellExecuteExW("runas") SIN escribir scripts .ps1 ni invocar PowerShell.
        // ───────────────────────────────────────────────────────────────
        try {
          final oldRes = File(p.join(targetDir, 'ota_result.txt'));
          if (oldRes.existsSync()) oldRes.deleteSync();
        } catch (_) {}

        if (mounted) {
          setState(() {
            _status = _isFull
                ? '⚠️ Aceptá el permiso de Administrador para actualizar la App.\nAl reiniciar, el Servidor Local se actualizará automáticamente.'
                : '⚠️ Aceptá el permiso de Administrador para instalar la actualización.';
          });
        }

        final params =
            '--component=frontend "--target-dir=$targetDir" "--zip-path=$zipPath"';
        final elevRes = await Win32SilentProcess.runElevated(
          executable: updaterPath,
          parameters: params,
          workingDirectory: installPath,
          showCmd: 1, // SW_SHOWNORMAL (SUBSYSTEM:WINDOWS -> cero consola negra)
          waitForExit: false,
        );

        if (!elevRes.launched) {
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _isComplete = false;
              _status = elevRes.uacCancelled
                  ? '⚠️ Se canceló el permiso de Administrador (UAC). Aceptá el permiso al reintentar para instalar la actualización.'
                  : '❌ No se pudo iniciar updater.exe (código Win32: ${elevRes.win32ErrorCode}).';
            });
          }
          return;
        }

        // updater.exe C++ ya está en ejecución independiente esperando liberación del lock
        exit(0);
      } else {
        // ───────────────────────────────────────────────────────────────
        // FASE 2 (BACKEND): Ejecutar 100% dentro de Sistema_POS.exe mediante
        // BackendOtaInstallerService (Isolate + CREATE_NO_WINDOW, sin updater.exe ni .ps1).
        // ───────────────────────────────────────────────────────────────
        _backendTargetDir = targetDir;
        if (mounted) {
          setState(() {
            _showLog = true;
            _progress = 0.42;
            _status = 'Aplicando actualización del Servidor Local...';
          });
        }

        final installer = BackendOtaInstallerService();
        final installRes = await installer.installBackendUpdate(
          zipPath: zipPath,
          targetDir: targetDir,
          targetVersion: widget.updateInfo.version,
          incomingVendorHash: widget.updateInfo.vendorHash,
          installPathForCleanup: installPath,
          onProgress: ({
            required double progress,
            required String status,
            required String recentLog,
          }) {
            if (!mounted) return;
            setState(() {
              _progress = (0.40 + (progress * 0.56)).clamp(0.40, 0.96);
              _status = status;
              _backendLog = recentLog;
            });
          },
        );

        if (!installRes.success) {
          if (mounted) {
            setState(() {
              _isDownloading = false;
              _isComplete = false;
              _backendLog = installRes.fullLog;
              _showLog = true;
              if (installRes.uacCancelled) {
                _status =
                    '⚠️ Se canceló el permiso de Administrador (UAC). Aceptá el permiso al reintentar para completar la actualización del Servidor Local.';
              } else {
                _status =
                    '❌ ${installRes.errorDetail ?? "Error durante la actualización del Servidor Local. Revisá el log para más detalles."}';
              }
            });
          }
          return;
        }

        if (mounted) {
          setState(() {
            _progress = 0.98;
            _status = 'Verificando versión del servidor local...';
          });
        }

        final currentApiUrl =
            prefs.getString('pos_api') ?? AppConfig.kApiBaseUrl;
        for (int i = 0; i < 12; i++) {
          try {
            final pingUri = Uri.parse(
              '$currentApiUrl/version-check?t=${DateTime.now().millisecondsSinceEpoch}_$i',
            );
            final pingRes =
                await http.get(pingUri).timeout(const Duration(seconds: 3));
            if (pingRes.statusCode == 200) {
              final pingData = json.decode(pingRes.body);
              final reportedVer = pingData['version']?.toString().trim() ?? '';
              if (reportedVer == widget.updateInfo.version) {
                UpdateService.lastVerifiedBackendVersion = reportedVer;
                break;
              }
            }
          } catch (_) {}
          await Future<void>.delayed(const Duration(milliseconds: 900));
        }

        await prefs.setString('backend_version', widget.updateInfo.version);
        await prefs.remove(UpdateService.kPendingBackendOtaTargetPrefKey);
        await prefs.remove(UpdateService.kPendingBackendOtaChannelHintPrefKey);
        await _clearPendingState(installPath);

        try {
          await UpdateService().checkUpdate(throwErrors: false);
        } catch (_) {}
        if (widget.onBackendSyncCompleted != null) {
          try {
            await widget.onBackendSyncCompleted!();
          } catch (_) {}
        }

        if (mounted) {
          setState(() {
            _isDownloading = false;
            _isComplete = true;
            _progress = 1.0;
            _backendLog = installRes.fullLog;
            _showLog = false;
            _status =
                '✅ ¡Actualización instalada correctamente! (v${widget.updateInfo.version})\n'
                'La Aplicación, el Servidor Local y la Base de Datos ya están sincronizados y listos para operar.';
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

  Future<void> _writePendingState({
    required String installPath,
    required String component,
    required String version,
    required String zipPath,
    required String targetDir,
  }) async {
    try {
      final pendingFile = File(p.join(installPath, 'ota_pending.json'));
      pendingFile.writeAsStringSync(
        jsonEncode({
          'component': component,
          'version': version,
          'zip_path': zipPath,
          'target_dir': targetDir,
          'started_at': DateTime.now().toIso8601String(),
        }),
      );
    } catch (_) {}
  }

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
    final bool isBridgeContinuation = _effectiveBridgeFromVersion != null &&
        _effectiveBridgeFromVersion!.trim().isNotEmpty;
    final String fromTag =
        UpdateService.formatVersionTag(_effectiveBridgeFromVersion);
    final String componentLabel = isBridgeContinuation
        ? 'Servidor Local ($fromTag → v${widget.updateInfo.version})'
        : _isFull
            ? 'Actualización Integral del Sistema'
            : _isFrontend
                ? 'App (Frontend)'
                : 'Servidor (Backend)';
    final String componentDescription = isBridgeContinuation
        ? 'Finalizando actualización integral del Servidor Local ($fromTag → v${widget.updateInfo.version}). Se aplicarán automáticamente paquetes, variables .env, migraciones de Base de Datos y tareas en segundo plano.'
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
            ? '¡Actualización instalada correctamente! (v${widget.updateInfo.version})'
            : (isBridgeContinuation
                ? 'Finalizando Actualización Integral'
                : _isFull
                    ? 'Actualización del Sistema'
                    : 'Actualización Disponible'),
        subtitle: _isComplete
            ? 'Sistema sincronizado en v${widget.updateInfo.version} y listo para operar'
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
                  maxHeight: MediaQuery.of(context).size.height * 0.28,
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
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _isComplete
                      ? Colors.green.shade50
                      : AppColors.surfaceMuted,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _isComplete
                        ? Colors.green.shade300
                        : AppColors.border,
                  ),
                ),
                child: Text(
                  _status,
                  style: TextStyle(
                    color: _status.startsWith('Error') ||
                            _status.startsWith('❌')
                        ? AppColors.danger
                        : _status.startsWith('⚠️')
                            ? AppColors.amber
                            : Colors.green.shade800,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                  ),
                ),
              ),
            ],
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
                  height: 170,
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
                            reverse: true,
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
              label: const Text('Continuar'),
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
