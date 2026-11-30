import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../providers/auth_provider.dart';
import '../widgets/rescue_pin_change_dialog.dart';
import '../../../../core/utils/snack_bar_service.dart';
import '../../../settings/presentation/providers/settings_provider.dart';
import '../../../cash_register/presentation/providers/cash_register_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../../updater/data/services/update_service.dart';
import '../../../updater/data/services/ota_startup_checker.dart';
import '../../../updater/presentation/widgets/update_dialog.dart';
import '../../../updater/data/models/update_info.dart';
import '../../../updater/data/services/mobile_update_service.dart';
import '../../../updater/presentation/widgets/mobile_update_dialog.dart';
import '../../../../core/config/app_config.dart';
import '../../../../core/presentation/widgets/app_modal_shell.dart';
import '../../../../core/presentation/widgets/caja4u_startup_splash.dart';
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with SingleTickerProviderStateMixin {
  String _pin = '';
  String? _errorDetail;
  static const int _pinLength = 4;

  // ── FocusNode dedicado al listener del teclado físico ────────────
  late final FocusNode _keyboardFocus;
  late final AnimationController _bootTransitionCtrl;
  late final Animation<double> _logoGlideAnim;
  late final Animation<double> _cardExpandAnim;
  late final Animation<double> _keypadRevealAnim;
  
  UpdateInfo? _frontendUpdate;
  UpdateInfo? _backendUpdate;
  String? _localServerSplitBrainBackendVersion;
  bool _autoSyncAttemptFailed = false;
  String? _remoteMainServerPendingNotice;
  bool _retryingSplitBrainSync = false;
  String _appVersion = '';
  bool _updateCheckCompleted = false;
  bool _waitingForSplash = false;
  final GlobalKey _logoSlotKey = GlobalKey();
  double? _measuredStartDy;
  Size? _lastMeasuredViewport;

  @override
  void initState() {
    super.initState();
    _keyboardFocus = FocusNode(debugLabel: 'PinKeyboard');
    _bootTransitionCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 820),
    );
    _logoGlideAnim = CurvedAnimation(
      parent: _bootTransitionCtrl,
      curve: const Interval(0.0, 0.72, curve: Curves.easeOutCubic),
    );
    _cardExpandAnim = CurvedAnimation(
      parent: _bootTransitionCtrl,
      curve: const Interval(0.08, 0.78, curve: Curves.easeOutCubic),
    );
    _keypadRevealAnim = CurvedAnimation(
      parent: _bootTransitionCtrl,
      curve: const Interval(0.28, 1.0, curve: Curves.easeOutCubic),
    );

    _waitingForSplash = Caja4uStartupSplash.isOverlayActiveNotifier.value;
    if (_waitingForSplash) {
      Caja4uStartupSplash.isOverlayActiveNotifier
          .addListener(_onSplashOverlayChanged);
    } else {
      _bootTransitionCtrl.forward();
    }

    // Bulletproof #2: Esperar que el primer frame esté completamente
    // renderizado antes de pedir el foco. En Windows, autofocus puede
    // ser silenciosamente ignorado si la ventana aún no tiene el foco
    // del SO en el primer build tick.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureLogoStartDy();
      if (mounted && !_waitingForSplash) _keyboardFocus.requestFocus();
      _checkForUpdates(); // Chequeo pasivo OTA
    });
  }

  void _measureLogoStartDy() {
    if (!mounted) return;
    final RenderObject? ro = _logoSlotKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) return;
    final double screenCenterY = MediaQuery.sizeOf(context).height / 2;
    final double logoRestCenterY =
        ro.localToGlobal(ro.size.center(Offset.zero)).dy;
    final double dy = screenCenterY - logoRestCenterY;
    if (_measuredStartDy == null || (_measuredStartDy! - dy).abs() > 0.5) {
      setState(() => _measuredStartDy = dy);
    }
  }

  void _onSplashOverlayChanged() {
    if (!Caja4uStartupSplash.isOverlayActiveNotifier.value && _waitingForSplash) {
      _waitingForSplash = false;
      Caja4uStartupSplash.isOverlayActiveNotifier
          .removeListener(_onSplashOverlayChanged);
      if (!mounted) return;
      _measureLogoStartDy();
      _bootTransitionCtrl.forward();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _keyboardFocus.requestFocus();
        _maybeAutoStartBackendBridge();
      });
    }
  }

  /// Lanza automáticamente (100% manos libres, sin clic manual) la Fase 2 del OTA Bridge
  /// en cuanto la pantalla de Login está activa e interactiva y detecta `backendVersion < appVersion`
  /// en la PC Servidor Local, protegido por `UpdateService.autoBackendSyncTriggeredThisSession`
  /// para jamás entrar en bucle infinito si falla internet o el usuario cancela UAC.
  void _maybeAutoStartBackendBridge() {
    if (!mounted || AppConfig.isMobile || _waitingForSplash) return;
    if (_localServerSplitBrainBackendVersion == null) return;
    if (UpdateService.autoBackendSyncTriggeredThisSession) return;
    if (UpdateDialog.isDialogActive || _retryingSplitBrainSync) return;

    UpdateService.autoBackendSyncTriggeredThisSession = true;
    unawaited(_triggerSplitBrainServerUpdate(isAutoContinuation: true));
  }

  Future<void> _checkForUpdates() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() => _appVersion = packageInfo.version);
      }

      final isMobile = AppConfig.isMobile;

      if (isMobile) {
        final update = await MobileUpdateService.checkForUpdate();
        if (mounted) {
          setState(() {
            _frontendUpdate = update;
            _backendUpdate = null;
            _updateCheckCompleted = true;
          });
          
          if (update != null && update.canAutoUpdate && update.isCritical) {
            showDialog(
              context: context,
              barrierDismissible: false,
              builder: (_) => MobileUpdateDialog(updateInfo: update),
            );
          }
        }
        return;
      }

      // throwErrors: false garantiza que si cae internet justo al relanzar la App tras Fase 1,
      // igual recibimos `hasLocalServerSplitBrain` / `hasRemoteServerBehindApp` desde la LAN/localhost
      // (y `result.serverChecked == false` impide mostrar falsamente 'AL DÍA').
      final result = await UpdateService().checkUpdate(throwErrors: false);
      final String? resolvedVerCandidate =
          UpdateService.isNumericVersion(result.currentRemoteBackendVersion)
              ? result.currentRemoteBackendVersion
              : (UpdateService.isNumericVersion(
                      UpdateService.lastVerifiedBackendVersion)
                  ? UpdateService.lastVerifiedBackendVersion
                  : 'versión anterior');
      final String? splitBrainVer =
          result.hasLocalServerSplitBrain ? resolvedVerCandidate : null;

      String? remotePendingNotice;
      if (result.isSecondaryLanTerminal &&
          (result.waitingForMainServerUpdate ||
              result.hasRemoteServerBehindApp)) {
        final hostLabel = (result.remoteServerHost != null &&
                result.remoteServerHost!.trim().isNotEmpty)
            ? result.remoteServerHost!.trim()
            : 'PC Servidor Principal';
        final curRemote = (result.currentRemoteBackendVersion.isNotEmpty &&
                result.currentRemoteBackendVersion != '0.0.0')
            ? ' — actual v${result.currentRemoteBackendVersion}'
            : '';
        final targetVer = result.waitingMainServerTargetVersion ??
            (_appVersion.isNotEmpty ? _appVersion : result.currentFrontendVersion);
        remotePendingNotice =
            'Esperando que se actualice la PC Servidor Principal ($hostLabel$curRemote) a v$targetVer.';
      }

      if (result.hasAny && !result.canAutoUpdate) {
        if (mounted) {
          setState(() {
            _frontendUpdate = null;
            _backendUpdate = null;
            _localServerSplitBrainBackendVersion = splitBrainVer;
            _remoteMainServerPendingNotice = remotePendingNotice;
            _updateCheckCompleted = result.serverChecked;
          });
          if (!_waitingForSplash && splitBrainVer != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _maybeAutoStartBackendBridge();
            });
          }
        }
        return;
      }

      // Si el usuario sigue pacientemente en la pantalla de login:
      if (mounted) {
        // Actualización crítica del frontend → diálogo bloqueante
        if (result.frontendUpdate != null &&
            result.frontendUpdate!.canAutoUpdate &&
            result.frontendUpdate!.isCritical) {
          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (_) => UpdateDialog(
              updateInfo: result.frontendUpdate!,
              isFullSystemUpdate: result.isFullSystemUpdate,
            ),
          );
          return;
        }

        setState(() {
          _frontendUpdate = result.frontendUpdate;
          _backendUpdate = result.backendUpdate;
          _localServerSplitBrainBackendVersion = splitBrainVer;
          _remoteMainServerPendingNotice = remotePendingNotice;
          _updateCheckCompleted = result.serverChecked;
        });

        if (!_waitingForSplash && splitBrainVer != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _maybeAutoStartBackendBridge();
          });
        }
      } else {
        // El usuario entró rápido y el login ya se destruyó → popup global
        final globalContext = AppConfig.navigatorKey.currentContext;
        if (globalContext != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!globalContext.mounted) return;
            if (result.frontendUpdate != null) {
              showDialog(
                context: globalContext,
                barrierDismissible: !result.frontendUpdate!.isCritical,
                builder: (_) => UpdateDialog(
                  updateInfo: result.frontendUpdate!,
                  isFullSystemUpdate: result.isFullSystemUpdate,
                ),
              );
            } else if (result.backendUpdate != null) {
              showDialog(
                context: globalContext,
                barrierDismissible: !result.backendUpdate!.isCritical,
                builder: (_) => UpdateDialog(updateInfo: result.backendUpdate!),
              );
            }
          });
        }
      }
    } catch (e) {
      // Fallo de red u otro error silencioso: no mostramos 'AL DÍA'
    }
  }



  @override
  void dispose() {
    Caja4uStartupSplash.isOverlayActiveNotifier
        .removeListener(_onSplashOverlayChanged);
    _bootTransitionCtrl.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  // ─────────────────────────────────────────────────────────────────
  // Handler del teclado físico (API moderna: onKeyEvent)
  // Mapea: fila superior de números + Numpad lateral + Backspace +
  //        Escape + Enter/NumpadEnter
  // ─────────────────────────────────────────────────────────────────
  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    // Solo procesamos KeyDownEvent — evita doble disparo (down + up + repeat)
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    // ── Dígitos: fila superior (digit0-9) + Numpad (numpad0-9) ──────
    // 1. event.character respeta el layout del sistema operativo.
    // 2. Si event.character es null (común en eventos raw de Numpad físico en Windows/Android),
    //    macheamos directamente contra LogicalKeyboardKey.
    final char = event.character;
    String? digit = (char != null && RegExp(r'^\d$').hasMatch(char)) ? char : null;
    if (digit == null) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) {
        digit = '0';
      } else if (key == LogicalKeyboardKey.digit1 || key == LogicalKeyboardKey.numpad1) {
        digit = '1';
      } else if (key == LogicalKeyboardKey.digit2 || key == LogicalKeyboardKey.numpad2) {
        digit = '2';
      } else if (key == LogicalKeyboardKey.digit3 || key == LogicalKeyboardKey.numpad3) {
        digit = '3';
      } else if (key == LogicalKeyboardKey.digit4 || key == LogicalKeyboardKey.numpad4) {
        digit = '4';
      } else if (key == LogicalKeyboardKey.digit5 || key == LogicalKeyboardKey.numpad5) {
        digit = '5';
      } else if (key == LogicalKeyboardKey.digit6 || key == LogicalKeyboardKey.numpad6) {
        digit = '6';
      } else if (key == LogicalKeyboardKey.digit7 || key == LogicalKeyboardKey.numpad7) {
        digit = '7';
      } else if (key == LogicalKeyboardKey.digit8 || key == LogicalKeyboardKey.numpad8) {
        digit = '8';
      } else if (key == LogicalKeyboardKey.digit9 || key == LogicalKeyboardKey.numpad9) {
        digit = '9';
      }
    }

    if (digit != null) {
      _onKeypadTap(digit);
      return KeyEventResult.handled;
    }

    // ── Borrar último dígito: Backspace ──────────────────────────────
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      _onKeypadTap('del');
      return KeyEventResult.handled;
    }

    // ── Limpiar todo: Escape o Delete ─────────────────────────────────
    if (event.logicalKey == LogicalKeyboardKey.escape ||
        event.logicalKey == LogicalKeyboardKey.delete) {
      _onKeypadTap('clr');
      return KeyEventResult.handled;
    }

    // ── Submit: Enter o Numpad Enter ──────────────────────────────────
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      if (_pin.length == _pinLength) _submitPin();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  // ─────────────────────────────────────────────────────────────────
  // Fuente única de verdad para la lógica del PIN.
  // Llamado tanto por el teclado físico como por los botones táctiles.
  // ─────────────────────────────────────────────────────────────────
  void _onKeypadTap(String value) {
    // Ignorar entrada mientras se procesa un login o se transiciona al home (evita doble submit)
    if (_isSubmitting || _isNavigating || context.read<AuthProvider>().isLoading) return;

    if (value == 'clr') {
      setState(() {
        _pin = '';
        _errorDetail = null;
      });
    } else if (value == 'del') {
      if (_pin.isNotEmpty) {
        setState(() => _pin = _pin.substring(0, _pin.length - 1));
      }
    } else {
      if (_pin.length < _pinLength) {
        setState(() => _pin += value);
        if (_pin.length == _pinLength) _submitPin();
      }
    }
  }

  bool _isSubmitting = false;
  bool _isNavigating = false;

  Future<void> _triggerSplitBrainServerUpdate({
    bool isAutoContinuation = false,
  }) async {
    if (_retryingSplitBrainSync || UpdateDialog.isDialogActive) return;
    setState(() {
      _retryingSplitBrainSync = true;
      _errorDetail = null;
    });
    try {
      UpdateInfo? targetBackend =
          (isAutoContinuation && _backendUpdate != null && _backendUpdate!.canAutoUpdate)
              ? _backendUpdate
              : null;
      String? splitBrainVer = _localServerSplitBrainBackendVersion;
      String? blockReason;

      if (targetBackend == null) {
        final result = await UpdateService().checkUpdate(throwErrors: true);
        if (!mounted) return;
        splitBrainVer = result.hasLocalServerSplitBrain
            ? (UpdateService.isNumericVersion(result.currentRemoteBackendVersion)
                ? result.currentRemoteBackendVersion
                : (UpdateService.isNumericVersion(
                        UpdateService.lastVerifiedBackendVersion)
                    ? UpdateService.lastVerifiedBackendVersion
                    : 'versión anterior'))
            : null;
        blockReason = result.otaBlockReason;
        setState(() {
          _frontendUpdate = result.canAutoUpdate ? result.frontendUpdate : null;
          _backendUpdate = result.canAutoUpdate ? result.backendUpdate : null;
          _localServerSplitBrainBackendVersion = splitBrainVer;
          _updateCheckCompleted = true;
        });

        if (splitBrainVer == null) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove(UpdateService.kPendingBackendOtaTargetPrefKey);
          await prefs.remove(UpdateService.kPendingBackendOtaChannelHintPrefKey);
          OtaStartupChecker.clearState();
          setState(() => _autoSyncAttemptFailed = false);
          return;
        }
        if (result.backendUpdate != null && result.backendUpdate!.canAutoUpdate) {
          targetBackend = result.backendUpdate;
        }
      }

      // Si el primer chequeo al arrancar sufrió un HTTP 500 aislado y dejó un fallback no numérico,
      // sondeamos /version-check antes de abrir el diálogo para mostrar la versión exacta (ej. v1.8.5).
      if (targetBackend != null && !UpdateService.isNumericVersion(splitBrainVer)) {
        final probed = await UpdateService().probeLocalBackendVersion();
        if (UpdateService.isNumericVersion(probed)) {
          splitBrainVer = probed;
          if (mounted) {
            setState(() => _localServerSplitBrainBackendVersion = probed);
          }
        }
      }

      if (targetBackend != null && mounted) {
        Future<void> syncCompletedUiRefresh() async {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove(UpdateService.kPendingBackendOtaTargetPrefKey);
          await prefs.remove(UpdateService.kPendingBackendOtaChannelHintPrefKey);
          OtaStartupChecker.clearState();
          if (mounted) {
            setState(() {
              _localServerSplitBrainBackendVersion = null;
              _backendUpdate = null;
              _autoSyncAttemptFailed = false;
              _errorDetail = null;
            });
          }
          try {
            if (mounted) {
              await context.read<SettingsProvider>().loadSettings(isSilent: true);
            }
          } catch (_) {}
          if (mounted) {
            await _checkForUpdates();
          }
        }

        final completed = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (_) => UpdateDialog(
            updateInfo: targetBackend!,
            autoStart: true,
            bridgeFromVersion: splitBrainVer,
            onBackendSyncCompleted: syncCompletedUiRefresh,
          ),
        );
        if (completed == true && mounted) {
          await syncCompletedUiRefresh();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _keyboardFocus.requestFocus();
          });
        } else if (mounted) {
          setState(() {
            _autoSyncAttemptFailed = true;
            _errorDetail ??=
                'La actualización automática del Servidor Local se detuvo o fue cancelada. Tocá "Reintentar actualización del Servidor Local" para completarla.';
          });
        }
      } else if (mounted) {
        setState(() {
          _autoSyncAttemptFailed = true;
          _errorDetail =
              'No se pudo iniciar automáticamente la descarga del Servidor v$_appVersion (${blockReason ?? "paquete aún no disponible"}). Verificá la conexión y tocá "Reintentar actualización del Servidor Local".';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _autoSyncAttemptFailed = true;
          _errorDetail = e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted) {
        setState(() => _retryingSplitBrainSync = false);
      }
    }
  }

  Future<void> _submitPin() async {
    if (_isSubmitting || _isNavigating) return;
    if (_localServerSplitBrainBackendVersion != null) {
      final serverTag = UpdateService.formatVersionTag(
        _localServerSplitBrainBackendVersion,
      );
      setState(() {
        _pin = '';
        _errorDetail =
            'El Servidor Local sigue en $serverTag mientras la App ya está en v$_appVersion. Completá la actualización del Servidor antes de ingresar.';
      });
      return;
    }
    
    setState(() => _isSubmitting = true);
    try {
      final provider = context.read<AuthProvider>();
      final success = await provider.verifyPin(_pin);
      
      if (mounted) {
        if (success) {
          // [Bugfix] Evitar flashes visuales de "Pantalla Bloqueo" y "Turno de caja"
          // si la app arrancó sin red y se reconectó justo en este momento.
          // Forzamos la actualización del estado global ANTES de navegar al home.
          final settingsProv = context.read<SettingsProvider>();
          final cashProv = context.read<CashRegisterProvider>();
          
          await settingsProv.loadSettings(isSilent: true);
          if (!mounted) return;
          
          // R2: Sincronización remota de licencia en segundo plano (fire-and-forget, no bloqueante)
          unawaited(
            settingsProv
                .syncLicenseWithServer(settingsProv.currentApiUrl, isSilent: true)
                .catchError((e) {
              debugPrint('=== LOGIN: Error en sincronización de licencia en segundo plano: $e ===');
            }),
          );
          
          // R3: Omitir verificación de turno en móvil (ahorra 23 queries y ~300ms)
          if (!AppConfig.isMobile) {
            final assignedId = settingsProv.assignedRegisterId;
            debugPrint('=== LOGIN: Verificando turno activo (registerId: ${assignedId > 0 ? assignedId : "null (fallback a Caja Principal)"}) ===');
            await cashProv.checkCurrentShift(registerId: assignedId > 0 ? assignedId : null);
            if (!mounted) return;
            debugPrint('=== LOGIN: Turno detectado: ${cashProv.currentShift != null ? "ID:${cashProv.currentShift!.id} (${cashProv.currentShift!.status})" : "NINGUNO"} ===');
          }

          // ── PROTOCOLO DE RESCATE: forzar cambio de PIN antes de entrar ────
          if (provider.requiresPinChange && mounted) {
            await showDialog(
              context: context,
              barrierDismissible: false,
              builder: (_) => const RescuePinChangeDialog(),
            );
          }
          // ─────────────────────────────────────────────────────────────────

          // Si el diálogo se cerró sin completar el cambio de PIN, abortamos la navegación
          if (provider.requiresPinChange) {
            if (mounted) {
              setState(() {
                _pin = '';
                _errorDetail = 'Debe establecer un nuevo PIN de acceso para ingresar al sistema.';
              });
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _keyboardFocus.requestFocus();
              });
            }
            return;
          }

          if (!mounted) return;

          // Actualizamos la UI de inmediato para mostrar los 4 puntos en verde
          // antes de iniciar la transición de ruta hacia /home.
          setState(() => _isNavigating = true);

          // Encolamos la navegación al final del frame para que el Navigator 
          // no colapse ni arroje !_debugLocked si hay builds en curso o si 
          // el LicenseGuard recién reconstruyó la vista.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              try {
                final userName = provider.currentUser?['name'];
                SnackBarService.success(context, userName != null ? '¡Bienvenido, $userName!' : '¡Bienvenido!');
                Navigator.of(context).pushReplacementNamed('/home');
              } catch (e) {
                if (mounted) {
                  setState(() {
                    _isNavigating = false;
                    _pin = '';
                    _errorDetail = 'Error al navegar al inicio: $e';
                  });
                  _keyboardFocus.requestFocus();
                }
              }
            }
          });
        } else {
          final errorMsg = provider.errorMessage ?? 'Error desconocido';
          SnackBarService.error(context, errorMsg);
          setState(() {
            _pin = '';
            _errorDetail = errorMsg;
          });
          // Re-solicitar foco post-error para que el teclado siga activo
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _keyboardFocus.requestFocus();
          });
        }
      }
    } catch (e) {
      if (mounted) {
        SnackBarService.error(context, 'Error durante el inicio de sesión: $e');
        setState(() {
          _pin = '';
          _errorDetail = 'Error durante el inicio de sesión: $e';
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _keyboardFocus.requestFocus();
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      } else {
        _isSubmitting = false;
      }
    }
  }

  Future<void> _showServerConfigDialog() async {
    final prefs = await SharedPreferences.getInstance();
    final currentUrl = prefs.getString('pos_api') ?? 'http://127.0.0.1/Sistema_POS/pos-backend/public/api';
    
    // Mostrar la URL tal cual, sin intentar extraer solo la IP con regex frágiles
    if (!mounted) return;
    final ctrl = TextEditingController(text: currentUrl);

    try {
      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AppModalShell(
          title: 'Red y Servidor',
          subtitle: 'Conexión a la API del Sistema POS',
          icon: Icons.dns_outlined,
          accent: AppModalAccent.blue,
          compact: true,
          maxWidth: 440,
          useAlertDialogWrapper: true,
          onClose: () => Navigator.pop(ctx),
          bodyPadding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Ingresa la URL o IP completa de la API:',
                style: TextStyle(color: Colors.blueGrey, fontSize: 13),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: ctrl,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: 'URL del Servidor',
                  prefixIcon: const Icon(Icons.wifi),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
          footerActions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            FilledButton.icon(
              onPressed: () async {
                String newUrl = ctrl.text.trim();
                if (newUrl.isNotEmpty) {
                  // --- AUTO-FORMATO UX ---
                  if (!newUrl.startsWith('http')) {
                    if (!newUrl.contains('/')) {
                      final isIp =
                          RegExp(r'^([0-9]{1,3}\.){3}[0-9]{1,3}$').hasMatch(newUrl) ||
                              newUrl == 'localhost';
                      if (isIp) {
                        newUrl = 'http://$newUrl/Sistema_POS/pos-backend/public/api';
                      } else {
                        newUrl = 'https://$newUrl/Sistema_POS/pos-backend/public/api';
                      }
                    } else {
                      newUrl = 'http://$newUrl';
                    }
                  }

                  await prefs.setString('pos_api', newUrl);
                  // Asegurar que actualizamos ambas para no romper el Auto-Fallback
                  await prefs.setString('pos_api_local', newUrl);

                  if (!ctx.mounted) return;
                  Navigator.pop(ctx);
                  SnackBarService.success(
                    context,
                    'Configuración guardada.\nReiniciá la app para aplicar.',
                  );
                }
              },
              icon: const Icon(Icons.save),
              label: const Text('Guardar'),
            ),
          ],
        ),
      );
    } finally {
      ctrl.dispose();
    }

    // Recapturar foco al cerrar el diálogo de configuración
    if (mounted) _keyboardFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<AuthProvider>();
    final Size viewport = MediaQuery.sizeOf(context);
    if (_lastMeasuredViewport != viewport) {
      _lastMeasuredViewport = viewport;
      WidgetsBinding.instance.addPostFrameCallback((_) => _measureLogoStartDy());
    }
    final double splashSize = Caja4uStartupSplash.logoSizeForViewport(viewport);
    // Iguala al píxel el tamaño de la marca del WebP animado (640x640, marca ~51.25%)
    // con caja4u_logo_full.png (184x156 base, marca ~66.50%).
    final double startScale = splashSize * 0.0041885;
    final double fallbackDy = (viewport.height / 2 - 126.0).clamp(0.0, 319.0);
    final double startDy = _measuredStartDy ?? fallbackDy;

    // ── ARQUITECTURA BULLETPROOF ──────────────────────────────────────
    // #1 autofocus: true  → pide foco al montar el widget
    // #2 addPostFrameCallback (initState) → garantiza foco en primer frame
    // #3 GestureDetector (raíz) → re-captura si el usuario toca zona vacía
    return GestureDetector(
      // Bulletproof #3: cualquier tap en zona sin widget → vuelve el foco
      onTap: () => _keyboardFocus.requestFocus(),
      child: Focus(
        focusNode: _keyboardFocus,
        autofocus: true, // Bulletproof #1
        onKeyEvent: _handleKeyEvent,
        child: Scaffold(
          backgroundColor: Caja4uStartupSplash.backgroundColor,
          body: Stack(
            children: [
// Remove this Positioned block entirely from here, it will be placed at the end of the Stack

              SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    child: AnimatedBuilder(
                      animation: _bootTransitionCtrl,
                      builder: (context, _) {
                        final logoT = _logoGlideAnim.value;
                        final cardT = _cardExpandAnim.value;
                        final keyT = _keypadRevealAnim.value;

                        return Container(
                          width: 400,
                          padding: const EdgeInsets.all(40),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: cardT),
                            borderRadius: BorderRadius.circular(24),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.26 * cardT),
                                blurRadius: 24 * cardT,
                                offset: Offset(0, 10 * cardT),
                              ),
                            ],
                          ),
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const SizedBox(height: 8),
                                  KeyedSubtree(
                                    key: _logoSlotKey,
                                    child: RepaintBoundary(
                                      child: ExcludeSemantics(
                                        child: Transform.translate(
                                          offset: Offset(0, startDy * (1.0 - logoT)),
                                          child: Transform.scale(
                                            scale: startScale - ((startScale - 1.0) * logoT),
                                            child: Container(
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(22 * logoT),
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: const Color(0xFF10B981).withValues(
                                                        alpha: 0.18 * logoT * (1.0 - logoT) * 4),
                                                    blurRadius: 28 * cardT,
                                                    spreadRadius: 1.5 * cardT,
                                                  ),
                                                  BoxShadow(
                                                    color: const Color(0xFF121A2D)
                                                        .withValues(alpha: 0.25 * cardT),
                                                    blurRadius: 16 * cardT,
                                                    offset: Offset(0, 8 * cardT),
                                                  ),
                                                ],
                                              ),
                                              child: () {
                                                Widget logoImage = ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(22 * logoT),
                                                  child: Image.asset(
                                                    'assets/caja4u_logo_full.png',
                                                    width: 184,
                                                    height: 156,
                                                    fit: BoxFit.cover,
                                                    errorBuilder: (_, __, ___) => const Icon(
                                                      Icons.point_of_sale_rounded,
                                                      size: 64,
                                                      color: Color(0xFF3B82F6),
                                                    ),
                                                  ),
                                                );
                                                // Al inicio (logoT=0) suaviza las esquinas del PNG sobre #121C33;
                                                // al subir hacia la tarjeta blanca, descubre el borde nítido.
                                                if (logoT < 0.35) {
                                                  final double t = (logoT / 0.35).clamp(0.0, 1.0);
                                                  logoImage = ShaderMask(
                                                    blendMode: BlendMode.dstIn,
                                                    shaderCallback: (bounds) => RadialGradient(
                                                      radius: 0.72 + (0.60 * t),
                                                      colors: const [
                                                        Colors.white,
                                                        Colors.white,
                                                        Colors.transparent,
                                                      ],
                                                      stops: [0.0, 0.74 + (0.26 * t), 1.0],
                                                    ).createShader(bounds),
                                                    child: logoImage,
                                                  );
                                                }
                                                return logoImage;
                                              }(),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  Opacity(
                                    opacity: keyT,
                                    child: Transform.translate(
                                      offset: Offset(0, 22 * (1.0 - keyT)),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const SizedBox(height: 18),
                                          const Text('Ingreso al sistema',
                            style: TextStyle(fontSize: 14, color: Colors.black54)),
                        const SizedBox(height: 32),

                        // ── Indicadores de PIN ────────────────────────
                        RepaintBoundary(
                          child: ExcludeSemantics(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  height: 24,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    mainAxisSize: MainAxisSize.min,
                                    children: List.generate(_pinLength, (index) {
                                      final isAccepted = _isNavigating;
                                      final isActive = isAccepted || index < _pin.length;
                                      final activeColor = isAccepted
                                          ? const Color(0xFF10B981)
                                          : const Color(0xFF3B82F6);
                                      final dotSize = isActive ? 24.0 : 20.0;
                                      return Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 8),
                                        child: SizedBox(
                                          width: 24,
                                          height: 24,
                                          child: Center(
                                            child: AnimatedContainer(
                                              duration: const Duration(milliseconds: 150),
                                              curve: Curves.easeOutCubic,
                                              width: dotSize,
                                              height: dotSize,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                color: isActive ? activeColor : Colors.grey.shade200,
                                                border: Border.all(
                                                  color: isActive ? activeColor : Colors.grey.shade400,
                                                  width: 2,
                                                ),
                                                boxShadow: isActive
                                                    ? [
                                                        BoxShadow(
                                                          color: activeColor.withAlpha(isAccepted ? 90 : 56),
                                                          blurRadius: isAccepted ? 10 : 6,
                                                          spreadRadius: isAccepted ? 1 : 0,
                                                        ),
                                                      ]
                                                    : null,
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    }),
                                  ),
                                ),
                                SizedBox(
                                  height: 16,
                                  child: Center(
                                    child: SizedBox(
                                      width: 128,
                                      height: 3,
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(999),
                                        child: _isNavigating
                                            ? const ColoredBox(color: Color(0xFF10B981))
                                            : (provider.isLoading || _isSubmitting)
                                                ? const LinearProgressIndicator(
                                                    minHeight: 3,
                                                    backgroundColor: Color(0xFFE2E8F0),
                                                    valueColor: AlwaysStoppedAnimation<Color>(
                                                      Color(0xFF3B82F6),
                                                    ),
                                                  )
                                                : const SizedBox.shrink(),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),

                        // ── Alerta Anti-Split-Brain en PC Servidor ────
                        if (_localServerSplitBrainBackendVersion != null) ...[
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.amber.shade50,
                              border: Border.all(color: Colors.amber.shade400),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Actualización del Servidor Local pendiente (${UpdateService.formatVersionTag(_localServerSplitBrainBackendVersion)} → v$_appVersion). Sincronizá la Base de Datos antes de operar.',
                                  style: TextStyle(
                                    color: Colors.amber.shade900,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 8),
                                SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: const Color(0xFF0D9488),
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(vertical: 10),
                                    ),
                                    onPressed: _retryingSplitBrainSync
                                        ? null
                                        : () => _triggerSplitBrainServerUpdate(
                                              isAutoContinuation: false,
                                            ),
                                    icon: _retryingSplitBrainSync
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Icon(Icons.dns_rounded, size: 16),
                                    label: Text(
                                      _retryingSplitBrainSync
                                          ? 'Iniciando actualización...'
                                          : (_autoSyncAttemptFailed ||
                                                  UpdateService
                                                      .autoBackendSyncTriggeredThisSession
                                              ? 'Reintentar actualización del Servidor Local'
                                              : 'Actualizar Servidor Local'),
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                        ] else if (_remoteMainServerPendingNotice != null) ...[
                          // ── Aviso pasivo en Terminal Secundaria LAN ───
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.blue.shade50,
                              border: Border.all(color: Colors.blue.shade200),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _remoteMainServerPendingNotice!,
                                  style: TextStyle(
                                    color: Colors.blue.shade900,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 8),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    onPressed: _checkForUpdates,
                                    icon: const Icon(Icons.refresh_rounded, size: 16),
                                    label: const Text(
                                      'Volver a comprobar',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],

                        // ── Mensaje de error ──────────────────────────
                        if (_errorDetail != null)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: Colors.red.shade50,
                              border: Border.all(color: Colors.red.shade200),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              _errorDetail!,
                              style: TextStyle(color: Colors.red.shade700, fontSize: 12),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        const SizedBox(height: 24),

                        // ── Teclado Numérico Visual ───────────────────
                        // Convive con el teclado físico: ambos llaman
                        // a _onKeypadTap() — single source of truth.
                        SizedBox(
                          width: 280,
                          child: GridView.count(
                            crossAxisCount: 3,
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            crossAxisSpacing: 16,
                            mainAxisSpacing: 16,
                            children: [
                              for (var i = 1; i <= 9; i++) _buildKey(i.toString()),
                              _buildKey('clr', icon: Icons.clear_all),
                              _buildKey('0'),
                              _buildKey('del', icon: Icons.backspace_outlined),
                            ],
                          ),
                        ),

                        // ── Hint visual de teclado físico ────────────
                        const SizedBox(height: 16),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.keyboard, size: 14, color: Colors.grey.shade400),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'También podés usar el teclado físico',
                                style: TextStyle(fontSize: 11, color: Colors.grey.shade400),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        // Botón de configuración de servidor visible dentro del panel
                        IconButton(
                          icon: const Icon(Icons.settings_ethernet, color: Colors.blueGrey, size: 28),
                          tooltip: 'Configurar Servidor',
                          onPressed: (_isSubmitting || _isNavigating) ? null : _showServerConfigDialog,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'by Dev4U • Desarrollamos para vos',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Colors.grey.shade400,
                            letterSpacing: 0.3,
                          ),
                        ),
                                        ],
                                      ),
                                    ),
                                  ),
                      ],
                    ), // Cierre de la Column
                    if (_appVersion.isNotEmpty)
                      Positioned(
                        top: -30,
                        left: 0,
                        right: 0,
                        child: Opacity(
                          opacity: keyT,
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.grey.shade100,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: Colors.grey.shade300),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'v$_appVersion',
                                    style: TextStyle(color: Colors.grey.shade600, fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 1.0),
                                  ),
                                  if (_localServerSplitBrainBackendVersion != null) ...[
                                    const SizedBox(width: 6),
                                    Icon(Icons.warning_amber_rounded, size: 14, color: Colors.amber.shade800),
                                    const SizedBox(width: 2),
                                    Text(
                                      UpdateService.formatServerBadgeLabel(
                                        _localServerSplitBrainBackendVersion,
                                      ),
                                      style: TextStyle(color: Colors.amber.shade900, fontSize: 10, fontWeight: FontWeight.bold),
                                    ),
                                  ] else if (_updateCheckCompleted && _frontendUpdate == null && _backendUpdate == null) ...[
                                    const SizedBox(width: 6),
                                    const Icon(Icons.cloud_done_rounded, size: 14, color: Color(0xFF10B981)),
                                    const SizedBox(width: 2),
                                    const Text(
                                      'AL DÍA',
                                      style: TextStyle(color: Color(0xFF10B981), fontSize: 10, fontWeight: FontWeight.bold),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ), // Cierre del Stack
              );
            },
          ),
                ),
              ),
              ), // Cierre de SafeArea
              Positioned(
                top: 24,
                right: 24,
                child: SafeArea(
                  child: Row(
                    children: [
                      // Badge de update de Frontend (App) - Solo en Escritorio
                    if (_frontendUpdate != null && (!AppConfig.isMobile))
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF673AB7),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () async {
                          final result = await showDialog<bool>(
                            context: context,
                            builder: (_) => UpdateDialog(
                              updateInfo: _frontendUpdate!,
                              isFullSystemUpdate: _backendUpdate != null,
                            ),
                          );
                          if (result == true) {
                            setState(() {
                              _frontendUpdate = null;
                              if (_backendUpdate == null) _updateCheckCompleted = true;
                            });
                            _checkForUpdates();
                          }
                        },
                        icon: const Icon(Icons.monitor, size: 18),
                        label: Text(
                          _backendUpdate != null ? 'Actualiz. Integral' : 'Actualiz. App',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    if (_frontendUpdate != null && _backendUpdate != null && (!AppConfig.isMobile)) const SizedBox(width: 10),

                    // Badge de update de Backend (Servidor) — informativo, se aplica solo si no es móvil
                    if (_backendUpdate != null && (!AppConfig.isMobile))
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _frontendUpdate != null
                              ? Colors.grey.shade400
                              : const Color(0xFF0D9488),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () async {
                          if (_frontendUpdate != null) {
                            SnackBarService.warning(context,
                                'Primero debés actualizar la App para poder actualizar el Servidor con seguridad.');
                            return;
                          }
                          final result = await showDialog<bool>(
                            context: context,
                            builder: (_) => UpdateDialog(updateInfo: _backendUpdate!),
                          );
                          if (result == true) {
                            setState(() {
                              _backendUpdate = null;
                              if (_frontendUpdate == null) _updateCheckCompleted = true;
                            });
                            _checkForUpdates();
                          }
                        },
                        icon: const Icon(Icons.dns_rounded, size: 18),
                        label: const Text('Actualiz. Servidor',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                      ),
                  ],
                ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildKey(String value, {IconData? icon}) {
    return Material(
      color: Colors.grey.shade100,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        // Los botones táctiles no necesitan requestFocus() porque el
        // GestureDetector raíz ya lo maneja globalmente.
        onTap: () => _onKeypadTap(value),
        child: Container(
          alignment: Alignment.center,
          child: icon != null
              ? Icon(icon, color: Colors.black87, size: 28)
              : Text(
                  value,
                  style: const TextStyle(
                      fontSize: 28, fontWeight: FontWeight.bold, color: Colors.black87),
                ),
        ),
      ),
    );
  }
}
