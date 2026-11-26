import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

/// Excepción para errores de red genéricos (servidor caído, sin conexión).
class NetworkException implements Exception {
  final String message;
  NetworkException(this.message);
  @override
  String toString() => message;
}

/// Excepción tipada para Sesión Única Activa.
/// Se lanza cuando el servidor responde 401 con error_code SESSION_EXPIRED,
/// lo que significa que otro dispositivo hizo login con el mismo usuario.
/// Los providers y screens capturan esta excepción para mostrar el dialog
/// de seguridad y forzar la navegación a /login.
class SessionExpiredException implements Exception {
  final String message;
  const SessionExpiredException(
      [this.message =
          'Tu sesión fue cerrada porque otro dispositivo inició sesión con tu usuario.']);
  @override
  String toString() => message;
}

/// Cliente HTTP centralizado que:
///   1. Inyecta el header X-Session-Token en TODOS los requests (Single Active Session).
///   2. Intercepta 401 SESSION_EXPIRED → lanza SessionExpiredException tipada.
///   3. Intercepta 5xx y errores de red → lanza NetworkException amigable.
///
/// Al ser un http.BaseClient, cubre automáticamente todos los datasources
/// sin necesidad de modificar cada uno individualmente.
class ApiClient extends http.BaseClient {
  final http.Client _inner;

  /// Token de sesión activo. Se setea desde AuthProvider al hacer login
  /// y se limpia al hacer logout. El setter es thread-safe para Dart.
  String? sessionToken;

  /// PIN de administrador temporal para autorizaciones a nivel global de pantalla (PermissionGuard).
  /// Solo se inyecta automáticamente en peticiones de lectura (GET).
  String? _temporaryAdminPin;

  /// PIN de administrador explícito para bloques con alcance específico (withAdminPin).
  /// Se inyecta en CUALQUIER método HTTP durante la ejecución del closure.
  String? _scopedAdminPin;

  /// Callback global para manejar el error 401 de forma centralizada.
  void Function()? onSessionExpired;

  /// Callback global para refrescar el estado de licencia al recibir 403 LICENSE_BLOCKED / LICENSE_CLOCK_TAMPERED.
  void Function(String? errorCode)? onLicenseBlocked;

  /// Callback global para solicitar PIN de administrador cuando el backend responde 403 (permiso denegado / descuento no autorizado).
  /// Retorna el PIN validado o null si el usuario canceló la operación.
  Future<String?> Function(String? reason)? onPermissionDenied;

  /// Control de concurrencia para evitar múltiples modales simultáneos si varias peticiones reciben 403 a la vez.
  Future<String?>? _pendingPinPrompt;

  static const String _friendlyErrorMessage =
      'No se pudo conectar con el servidor principal. Verifique su conexión a red o si el servidor está encendido.';

  /// Configuración de Failover Dinámico en caliente (F3-RESIL-02).
  /// Permite conmutar automáticamente entre la URL Local (LAN) y Remota (WAN/Túnel)
  /// cuando la red cambia sin reiniciar la aplicación.
  String? _primaryBaseUrl;
  String? _fallbackBaseUrl;
  bool _useFallbackEndpoint = false;
  DateTime? _fallbackActivatedAt;
  Duration fallbackStickyDuration = const Duration(seconds: 60);

  /// Override dinámico de Base URL cuando el sistema realiza auto-fallback
  /// (por ejemplo, de una IP LAN antigua 192.168.1.X a 127.0.0.1 local en la PC Servidor)
  /// o cuando el usuario cambia la IP en el diálogo de configuración sin reiniciar.
  String? _initialConfiguredBaseUrl;
  String? _overrideBaseUrl;

  void setBaseUrlOverride({required String fromBaseUrl, required String toBaseUrl}) {
    final cleanFrom = fromBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanTo = toBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (cleanFrom.isNotEmpty && cleanTo.isNotEmpty) {
      _initialConfiguredBaseUrl ??= cleanFrom;
      _overrideBaseUrl = cleanTo;
    }
  }

  String? get overrideBaseUrl => _overrideBaseUrl;

  /// FINDING-RESIL-03: Timeout de 20s para operaciones estándar de red local,
  /// 90s para servicios externos sincrónicos (AFIP WSAA/WSFE, Licencias Render cold-start, Ecommerce)
  /// y 300s para tareas pesadas de base de datos o archivos (backups, restore, imports/exports).
  static const Duration defaultTimeout = Duration(seconds: 20);
  static const Duration externalServiceTimeout = Duration(seconds: 90);
  static const Duration heavyOperationTimeout = Duration(seconds: 300);

  bool _isHeavyOrExternalPath(String lowerPath) {
    return lowerPath.contains('/backup') ||
        lowerPath.contains('/restore') ||
        lowerPath.contains('/export') ||
        lowerPath.contains('/import') ||
        lowerPath.contains('/license') ||
        lowerPath.contains('/invoice') ||
        lowerPath.contains('/void') ||
        lowerPath.contains('/afip') ||
        lowerPath.contains('/ecommerce') ||
        lowerPath.contains('/pos/mp') ||
        lowerPath.contains('mercadopago');
  }

  Duration _resolveTimeout(Uri uri, Map<String, String> headers) {
    if (headers.containsKey('X-Request-Timeout')) {
      final customSeconds = int.tryParse(headers['X-Request-Timeout']!);
      if (customSeconds != null && customSeconds > 0) {
        return Duration(seconds: customSeconds);
      }
    }
    final path = uri.path.toLowerCase();
    if (path.contains('/backup') ||
        path.contains('/restore') ||
        path.contains('/export') ||
        path.contains('/import')) {
      return heavyOperationTimeout;
    }
    if (path.contains('/license') ||
        path.contains('/invoice') ||
        path.contains('/void') ||
        path.contains('/afip') ||
        path.contains('/ecommerce') ||
        path.contains('/pos/mp') ||
        path.contains('mercadopago')) {
      return externalServiceTimeout;
    }
    return defaultTimeout;
  }

  bool get isUsingFallbackEndpoint => _useFallbackEndpoint;

  void configureFailover({String? primaryUrl, String? fallbackUrl}) {
    final cleanPrimary = primaryUrl?.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanFallback = fallbackUrl?.trim().replaceAll(RegExp(r'/+$'), '');
    if (cleanPrimary != null &&
        cleanPrimary.startsWith('http') &&
        cleanFallback != null &&
        cleanFallback.startsWith('http') &&
        cleanPrimary != cleanFallback) {
      _primaryBaseUrl = cleanPrimary;
      _fallbackBaseUrl = cleanFallback;
    } else {
      _primaryBaseUrl = null;
      _fallbackBaseUrl = null;
    }
    _useFallbackEndpoint = false;
    _fallbackActivatedAt = null;
  }

  Uri? _tryRewriteUri(Uri original, String fromBase, String toBase) {
    final full = original.toString();
    if (full.startsWith(fromBase)) {
      final suffix = full.substring(fromBase.length);
      return Uri.parse('$toBase$suffix');
    }
    return null;
  }

  http.Request _buildClonedRequest(
    String method,
    Uri targetUri,
    Map<String, String> headers,
    List<int>? bodyBytes,
    Encoding encoding,
  ) {
    final copyHeaders = Map<String, String>.from(headers)
      ..removeWhere((k, _) => k.toLowerCase() == 'content-length');
    final cloned = http.Request(method, targetUri)
      ..headers.addAll(copyHeaders)
      ..encoding = encoding;
    if (bodyBytes != null && method != 'GET' && method != 'HEAD') {
      cloned.bodyBytes = bodyBytes;
    }
    return cloned;
  }

  /// COL-04: Determina si una petición en vuelo puede reintentarse automáticamente en otro
  /// servidor sin riesgo de duplicar transacciones financieras no idempotentes.
  bool _isSafeToRetryOnFailover(String method, Map<String, String> headers) {
    final upper = method.toUpperCase();
    if (upper == 'GET' || upper == 'HEAD' || upper == 'OPTIONS') {
      return true;
    }
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'x-idempotency-key' && entry.value.trim().isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  ApiClient(this._inner);

  /// Stack de PINs efímeros asociados a las pantallas activas (PermissionGuard).
  final List<MapEntry<Object, String>> _ephemeralPinStack = [];

  /// Setea o limpia el PIN efímero global (gestionado por PermissionGuard para la pantalla activa).
  /// Si se provee un [owner], gestiona el ciclo de vida por pantalla mediante una pila LIFO,
  /// evitando que el dispose de rutas reemplazadas (pushReplacement) anule el PIN de la pantalla activa.
  void setGlobalEphemeralPin(String? pin, [Object? owner]) {
    final cleanPin = (pin != null && pin.trim().isNotEmpty) ? pin.trim() : null;
    if (owner != null) {
      if (cleanPin != null) {
        final existingIndex = _ephemeralPinStack.indexWhere((e) => e.key == owner);
        if (existingIndex != -1) {
          _ephemeralPinStack[existingIndex] = MapEntry(owner, cleanPin);
        } else {
          _ephemeralPinStack.add(MapEntry(owner, cleanPin));
        }
        _temporaryAdminPin = _ephemeralPinStack.last.value;
      } else {
        _ephemeralPinStack.removeWhere((entry) => entry.key == owner);
        if (_ephemeralPinStack.isNotEmpty) {
          _temporaryAdminPin = _ephemeralPinStack.last.value;
        } else {
          _temporaryAdminPin = null;
        }
      }
    } else {
      _temporaryAdminPin = cleanPin;
      if (cleanPin == null) {
        _ephemeralPinStack.clear();
        _lastVerifiedPin = null;
        _lastVerifiedPinTime = null;
      }
    }
  }

  /// PIN efímero global actual (si está activo).
  String? get globalEphemeralPin => _temporaryAdminPin;

  /// Ejecuta un bloque asíncrono garantizando que todas las llamadas HTTP
  /// efectuadas dentro del closure incluyan la cabecera 'X-Admin-Pin'.
  /// Inmediatamente al concluir (éxito o error), la cabecera es purgada de memoria.
  Future<T> withAdminPin<T>(String pin, Future<T> Function() action) async {
    final previousPin = _scopedAdminPin;
    _scopedAdminPin = pin.trim().isNotEmpty ? pin.trim() : null;
    try {
      return await action();
    } finally {
      _scopedAdminPin = previousPin;
    }
  }

  String? _lastVerifiedPin;
  DateTime? _lastVerifiedPinTime;

  void markPinAsVerified(String pin) {
    _lastVerifiedPin = pin;
    _lastVerifiedPinTime = DateTime.now();
  }

  Future<String?> _promptAdminPin(String? reason) async {
    if (_lastVerifiedPin != null && _lastVerifiedPinTime != null) {
      if (DateTime.now().difference(_lastVerifiedPinTime!).inSeconds < 2) {
        return _lastVerifiedPin;
      } else {
        _lastVerifiedPin = null;
        _lastVerifiedPinTime = null;
      }
    }

    if (_pendingPinPrompt != null) {
      return _pendingPinPrompt!;
    }
    final completer = Completer<String?>();
    _pendingPinPrompt = completer.future;

    () async {
      try {
        final pin = await onPermissionDenied!(reason);
        if (pin != null && pin.isNotEmpty) {
          markPinAsVerified(pin);
        }
        completer.complete(pin);
      } catch (e) {
        completer.complete(null);
      } finally {
        _pendingPinPrompt = null;
      }
    }();

    return completer.future;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    try {
      // ── Inyección del token de sesión ────────────────────────────────────
      // Se inyecta en CADA request que pase por este cliente.
      // null = usuario no logueado o logout limpio → no se envía el header.
      if (sessionToken != null) {
        request.headers['X-Session-Token'] = sessionToken!;
      }

      final String method = request.method.toUpperCase();

      // ── Inyección de PIN de Administrador / Supervisor ─────────────────
      // 1. Inyección explícita por bloque con alcance (withAdminPin) en CUALQUIER método HTTP.
      if (_scopedAdminPin != null && _scopedAdminPin!.isNotEmpty) {
        request.headers['X-Admin-Pin'] = _scopedAdminPin!;
      }
      // 2. Inyección automática de PIN efímero global (PermissionGuard) ÚNICAMENTE en peticiones seguras (GET).
      // Para POST, PUT, DELETE, PATCH, ApiClient NO inyecta automáticamente _temporaryAdminPin.
      // No sobreescribe si la petición ya incluye un X-Admin-Pin explícito en sus encabezados.
      else if (method == 'GET' &&
               _temporaryAdminPin != null &&
               _temporaryAdminPin!.isNotEmpty &&
               (request.headers['X-Admin-Pin'] == null || request.headers['X-Admin-Pin']!.isEmpty)) {
        request.headers['X-Admin-Pin'] = _temporaryAdminPin!;
      }

      // Prevenir el reúso de sockets muertos (SocketException/ClientException)
      // que ocurre cuando Apache/Nginx cierra la conexión por inactividad.
      request.headers['Connection'] = 'close';

      // Preservar metadatos de la petición para posible reintento ante 403 o Failover de Red (F3-RESIL-02)
      Uri url = request.url;
      final Map<String, String> headers = Map<String, String>.from(request.headers);
      final List<int>? bodyBytes = (request is http.Request) ? request.bodyBytes : null;
      final Encoding encoding = (request is http.Request) ? request.encoding : utf8;

      // Evaluar expiración de ventana sticky de Failover para volver a intentar red primaria
      if (_useFallbackEndpoint && _fallbackActivatedAt != null) {
        if (DateTime.now().difference(_fallbackActivatedAt!) >= fallbackStickyDuration) {
          _useFallbackEndpoint = false;
          _fallbackActivatedAt = null;
        }
      }

      http.BaseRequest activeRequest = request;
      if (_overrideBaseUrl != null &&
          _initialConfiguredBaseUrl != null &&
          _overrideBaseUrl != _initialConfiguredBaseUrl &&
          request is http.Request) {
        final overriddenUri = _tryRewriteUri(url, _initialConfiguredBaseUrl!, _overrideBaseUrl!);
        if (overriddenUri != null) {
          url = overriddenUri;
          activeRequest = _buildClonedRequest(method, url, headers, bodyBytes, encoding);
        }
      }
      if (_useFallbackEndpoint &&
          _primaryBaseUrl != null &&
          _fallbackBaseUrl != null &&
          request is http.Request) {
        final rewritten = _tryRewriteUri(url, _primaryBaseUrl!, _fallbackBaseUrl!);
        if (rewritten != null) {
          url = rewritten;
          activeRequest = _buildClonedRequest(method, url, headers, bodyBytes, encoding);
        }
      }

      final effectiveTimeout = _resolveTimeout(url, headers);
      http.StreamedResponse response;
      try {
        response = await _inner.send(activeRequest).timeout(effectiveTimeout);
      } catch (networkErr) {
        final isExternalTimeout = networkErr is TimeoutException &&
            _isHeavyOrExternalPath(url.path.toLowerCase());
        final isNetworkFailure = !isExternalTimeout &&
            (networkErr is SocketException ||
                networkErr is TimeoutException ||
                networkErr is http.ClientException);

        if (isNetworkFailure &&
            _primaryBaseUrl != null &&
            _fallbackBaseUrl != null &&
            request is http.Request) {
          Uri? alternateUri = _tryRewriteUri(url, _primaryBaseUrl!, _fallbackBaseUrl!);
          bool switchedToFallback = true;
          if (alternateUri == null) {
            alternateUri = _tryRewriteUri(url, _fallbackBaseUrl!, _primaryBaseUrl!);
            switchedToFallback = false;
          }

          if (alternateUri != null) {
            _useFallbackEndpoint = switchedToFallback;
            _fallbackActivatedAt = switchedToFallback ? DateTime.now() : null;
            // COL-04: Solo reintentar en caliente peticiones lectoras o que porten X-Idempotency-Key.
            // Para mutaciones sin llave de idempotencia, activamos la ventana sticky para el próximo intento
            // pero propagamos el fallo para evitar doble impacto financiero si el primario llegó a confirmar.
            if (_isSafeToRetryOnFailover(method, headers)) {
              url = alternateUri;
              final failoverReq = _buildClonedRequest(method, url, headers, bodyBytes, encoding);
              response = await _inner.send(failoverReq).timeout(effectiveTimeout);
            } else {
              rethrow;
            }
          } else {
            rethrow;
          }
        } else {
          rethrow;
        }
      }

      // ── Intercepción de 401: Sesión expirada ─────────────────────────────
      // El backend devuelve 401 en dos casos:
      //   a) PIN Incorrecto (o error de login normal)
      //   b) SESSION_EXPIRED: el token no existe en BD (fue sobrescrito por otro login)
      // Solo en el caso b) disparamos el SessionExpiredException.
      if (response.statusCode == 401) {
        final bodyBytes401 = await response.stream.toBytes();
        final bodyString = utf8.decode(bodyBytes401, allowMalformed: true);

        if (bodyString.contains('SESSION_EXPIRED')) {
          onSessionExpired?.call();
          throw const SessionExpiredException();
        }

        // Si es un 401 normal (ej: PIN incorrecto), devolvemos la respuesta original
        // recreando el stream para que el caller pueda parsearla sin problemas.
        return http.StreamedResponse(
          Stream.value(bodyBytes401),
          response.statusCode,
          contentLength: bodyBytes401.length,
          request: response.request,
          headers: response.headers,
          isRedirect: response.isRedirect,
          persistentConnection: response.persistentConnection,
          reasonPhrase: response.reasonPhrase,
        );
      }

      // ── Intercepción de 403: Licencia Bloqueada o Permiso Denegado ──────
      if (response.statusCode == 403) {
        final path = url.path;
        final isAuthEndpoint = path.contains('/auth/authorize-pin') ||
                               path.contains('/auth/verify-pin') ||
                               path.contains('/auth/login') ||
                               path.contains('/auth/me') ||
                               path.contains('/auth/logout');

        bool hasBodyPin = false;
        if (bodyBytes != null && bodyBytes.isNotEmpty) {
          try {
            final reqBodyStr = utf8.decode(bodyBytes, allowMalformed: true);
            if (reqBodyStr.contains('"admin_pin"') || reqBodyStr.contains('"pin"')) {
              final parsedReq = json.decode(reqBodyStr);
              if (parsedReq is Map) {
                final rawAdminPin = parsedReq['admin_pin']?.toString().trim() ?? '';
                final rawPin = parsedReq['pin']?.toString().trim() ?? '';
                hasBodyPin = rawAdminPin.isNotEmpty || rawPin.isNotEmpty;
              }
            }
          } catch (_) {}
        }

        final alreadyHasPin = (headers.containsKey('X-Admin-Pin') && headers['X-Admin-Pin']!.isNotEmpty) ||
            hasBodyPin;
        final shouldInspect403 = onLicenseBlocked != null ||
            (!isAuthEndpoint && !alreadyHasPin && onPermissionDenied != null && request is http.Request);

        if (shouldInspect403) {
          final resBytes = await response.stream.toBytes();
          final resString = utf8.decode(resBytes, allowMalformed: true);

          String? reason;
          String? detectedErrorCode;
          bool isPermissionError = false;
          bool isLicenseBlockError = false;

          try {
            final decoded = json.decode(resString);
            if (decoded is Map<String, dynamic>) {
              final errorCode = decoded['error_code'] as String?;
              detectedErrorCode = errorCode;
              reason = decoded['message'] as String?;

              isLicenseBlockError = errorCode == 'LICENSE_BLOCKED' ||
                  errorCode == 'LICENSE_CLOCK_TAMPERED' ||
                  errorCode == 'LICENSE_INTEGRITY_VIOLATION';

              final isLicenseOrFeatureBlock = isLicenseBlockError ||
                  errorCode == 'FEATURE_NOT_LICENSED' ||
                  errorCode == 'MODULE_DISABLED' ||
                  errorCode == 'DIFFERENCE_REQUIRES_ADMIN';

              if (!isLicenseOrFeatureBlock &&
                  !isAuthEndpoint &&
                  !alreadyHasPin &&
                  onPermissionDenied != null &&
                  request is http.Request) {
                if (errorCode == 'PIN_REQUIRED' ||
                    errorCode == 'UNAUTHORIZED_PRICE_DISCOUNT' ||
                    errorCode == 'INVALID_ADMIN_PIN' ||
                    errorCode == 'FORBIDDEN' ||
                    errorCode == 'UNAUTHORIZED' ||
                    (errorCode != null && (
                      errorCode.contains('PIN') ||
                      errorCode.contains('PERMISSION') ||
                      errorCode.contains('AUTH')
                    ))) {
                  isPermissionError = true;
                } else if (reason != null) {
                  final lower = reason.toLowerCase();
                  if (lower.contains('pin') ||
                      lower.contains('permiso') ||
                      lower.contains('autoriz') ||
                      lower.contains('unauthorized') ||
                      lower.contains('denegado')) {
                    isPermissionError = true;
                  }
                }
              }
            }
          } catch (_) {
            if (!isAuthEndpoint &&
                !alreadyHasPin &&
                onPermissionDenied != null &&
                request is http.Request) {
              final lower = resString.toLowerCase();
              if (lower.contains('permiso') ||
                  lower.contains('unauthorized') ||
                  lower.contains('forbidden') ||
                  lower.contains('denegado')) {
                isPermissionError = true;
              }
            }
          }

          if (isLicenseBlockError) {
            onLicenseBlocked?.call(detectedErrorCode);
          }

          if (isPermissionError && onPermissionDenied != null && request is http.Request) {
            final pin = await _promptAdminPin(reason);
            if (pin != null && pin.isNotEmpty) {
              final retryHeaders = Map<String, String>.from(headers)
                ..removeWhere((k, _) => k.toLowerCase() == 'content-length');
              final retryRequest = http.Request(method, url)
                ..headers.addAll(retryHeaders)
                ..encoding = encoding;
              if (bodyBytes != null && method != 'GET' && method != 'HEAD') {
                retryRequest.bodyBytes = bodyBytes;
              }
              retryRequest.headers['X-Admin-Pin'] = pin;
              if (sessionToken != null) {
                retryRequest.headers['X-Session-Token'] = sessionToken!;
              }
              retryRequest.headers['Connection'] = 'close';

              final retryResponse = await _inner.send(retryRequest).timeout(effectiveTimeout);

              // ── Intercepción de 401 en el reintento (Sesión expirada durante espera del PIN) ──
              if (retryResponse.statusCode == 401) {
                final bodyBytes401 = await retryResponse.stream.toBytes();
                final bodyString = utf8.decode(bodyBytes401, allowMalformed: true);

                if (bodyString.contains('SESSION_EXPIRED')) {
                  onSessionExpired?.call();
                  throw const SessionExpiredException();
                }

                return http.StreamedResponse(
                  Stream.value(bodyBytes401),
                  retryResponse.statusCode,
                  contentLength: bodyBytes401.length,
                  request: retryResponse.request,
                  headers: retryResponse.headers,
                  isRedirect: retryResponse.isRedirect,
                  persistentConnection: retryResponse.persistentConnection,
                  reasonPhrase: retryResponse.reasonPhrase,
                );
              }

              // ── Intercepción de 5xx en el reintento ────────────────────────
              if (retryResponse.statusCode >= 500) {
                String errorMsg = _friendlyErrorMessage;
                try {
                  final retryBytes = await retryResponse.stream.toBytes();
                  final retryString = utf8.decode(retryBytes, allowMalformed: true);
                  final decoded = json.decode(retryString);
                  if (decoded is Map<String, dynamic>) {
                    final msg = decoded['message'] ?? decoded['error'];
                    if (msg != null && msg.toString().trim().isNotEmpty) {
                      errorMsg = msg.toString().trim();
                    }
                  }
                } catch (_) {}
                throw NetworkException(errorMsg);
              }

              return retryResponse;
            }
          }

          // Si el usuario canceló o no es un error de permisos interceptable,
          // devolvemos la respuesta 403 original recreando el stream.
          return http.StreamedResponse(
            Stream.value(resBytes),
            response.statusCode,
            contentLength: resBytes.length,
            request: response.request,
            headers: response.headers,
            isRedirect: response.isRedirect,
            persistentConnection: response.persistentConnection,
            reasonPhrase: response.reasonPhrase,
          );
        }
      }

      // ── Intercepción de errores del servidor (5xx) ───────────────────────
      if ((response.statusCode == 502 || response.statusCode == 503 || response.statusCode == 504) &&
          !_isHeavyOrExternalPath(url.path.toLowerCase()) &&
          !_useFallbackEndpoint &&
          _primaryBaseUrl != null &&
          _fallbackBaseUrl != null &&
          request is http.Request) {
        final fallbackUri = _tryRewriteUri(url, _primaryBaseUrl!, _fallbackBaseUrl!);
        if (fallbackUri != null) {
          _useFallbackEndpoint = true;
          _fallbackActivatedAt = DateTime.now();
          if (_isSafeToRetryOnFailover(method, headers)) {
            url = fallbackUri;
            final failoverReq = _buildClonedRequest(method, url, headers, bodyBytes, encoding);
            try {
              response = await _inner.send(failoverReq).timeout(effectiveTimeout);
            } catch (_) {}
          }
        }
      }

      if (response.statusCode >= 500) {
        String errorMsg = _friendlyErrorMessage;
        try {
          final resBytes = await response.stream.toBytes();
          final resString = utf8.decode(resBytes, allowMalformed: true);
          final decoded = json.decode(resString);
          if (decoded is Map<String, dynamic>) {
            final msg = decoded['message'] ?? decoded['error'];
            if (msg != null && msg.toString().trim().isNotEmpty) {
              errorMsg = msg.toString().trim();
            }
          }
        } catch (_) {}
        throw NetworkException(errorMsg);
      }

      return response;
    } on TimeoutException {
      throw NetworkException('El servidor está tardando demasiado en responder. Intente de nuevo.');
    } on SocketException {
      throw NetworkException(_friendlyErrorMessage);
    } on http.ClientException {
      throw NetworkException(_friendlyErrorMessage);
    } catch (e) {
      rethrow;
    }
  }
}
