import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/config/app_config.dart';
import '../../../settings/data/models/business_settings_model.dart';
import '../models/update_info.dart';
import 'ota_startup_checker.dart';

class UpdateCheckResult {
  final UpdateInfo? frontendUpdate;
  final UpdateInfo? backendUpdate;
  /// Solo informativo cuando esta PC es una Caja Secundaria LAN y el Servidor Principal
  /// remoto aún está en una versión menor: conserva la versión/novedades sin exponer URL
  /// de descarga ni habilitar `backendUpdate` / `frontendUpdate` en esta terminal.
  final UpdateInfo? remoteBackendPendingInfo;
  final String? remoteServerHost;
  final String currentRemoteBackendVersion;
  final bool remoteServerVersionVerified;
  final bool isSecondaryLanTerminal;
  final bool waitingForMainServerUpdate;
  final String? heldFrontendVersion;
  final String channel;
  final bool serverChecked;
  final String currentFrontendVersion;
  final String? localBackendVendorHash;
  final String? pendingBackendOtaTarget;

  UpdateCheckResult({
    this.frontendUpdate,
    this.backendUpdate,
    this.remoteBackendPendingInfo,
    this.remoteServerHost,
    this.currentRemoteBackendVersion = '',
    this.remoteServerVersionVerified = true,
    this.isSecondaryLanTerminal = false,
    this.waitingForMainServerUpdate = false,
    this.heldFrontendVersion,
    this.channel = 'stable',
    this.serverChecked = true,
    this.currentFrontendVersion = '',
    this.localBackendVendorHash,
    this.pendingBackendOtaTarget,
  });

  bool get hasAny => frontendUpdate != null || backendUpdate != null;
  bool get isBeta => channel.toLowerCase() == 'beta';
  UpdateInfo? get primaryUpdate => frontendUpdate ?? backendUpdate;
  String? get targetVersion => primaryUpdate?.version;
  String? get waitingMainServerTargetVersion =>
      waitingForMainServerUpdate ? remoteBackendPendingInfo?.version : null;
  bool get canAutoUpdate =>
      hasAny &&
      (frontendUpdate?.canAutoUpdate ?? true) &&
      (backendUpdate?.canAutoUpdate ?? true);
  String? get otaBlockReason =>
      (frontendUpdate?.canAutoUpdate == false
          ? frontendUpdate?.otaBlockReason
          : null) ??
      (backendUpdate?.canAutoUpdate == false
          ? backendUpdate?.otaBlockReason
          : null);
  bool get isLifetimeUpgradeBlocked =>
      hasAny && !canAutoUpdate && otaBlockReason == 'lifetime_upgrade_required';
  bool get isFullSystemUpdate =>
      frontendUpdate != null && backendUpdate != null && canAutoUpdate;

  /// Verdadero cuando ESTA computadora es el Servidor Principal local (`!isSecondaryLanTerminal`)
  /// y el Backend local quedó desfasado respecto al Frontend instalado (`backendVersion < appVersion`),
  /// falta el `vendor_hash` esperado habiendo paquete de Backend disponible, o existe la marca persistida
  /// `pending_backend_ota_target` tras completar la Fase 1 del OTA.
  bool get hasLocalServerSplitBrain {
    if (isSecondaryLanTerminal || currentFrontendVersion.isEmpty) {
      return false;
    }
    if (remoteServerVersionVerified &&
        currentRemoteBackendVersion.isNotEmpty &&
        currentRemoteBackendVersion != '0.0.0') {
      final cmp = UpdateService.compareSemver(
        currentRemoteBackendVersion,
        currentFrontendVersion,
      );
      if (cmp < 0) return true;
      if (cmp == 0 &&
          (localBackendVendorHash == null ||
              localBackendVendorHash!.trim().isEmpty) &&
          backendUpdate != null &&
          (backendUpdate!.vendorHash?.trim().isNotEmpty ?? false)) {
        return true;
      }
    }
    final pendingTarget = pendingBackendOtaTarget?.trim() ?? '';
    if (pendingTarget.isNotEmpty &&
        UpdateService.compareSemver(pendingTarget, currentFrontendVersion) ==
            0) {
      if (!remoteServerVersionVerified ||
          currentRemoteBackendVersion.isEmpty ||
          currentRemoteBackendVersion == '0.0.0') {
        return true;
      }
    }
    return false;
  }

  /// Verdadero cuando ESTA computadora es una Terminal Secundaria LAN (`isSecondaryLanTerminal`)
  /// y el Servidor Principal remoto aún está en una versión menor a la App local (`1.8.5 < 2.2.3`).
  bool get hasRemoteServerBehindApp =>
      isSecondaryLanTerminal &&
      remoteServerVersionVerified &&
      currentRemoteBackendVersion.isNotEmpty &&
      currentRemoteBackendVersion != '0.0.0' &&
      currentFrontendVersion.isNotEmpty &&
      UpdateService.compareSemver(
            currentRemoteBackendVersion,
            currentFrontendVersion,
          ) <
          0;

  bool get hasRemoteBackendPendingNotice =>
      isSecondaryLanTerminal &&
      (waitingForMainServerUpdate || remoteBackendPendingInfo != null);
  String? get remoteBackendNotice {
    if (!hasRemoteBackendPendingNotice || remoteBackendPendingInfo == null) {
      return null;
    }
    final hostLabel =
        (remoteServerHost != null && remoteServerHost!.trim().isNotEmpty)
            ? remoteServerHost!.trim()
            : 'PC Principal';
    final targetVer = remoteBackendPendingInfo!.version;
    if (!remoteServerVersionVerified) {
      return 'Hay una actualización v$targetVer disponible, pero no se pudo verificar la versión actual del Servidor Principal ($hostLabel). '
          'Verificá que la PC Principal esté encendida y actualizada antes de actualizar esta Caja.';
    }
    final currentRemoteLabel = currentRemoteBackendVersion.isNotEmpty &&
            currentRemoteBackendVersion != '0.0.0'
        ? ' (actual v$currentRemoteBackendVersion)'
        : '';
    if (heldFrontendVersion != null && heldFrontendVersion!.isNotEmpty) {
      return 'Nueva versión v$targetVer disponible. Primero debés actualizar la PC Servidor Principal ($hostLabel$currentRemoteLabel); '
          'apenas finalice, esta Caja habilitará automáticamente su actualización.';
    }
    return 'Esta Caja está al día${currentFrontendVersion.isNotEmpty ? " (v$currentFrontendVersion)" : ""}. '
        'El Servidor Principal ($hostLabel$currentRemoteLabel) tiene pendiente actualizarse a v$targetVer directamente desde esa PC.';
  }
}

class UpdateService {
  UpdateService._internal();
  static final UpdateService _instance = UpdateService._internal();
  factory UpdateService() => _instance;
  static UpdateService get instance => _instance;

  /// Determina si la URL de la API (`pos_api`) apunta a ESTA misma computadora
  /// (`localhost`, `127.0.0.1`, `::1` o cualquiera de las direcciones IPv4/IPv6
  /// de las interfaces de red locales de esta máquina).
  static Future<bool> doesApiUrlPointToThisMachine(String apiUrl) async {
    if (!kIsWeb && Platform.isAndroid) {
      return false;
    }
    try {
      final uri = Uri.parse(apiUrl.trim());
      final host = uri.host.trim().toLowerCase();
      if (host.isEmpty) return true;
      if (host == 'localhost' || host == '127.0.0.1' || host == '::1') {
        return true;
      }

      // Si no es una IP privada LAN (ej. túnel Cloudflare remoto), no es local
      if (!AppConfig.isPrivateLanIpUrl(apiUrl)) {
        return false;
      }

      final interfaces = await NetworkInterface.list(
        includeLoopback: true,
        type: InternetAddressType.any,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (addr.address.trim().toLowerCase() == host) {
            return true;
          }
        }
      }
      return false;
    } catch (_) {
      return hasLocalBackendInstallation();
    }
  }

  /// Clave en `SharedPreferences` que registra la versión destino cuando la Fase 1 (Frontend)
  /// acaba de completarse y aún resta sincronizar la Fase 2 (Backend) en el Servidor Local.
  static const String kPendingBackendOtaTargetPrefKey =
      'pending_backend_ota_target';

  /// Pista de canal (`beta` | `stable`) extraída de `ota_result.txt` / `ota_manifest.json`
  /// tras completar la Fase 1 del OTA.
  static const String kPendingBackendOtaChannelHintPrefKey =
      'pending_backend_ota_channel_hint';

  /// Última versión verificada del backend local/remoto durante la sesión actual.
  static String? lastVerifiedBackendVersion;

  /// Verdadero cuando ya sabemos que el backend conectado sigue en `< v2.0.0` (ej. `1.8.5`).
  static bool isLocalBackendKnownPreV2() {
    final v = lastVerifiedBackendVersion?.trim() ?? '';
    if (v.isEmpty || v == '0.0.0') return false;
    return compareSemver(v, '2.0.0') < 0;
  }

  /// Guardia en memoria de la sesión actual para garantizar que la auto-continuación manos libres
  /// de Fase 2 (Backend) se dispare automáticamente como máximo 1 sola vez por sesión (evita loops).
  static bool autoBackendSyncTriggeredThisSession = false;

  /// Verifica si existe físicamente una instalación local de `pos-backend` (`artisan`) en este equipo,
  /// revisando `flutter.backend_install_path` y la ruta canónica de Laragon.
  static bool hasLocalBackendInstallation([SharedPreferences? prefs]) {
    if (kIsWeb || !Platform.isWindows) return false;
    try {
      final configured = prefs?.getString('backend_install_path')?.trim() ?? '';
      if (configured.isNotEmpty &&
          File('$configured\\artisan').existsSync()) {
        return true;
      }
      if (File(r'C:\laragon\www\Sistema_POS\pos-backend\artisan')
          .existsSync()) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Notificador global reactivo para mostrar la alerta en la barra de navegación.
  static final ValueNotifier<UpdateCheckResult?> updateNotifier =
      ValueNotifier(null);

  /// Canal activo (`stable` o `beta`) sincronizado en tiempo real.
  static final ValueNotifier<String> channelNotifier = ValueNotifier('stable');

  /// Indica si hay una consulta de actualización en curso.
  static final ValueNotifier<bool> isCheckingNotifier = ValueNotifier(false);

  /// Indica que el cambio de canal (`stable` <-> `beta`) está esperando respuesta del servidor.
  static final ValueNotifier<bool> isSwitchingChannelNotifier =
      ValueNotifier(false);

  /// Versión ocultada voluntariamente por el usuario desde el modal comercial Lifetime.
  static final ValueNotifier<String?> dismissedUpgradeVersionNotifier =
      ValueNotifier(null);

  int _checkGeneration = 0;
  int _activeChecksCount = 0;
  Timer? _pollingTimer;

  http.Client? _testHttpClient;
  Future<String> Function()? _testFrontendVersionProvider;
  Future<bool> Function(String apiUrl)? _testIsLocalMachineChecker;
  bool _forceAllowInDebugForTest = false;

  bool get isPeriodicCheckActive => _pollingTimer?.isActive == true;

  @visibleForTesting
  void configureForTesting({
    http.Client? httpClient,
    Future<String> Function()? frontendVersionProvider,
    Future<bool> Function(String apiUrl)? isLocalMachineChecker,
    bool forceAllowInDebug = false,
  }) {
    _testHttpClient = httpClient;
    _testFrontendVersionProvider = frontendVersionProvider;
    _testIsLocalMachineChecker = isLocalMachineChecker;
    _forceAllowInDebugForTest = forceAllowInDebug;
  }

  @visibleForTesting
  void resetForTesting() {
    stopPeriodicCheck();
    _checkGeneration++;
    _activeChecksCount = 0;
    _testHttpClient = null;
    _testFrontendVersionProvider = null;
    _testIsLocalMachineChecker = null;
    _forceAllowInDebugForTest = false;
    updateNotifier.value = null;
    channelNotifier.value = 'stable';
    isCheckingNotifier.value = false;
    isSwitchingChannelNotifier.value = false;
    dismissedUpgradeVersionNotifier.value = null;
    autoBackendSyncTriggeredThisSession = false;
    lastVerifiedBackendVersion = null;
  }

  Future<bool> _resolveIsLocalMachine(
    String apiUrl,
    SharedPreferences prefs,
  ) async {
    if (_testIsLocalMachineChecker != null) {
      return await _testIsLocalMachineChecker!(apiUrl);
    }
    if (_testHttpClient != null && !prefs.containsKey('pos_api')) {
      return true;
    }
    return await doesApiUrlPointToThisMachine(apiUrl);
  }

  /// Guarda en SharedPreferences la versión comercial cuyo badge fue ocultado en la barra superior.
  Future<void> dismissUpgradeVersion(String version) async {
    final clean = version.trim();
    if (clean.isEmpty) return;
    dismissedUpgradeVersionNotifier.value = clean;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('dismissed_upgrade_version', clean);
    } catch (_) {}
  }

  static String _normalizeChannel(String? raw) {
    return raw?.trim().toLowerCase() == 'beta' ? 'beta' : 'stable';
  }

  /// Indica si una cadena de versión comienza con un dígito SemVer válido (ej. `1.8.5`, `v2.2.7`).
  static bool isNumericVersion(String? raw) {
    var clean = (raw ?? '').trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1).trim();
    }
    if (clean.isEmpty || clean == '0.0.0') return false;
    return RegExp(r'^\d').hasMatch(clean);
  }

  /// Formatea de forma segura una etiqueta de versión anteponiendo `v` únicamente si comienza con dígito,
  /// devolviendo [fallback] (`"versión anterior"`) en cualquier otro caso (jamás produce `"vanterior"`).
  static String formatVersionTag(
    String? raw, {
    String fallback = 'versión anterior',
  }) {
    var clean = (raw ?? '').trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1).trim();
    }
    if (clean.isEmpty || clean == '0.0.0' || !RegExp(r'^\d').hasMatch(clean)) {
      return fallback;
    }
    return 'v$clean';
  }

  /// Formatea el texto del badge superior de desfase de servidor en `LoginScreen`
  /// (ej. `"SERVIDOR v1.8.5"`, o `"SERVIDOR DESFASADO"` si aún no respondió una versión numérica).
  static String formatServerBadgeLabel(String? raw) {
    if (!isNumericVersion(raw)) {
      return 'SERVIDOR DESFASADO';
    }
    final clean = raw!.trim().replaceFirst(RegExp(r'^[vV]'), '').trim();
    return 'SERVIDOR v$clean';
  }

  /// Sondea rápidamente `/version-check` (hasta 3 intentos con pausa corta) para refrescar
  /// la versión numérica real del servidor local (ej. `"1.8.5"`) si el primer intento al arrancar
  /// había sufrido un `HTTP 500` transitorio.
  Future<String?> probeLocalBackendVersion({SharedPreferences? prefsOverride}) async {
    final prefs = prefsOverride ?? await SharedPreferences.getInstance();
    final currentApiUrl = prefs.getString('pos_api') ?? AppConfig.kApiBaseUrl;
    final pause = _testHttpClient != null
        ? const Duration(milliseconds: 5)
        : const Duration(milliseconds: 400);

    for (int attempt = 1; attempt <= 3; attempt++) {
      try {
        final uri = Uri.parse(
          '$currentApiUrl/version-check?t=${DateTime.now().millisecondsSinceEpoch}_probe_$attempt',
        );
        final res = await _httpGet(uri, timeout: const Duration(seconds: 4));
        if (res.statusCode == 200) {
          final data = json.decode(res.body);
          final ver = data['version']?.toString().trim() ?? '';
          if (isNumericVersion(ver)) {
            lastVerifiedBackendVersion = ver;
            return ver;
          }
        }
      } catch (_) {}
      if (attempt < 3) {
        await Future<void>.delayed(pause);
      }
    }
    return isNumericVersion(lastVerifiedBackendVersion)
        ? lastVerifiedBackendVersion
        : null;
  }

  /// Compara dos cadenas SemVer (`MAJOR.MINOR.PATCH`, ignorando prefijo `v` y sufijos `+build`/`-pre`).
  /// Retorna `< 0` si `a < b`, `0` si son equivalentes o alguna no es SemVer válida, y `> 0` si `a > b`.
  static int compareSemver(String a, String b) {
    List<int>? parseCore(String raw) {
      var clean = raw.trim();
      if (clean.startsWith('v') || clean.startsWith('V')) {
        clean = clean.substring(1).trim();
      }
      final plusIdx = clean.indexOf('+');
      if (plusIdx >= 0) clean = clean.substring(0, plusIdx);
      final dashIdx = clean.indexOf('-');
      if (dashIdx >= 0) clean = clean.substring(0, dashIdx);
      if (clean.isEmpty) return null;
      final parts = clean.split('.');
      if (parts.length < 2) return null;
      final nums = <int>[];
      for (var i = 0; i < 3; i++) {
        if (i < parts.length) {
          final n = int.tryParse(parts[i].trim());
          if (n == null || n < 0) return null;
          nums.add(n);
        } else {
          nums.add(0);
        }
      }
      return nums;
    }

    final va = parseCore(a);
    final vb = parseCore(b);
    if (va == null || vb == null) return 0;
    for (var i = 0; i < 3; i++) {
      if (va[i] != vb[i]) return va[i].compareTo(vb[i]);
    }
    return 0;
  }

  Future<http.Response> _httpGet(
    Uri uri, {
    Map<String, String>? headers,
    required Duration timeout,
  }) {
    final client = _testHttpClient;
    if (client != null) {
      return client.get(uri, headers: headers).timeout(timeout);
    }
    return http.get(uri, headers: headers).timeout(timeout);
  }

  Future<String> _resolveFrontendVersion() async {
    if (_testFrontendVersionProvider != null) {
      return await _testFrontendVersionProvider!();
    }
    final packageInfo = await PackageInfo.fromPlatform();
    return packageInfo.version;
  }

  /// Cambia el canal de actualizaciones (`stable` <-> `beta`), invalida en 0ms
  /// el badge del canal anterior y dispara una verificación inmediata protegida
  /// contra condiciones de carrera mediante [_checkGeneration].
  Future<UpdateCheckResult> setChannel(
    String newChannel, {
    bool allowInDebug = true,
  }) async {
    final normalized = _normalizeChannel(newChannel);
    final int switchGen = ++_checkGeneration;
    channelNotifier.value = normalized;
    updateNotifier.value = null;
    isSwitchingChannelNotifier.value = true;
    isCheckingNotifier.value = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('update_channel', normalized);
    } catch (_) {}

    if (switchGen != _checkGeneration) {
      return UpdateCheckResult(channel: normalized, serverChecked: false);
    }

    return checkUpdate(
      throwErrors: false,
      allowInDebug: allowInDebug,
      isChannelSwitch: true,
      channelOverride: normalized,
    );
  }

  /// Inicia el polling silencioso en segundo plano (singleton, idempotente).
  /// Si la terminal está offline, falla en silencio sin mostrar errores ni limpiar
  /// el estado actual.
  void startPeriodicCheck({
    Duration interval = const Duration(minutes: 45),
    bool allowInDebug = false,
  }) {
    if (!kIsWeb && Platform.isAndroid && _testHttpClient == null) return;
    if (_pollingTimer?.isActive == true) return;
    _pollingTimer = Timer.periodic(interval, (_) {
      if (kDebugMode && !allowInDebug && !_forceAllowInDebugForTest) return;
      if (isCheckingNotifier.value) return;
      unawaited(checkUpdate(throwErrors: false, allowInDebug: allowInDebug));
    });
  }

  void stopPeriodicCheck() {
    _pollingTimer?.cancel();
    _pollingTimer = null;
  }

  /// Consulta al servidor si hay versiones nuevas disponibles.
  /// Chequea backend y frontend de forma separada y descarta respuestas viejas
  /// si el usuario cambia rápido de canal (`_checkGeneration`), permitiendo que
  /// llamadas concurrentes sobre el MISMO canal (ej. Fase 2 Auto-Resume en
  /// `main.dart` + `LoginScreen`) completen ambas sin cancelarse mutuamente.
  Future<UpdateCheckResult> checkUpdate({
    bool throwErrors = false,
    bool allowInDebug = false,
    bool isChannelSwitch = false,
    String? channelOverride,
  }) async {
    final int myGen = _checkGeneration;
    final prefs = await SharedPreferences.getInstance();
    if (myGen != _checkGeneration) {
      return updateNotifier.value ??
          UpdateCheckResult(
            channel: channelNotifier.value,
            serverChecked: false,
          );
    }
    final updateChannel = _normalizeChannel(
      channelOverride ?? prefs.getString('update_channel') ?? 'stable',
    );
    if (myGen == _checkGeneration) {
      channelNotifier.value = updateChannel;
      dismissedUpgradeVersionNotifier.value =
          prefs.getString('dismissed_upgrade_version');
    }

    if (!kIsWeb && Platform.isAndroid && _testHttpClient == null) {
      final result = UpdateCheckResult(
        channel: updateChannel,
        serverChecked: false,
      );
      if (myGen == _checkGeneration) {
        updateNotifier.value = result;
        if (_activeChecksCount == 0) {
          isCheckingNotifier.value = false;
        }
        if (isChannelSwitch) {
          isSwitchingChannelNotifier.value = false;
        }
      }
      return result;
    }

    if (kDebugMode && !allowInDebug && !_forceAllowInDebugForTest) {
      final result = UpdateCheckResult(channel: updateChannel);
      if (myGen == _checkGeneration) {
        updateNotifier.value = result;
        if (_activeChecksCount == 0) {
          isCheckingNotifier.value = false;
        }
        if (isChannelSwitch) {
          isSwitchingChannelNotifier.value = false;
        }
      }
      return result;
    }

    _activeChecksCount++;
    if (myGen == _checkGeneration) {
      isCheckingNotifier.value = true;
      if (isChannelSwitch) {
        isSwitchingChannelNotifier.value = true;
      }
    }

    UpdateInfo? frontendUpdate;
    UpdateInfo? backendUpdate;
    UpdateInfo? remoteBackendPendingInfo;
    String? remoteServerHost;
    String? heldFrontendVersion;
    String currentBackendVersion = '0.0.0';
    bool localVersionCheckSucceeded = false;
    bool isSecondaryLanTerminal = false;
    bool anyServerCheckSucceeded = false;
    String resolvedFrontendVersion = '';
    String? localBackendVendorHash;
    String? pendingBackendOtaTarget;
    String effectiveChannel = updateChannel;
    final serverTimeout =
        throwErrors ? const Duration(minutes: 4) : const Duration(seconds: 45);

    try {
      final currentFrontendVersion = await _resolveFrontendVersion();
      resolvedFrontendVersion = currentFrontendVersion;
      if (myGen != _checkGeneration) {
        return updateNotifier.value ??
            UpdateCheckResult(channel: effectiveChannel, serverChecked: false);
      }

      final currentApiUrl = prefs.getString('pos_api') ?? AppConfig.kApiBaseUrl;
      final isLocalServerMachine =
          await _resolveIsLocalMachine(currentApiUrl, prefs);
      isSecondaryLanTerminal = !isLocalServerMachine;
      if (isSecondaryLanTerminal) {
        remoteServerHost = Uri.tryParse(currentApiUrl.trim())?.host;
      }

      final Duration retryPause = _testHttpClient != null
          ? const Duration(milliseconds: 5)
          : const Duration(milliseconds: 500);

      // Resolver o derivar localmente `license_ota_token` ANTES de consultar check-update:
      // En un cliente v1.8.5 virgen, `/api/settings` NO devuelve `license_ota_token`, sino
      // `license_key` cruda en texto plano (`pos_...`). Si aún no está en SharedPreferences,
      // consultamos `/api/settings` (con tolerancia a HTTP 500 transitorios) y derivamos el
      // hash SHA-256 (`caja4u-ota-v2:<license_key>`) localmente para evitar `missing_license`.
      String otaToken = (prefs.getString('license_ota_token') ?? '').trim();
      if (otaToken.isEmpty) {
        otaToken = await _resolveOrDeriveOtaTokenFromBackend(
          currentApiUrl: currentApiUrl,
          prefs: prefs,
          retryPause: retryPause,
        );
      }

      final otaHeaders = <String, String>{
        'Accept': 'application/json',
        'X-Ota-Protocol': '2',
        if (otaToken.isNotEmpty) 'X-Ota-Token': otaToken,
      };

      // 0. Obtener versión REAL del backend local (Single Source of Truth).
      // IMPORTANTE: si /version-check devuelve un HTTP 500 aislado de ~100ms (ej. race condition
      // de SistemaPOS_Schedule sobre bootstrap/cache/services.php en v1.8.5), reintentamos hasta
      // 3 veces con pausa de 500ms para no abortar jamás el auto-disparo del OTA Bridge.
      pendingBackendOtaTarget =
          prefs.getString(kPendingBackendOtaTargetPrefKey)?.trim();

      Object? lastVersionCheckError;
      bool lastErrorWasTimeout = false;
      for (int attempt = 1; attempt <= 3; attempt++) {
        try {
          final localBackendUri = Uri.parse(
            '$currentApiUrl/version-check?t=${DateTime.now().millisecondsSinceEpoch}_$attempt',
          );
          final localResponse = await _httpGet(
            localBackendUri,
            timeout: const Duration(seconds: 5),
          );
          if (localResponse.statusCode == 200) {
            final localData = json.decode(localResponse.body);
            currentBackendVersion = localData['version']?.toString() ?? '0.0.0';
            localBackendVendorHash = localData['vendor_hash']?.toString();
            localVersionCheckSucceeded = true;
            lastVerifiedBackendVersion = currentBackendVersion;
            lastVersionCheckError = null;
            break;
          } else if (localResponse.statusCode >= 500 && attempt < 3) {
            await Future<void>.delayed(retryPause);
            continue;
          } else {
            // Si tras los reintentos sigue devolviendo 500 o 404, usamos 0.0.0 para que el OTA lo repare.
            currentBackendVersion = '0.0.0';
            lastVersionCheckError = null;
            break;
          }
        } on TimeoutException catch (te) {
          lastVersionCheckError = te;
          lastErrorWasTimeout = true;
          if (attempt < 3) {
            await Future<void>.delayed(retryPause);
            continue;
          }
        } catch (e) {
          lastVersionCheckError = e;
          lastErrorWasTimeout = false;
          if (attempt < 3) {
            await Future<void>.delayed(retryPause);
            continue;
          }
        }
      }

      if (lastVersionCheckError != null && throwErrors) {
        final hostSuffix =
            (remoteServerHost != null && remoteServerHost.trim().isNotEmpty)
                ? ' (${remoteServerHost.trim()})'
                : '';
        if (lastErrorWasTimeout) {
          throw Exception(
            isSecondaryLanTerminal
                ? 'El servidor principal$hostSuffix está apagado o iniciando (Timeout).'
                : 'El servidor local está apagado o iniciando (Timeout).',
          );
        }
        throw Exception(
          isSecondaryLanTerminal
              ? 'El servidor principal$hostSuffix está apagado o inaccesible.'
              : 'El servidor local está apagado o inaccesible.',
        );
      }

      // Si el servidor local ya confirmó estar en >= appVersion, limpiar marca pendiente de Fase 2
      if (!isSecondaryLanTerminal &&
          localVersionCheckSucceeded &&
          currentBackendVersion.isNotEmpty &&
          currentBackendVersion != '0.0.0' &&
          compareSemver(currentBackendVersion, currentFrontendVersion) >= 0) {
        if ((pendingBackendOtaTarget != null &&
                pendingBackendOtaTarget.isNotEmpty) ||
            prefs.containsKey(kPendingBackendOtaChannelHintPrefKey)) {
          try {
            await prefs.remove(kPendingBackendOtaTargetPrefKey);
            await prefs.remove(kPendingBackendOtaChannelHintPrefKey);
            pendingBackendOtaTarget = null;
          } catch (_) {}
        }
      }

      if (myGen != _checkGeneration) {
        return updateNotifier.value ??
            UpdateCheckResult(channel: effectiveChannel, serverChecked: false);
      }

      // 1. Chequeo de Backend (incluye current_frontend_version para rescate anti-split-brain OTA-01)
      final backendUri =
          Uri.parse('${AppConfig.kLicenseServerUrl}/api/check-update').replace(
        queryParameters: {
          'component': 'backend',
          'current_version': currentBackendVersion,
          'current_frontend_version': currentFrontendVersion,
          'channel': effectiveChannel,
        },
      );

      final backendResponse = await _httpGet(
        backendUri,
        headers: otaHeaders,
        timeout: serverTimeout,
      );

      if (myGen != _checkGeneration) {
        return updateNotifier.value ??
            UpdateCheckResult(channel: effectiveChannel, serverChecked: false);
      }

      if (backendResponse.statusCode == 200) {
        anyServerCheckSucceeded = true;
        final data = json.decode(backendResponse.body);
        if (data['success'] == true &&
            data['update_available'] == true &&
            data['data'] != null) {
          final parsedBackend = UpdateInfo.fromJson(
            Map<String, dynamic>.from(data['data'] as Map),
            component: 'backend',
            localVendorHash: localBackendVendorHash,
          );
          if (isSecondaryLanTerminal) {
            // OTA-02: En Caja Secundaria LAN jamás exponer backendUpdate instalable
            // ni habilitar descarga local de servidor; conservar solo dato informativo.
            remoteBackendPendingInfo = UpdateInfo(
              version: parsedBackend.version,
              downloadUrl: '',
              changelog: parsedBackend.changelog,
              isCritical: false,
              component: 'backend',
              canAutoUpdate: false,
              otaBlockReason: 'secondary_lan_terminal',
              isFreeForLifetime: parsedBackend.isFreeForLifetime,
            );
          } else {
            backendUpdate = parsedBackend;
          }
        }
      }

      // Fallback defensivo para Fase 2 del OTA Bridge (Causa Raíz A):
      // Si estamos en la PC Servidor Local con el Backend desfasado respecto al Frontend recién
      // instalado (ej. Backend 1.8.5 < Frontend 2.2.4, o `pending_backend_ota_target == 2.2.4`)
      // y la consulta en `channel=stable` devolvió `update_available: false` (o una versión menor
      // al target porque `2.2.4` fue descargada desde `beta` pero `Dev4U\Caja4U` tenía `stable`),
      // realizamos 1 consulta de respaldo con `channel=beta`. Si coincide exactamente con el target
      // instalado en el Frontend, adoptamos el paquete y persistimos `update_channel = beta`.
      final String expectedBridgeTarget = (pendingBackendOtaTarget != null &&
              pendingBackendOtaTarget.isNotEmpty)
          ? pendingBackendOtaTarget
          : currentFrontendVersion;
      final String? manifestChannelHint =
          prefs.getString(kPendingBackendOtaChannelHintPrefKey)?.trim() ??
              OtaStartupChecker.readInstalledManifestChannel(
                expectedVersion: expectedBridgeTarget,
              );
      final bool isLocalServerBehindFrontend = !isSecondaryLanTerminal &&
          expectedBridgeTarget.isNotEmpty &&
          ((pendingBackendOtaTarget != null &&
                  pendingBackendOtaTarget.isNotEmpty) ||
              (localVersionCheckSucceeded &&
                  currentBackendVersion.isNotEmpty &&
                  currentBackendVersion != '0.0.0' &&
                  compareSemver(currentBackendVersion, currentFrontendVersion) <
                      0));

      if (isLocalServerBehindFrontend &&
          effectiveChannel == 'stable' &&
          channelOverride == null &&
          (backendUpdate == null ||
              compareSemver(backendUpdate.version, expectedBridgeTarget) < 0)) {
        final betaFallbackUri =
            Uri.parse('${AppConfig.kLicenseServerUrl}/api/check-update')
                .replace(
          queryParameters: {
            'component': 'backend',
            'current_version': currentBackendVersion,
            'current_frontend_version': currentFrontendVersion,
            'channel': 'beta',
          },
        );
        try {
          final betaResponse = await _httpGet(
            betaFallbackUri,
            headers: otaHeaders,
            timeout: serverTimeout,
          );
          if (myGen != _checkGeneration) {
            return updateNotifier.value ??
                UpdateCheckResult(
                    channel: effectiveChannel, serverChecked: false);
          }
          if (betaResponse.statusCode == 200) {
            anyServerCheckSucceeded = true;
            final betaData = json.decode(betaResponse.body);
            if (betaData['success'] == true &&
                betaData['update_available'] == true &&
                betaData['data'] != null) {
              final parsedBetaBackend = UpdateInfo.fromJson(
                Map<String, dynamic>.from(betaData['data'] as Map),
                component: 'backend',
                localVendorHash: localBackendVendorHash,
              );
              final bool matchesInstalledTarget = compareSemver(
                        parsedBetaBackend.version,
                        expectedBridgeTarget,
                      ) ==
                      0 ||
                  (manifestChannelHint == 'beta' &&
                      compareSemver(
                            parsedBetaBackend.version,
                            expectedBridgeTarget,
                          ) >=
                          0);
              if (matchesInstalledTarget) {
                backendUpdate = parsedBetaBackend;
                effectiveChannel = 'beta';
                if (myGen == _checkGeneration) {
                  channelNotifier.value = 'beta';
                }
                try {
                  await prefs.setString('update_channel', 'beta');
                } catch (_) {}
              }
            }
          }
        } catch (_) {
          // Si falla la consulta de respaldo, conservamos el resultado original de stable
        }
      }

      // 2. Chequeo de Frontend
      final frontendUri =
          Uri.parse('${AppConfig.kLicenseServerUrl}/api/check-update').replace(
        queryParameters: {
          'component': 'frontend',
          'current_version': currentFrontendVersion,
          'channel': effectiveChannel,
        },
      );

      final frontendResponse = await _httpGet(
        frontendUri,
        headers: otaHeaders,
        timeout: serverTimeout,
      );

      if (myGen != _checkGeneration) {
        return updateNotifier.value ??
            UpdateCheckResult(channel: updateChannel, serverChecked: false);
      }

      if (frontendResponse.statusCode == 200) {
        anyServerCheckSucceeded = true;
        final data = json.decode(frontendResponse.body);
        if (data['success'] == true &&
            data['update_available'] == true &&
            data['data'] != null) {
          final parsedFrontend = UpdateInfo.fromJson(
            Map<String, dynamic>.from(data['data'] as Map),
            component: 'frontend',
          );
          if (isSecondaryLanTerminal && remoteBackendPendingInfo != null) {
            // OTA-02 (Server-First): Mientras la PC Principal tenga un backendUpdate
            // pendiente, tampoco habilitamos frontendUpdate en la Caja Secundaria para
            // que ningún cajero pueda adelantar la terminal secundaria antes que el servidor.
            heldFrontendVersion = parsedFrontend.version;
            frontendUpdate = null;
          } else {
            frontendUpdate = parsedFrontend;
          }
        }
      }
    } on TimeoutException {
      if (throwErrors) {
        throw Exception(
            'Timeout esperando al servidor (posible arranque en Render).');
      }
    } catch (e) {
      if (throwErrors) rethrow;
    } finally {
      if (_activeChecksCount > 0) {
        _activeChecksCount--;
      }
      if (myGen == _checkGeneration) {
        if (_activeChecksCount == 0) {
          isCheckingNotifier.value = false;
        }
        if (isChannelSwitch) {
          isSwitchingChannelNotifier.value = false;
        }
      }
    }

    if (myGen != _checkGeneration) {
      return updateNotifier.value ??
          UpdateCheckResult(channel: updateChannel, serverChecked: false);
    }

    final bool waitingForMainServerUpdate =
        isSecondaryLanTerminal && remoteBackendPendingInfo != null;

    final result = UpdateCheckResult(
      frontendUpdate: frontendUpdate,
      backendUpdate: backendUpdate,
      remoteBackendPendingInfo: remoteBackendPendingInfo,
      remoteServerHost: remoteServerHost,
      currentRemoteBackendVersion: currentBackendVersion,
      remoteServerVersionVerified: localVersionCheckSucceeded,
      isSecondaryLanTerminal: isSecondaryLanTerminal,
      waitingForMainServerUpdate: waitingForMainServerUpdate,
      heldFrontendVersion: heldFrontendVersion,
      channel: effectiveChannel,
      serverChecked: anyServerCheckSucceeded,
      currentFrontendVersion: resolvedFrontendVersion,
      localBackendVendorHash: localBackendVendorHash,
      pendingBackendOtaTarget: pendingBackendOtaTarget,
    );

    if (anyServerCheckSucceeded) {
      updateNotifier.value = result;
    } else if (isChannelSwitch) {
      updateNotifier.value = null;
    }
    return result;
  }

  /// Obtiene `license_ota_token` desde `/api/settings` o lo deriva localmente con
  /// `SHA256("caja4u-ota-v2:" + trim(license_key))` cuando el backend aún es legado (`<= v1.8.5`
  /// y devuelve `license_key` cruda sin `****`), tolerando hasta 3 intentos ante `HTTP 500`.
  Future<String> _resolveOrDeriveOtaTokenFromBackend({
    required String currentApiUrl,
    required SharedPreferences prefs,
    required Duration retryPause,
  }) async {
    for (int attempt = 1; attempt <= 3; attempt++) {
      try {
        final settingsUri = Uri.parse(
          '$currentApiUrl/settings?t=${DateTime.now().millisecondsSinceEpoch}_ota_$attempt',
        );
        final res = await _httpGet(
          settingsUri,
          headers: const {'Accept': 'application/json'},
          timeout: const Duration(seconds: 5),
        );
        if (res.statusCode == 200) {
          final decoded = json.decode(res.body);
          if (decoded is Map<String, dynamic>) {
            final explicit =
                decoded['license_ota_token']?.toString().trim() ?? '';
            final derived = explicit.isNotEmpty
                ? explicit
                : (BusinessSettingsModel.computeFallbackOtaToken(
                      decoded['license_key'] ?? decoded['license_api_key'],
                    ) ??
                    '');
            if (derived.isNotEmpty) {
              try {
                await prefs.setString('license_ota_token', derived);
              } catch (_) {}
              return derived;
            }
          }
          return '';
        }
        if (res.statusCode >= 500 && attempt < 3) {
          await Future<void>.delayed(retryPause);
          continue;
        }
        return '';
      } catch (_) {
        if (attempt < 3) {
          await Future<void>.delayed(retryPause);
          continue;
        }
        return '';
      }
    }
    return '';
  }
}

