import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:frontend_desktop/core/utils/image_url_resolver.dart';
import '../models/business_settings_model.dart';
import '../models/ecommerce_integration_model.dart';

abstract class SettingsRemoteDataSource {
  Future<BusinessSettingsModel> fetchSettings();
  Future<BusinessSettingsModel> updateSettings(Map<String, dynamic> data);
  Future<String> uploadLogo(String filePath, {List<int>? bytes, String? filename});
  Future<Map<String, dynamic>> fetchIntegrations();
  Future<bool> updateIntegrations(Map<String, dynamic> data);
  Future<Map<String, dynamic>> testMercadoPagoConnection({String? mpAccessToken});
  Future<List<Map<String, dynamic>>> fetchMpPointDevices({String? mpAccessToken});
  Future<Map<String, dynamic>> updateMpPointDeviceOperatingMode({
    required String deviceId,
    required String operatingMode,
    String? mpAccessToken,
  });
  Future<Map<String, dynamic>> uploadAfipCertificates({
    required String cuit,
    required List<int> certBytes,
    required String certFilename,
    required List<int> keyBytes,
    required String keyFilename,
    String? keyPassphrase,
  });
  Future<Map<String, dynamic>> generateAfipCsr({
    required String cuit,
    String? companyName,
    bool forceNewKey = false,
  });
  Future<List<EcommerceIntegrationModel>> fetchEcommerceIntegrations();
  Future<EcommerceIntegrationModel> createEcommerceIntegration(Map<String, dynamic> data);
  Future<EcommerceIntegrationModel> updateEcommerceIntegration(int id, Map<String, dynamic> data);
  Future<bool> deleteEcommerceIntegration(int id);
  Future<Map<String, dynamic>> testEcommerceConnection(int id);
  Future<EcommerceIntegrationModel> toggleEcommerceActive(int id);
  Future<Map<String, dynamic>> importEcommerceCatalog(int id);
  Future<Map<String, dynamic>> exportEcommerceCatalog(int id);
  Future<Map<String, dynamic>> fetchDemoStatus();
  Future<Map<String, dynamic>> seedDemoEnvironment();
  Future<Map<String, dynamic>> dismissDemoOnboarding();
  Future<Map<String, dynamic>> resetDemoEnvironment({
    required String adminPin,
    required String confirmationText,
  });
  Future<Map<String, dynamic>> prepareCleanTrialEnvironment({
    required String adminPin,
    required String confirmationText,
  });
}

class SettingsRemoteDataSourceImpl implements SettingsRemoteDataSource {
  String baseUrl; // ej. http://localhost:8000/api
  final http.Client client;
        
  SettingsRemoteDataSourceImpl({required this.baseUrl, required this.client});

  void updateBaseUrl(String newUrl) {
    baseUrl = newUrl;
  }

  @override
  Future<BusinessSettingsModel> fetchSettings() async {
    try {
      final response = await client.get(
        Uri.parse('$baseUrl/settings'),
        headers: {'Accept': 'application/json'},
      );

      if (response.statusCode == 200) {
        try {
          final jsonMap = json.decode(response.body);
          return BusinessSettingsModel.fromJson(jsonMap);
        } catch (_) {
          throw const FormatException('La respuesta del servidor no es un JSON válido.');
        }
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception('Failed to load settings (Status: ${response.statusCode})');
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      debugPrint('=== API Error en fetchSettings: $e ===');
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<BusinessSettingsModel> updateSettings(Map<String, dynamic> data) async {
    try {
      final response = await client.put(
        Uri.parse('$baseUrl/settings'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: json.encode(data),
      );

      if (response.statusCode == 200) {
        try {
          final jsonMap = json.decode(response.body);
          return BusinessSettingsModel.fromJson(jsonMap['settings']);
        } catch (_) {
          throw const FormatException('La respuesta del servidor no es un JSON válido.');
        }
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception('Failed to update settings (Status: ${response.statusCode})');
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      debugPrint('=== API Error en updateSettings: $e ===');
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  MediaType _resolveMediaType(String filename) {
    final ext = filename.split('.').last.toLowerCase();
    switch (ext) {
      case 'png':
        return MediaType('image', 'png');
      case 'jpg':
      case 'jpeg':
        return MediaType('image', 'jpeg');
      case 'webp':
        return MediaType('image', 'webp');
      default:
        return MediaType('image', 'jpeg');
    }
  }

  String _parseApiError(String responseBody, String defaultMsg) {
    try {
      final decoded = json.decode(responseBody);
      if (decoded is Map<String, dynamic>) {
        if (decoded.containsKey('errors')) {
          final errors = decoded['errors'] as Map<String, dynamic>;
          if (errors.isNotEmpty) {
            final firstError = errors.values.first;
            if (firstError is List && firstError.isNotEmpty) {
              return firstError.first.toString();
            }
          }
        }
        if (decoded.containsKey('message')) {
          return decoded['message'].toString();
        }
      }
    } catch (_) {}
    return defaultMsg;
  }

  @override
  Future<String> uploadLogo(String filePath, {List<int>? bytes, String? filename}) async {
    try {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('$baseUrl/settings/logo'),
      );
      request.headers['Accept'] = 'application/json';

      final name = filename ?? (filePath.isNotEmpty ? filePath.split(RegExp(r'[/\\]')).last : 'logo.png');
      final mediaType = _resolveMediaType(name);

      if (bytes != null) {
        request.files.add(http.MultipartFile.fromBytes('logo', bytes, filename: name, contentType: mediaType));
      } else {
        request.files.add(await http.MultipartFile.fromPath('logo', filePath, contentType: mediaType));
      }

      final streamedResponse = await client.send(request);
      final response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200) {
        final jsonMap = json.decode(response.body);
        final rawLogo = (jsonMap['logo_path'] ?? jsonMap['logo_url'])?.toString();
        return resolveImageUrl(rawLogo, baseUrl: baseUrl) ?? (rawLogo ?? '');
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al subir logotipo (Status: ${response.statusCode})'));
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      debugPrint('=== API Error en uploadLogo: $e ===');
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> fetchIntegrations() async {
    try {
      final response = await client.get(
        Uri.parse('$baseUrl/settings/integrations'),
        headers: {'Accept': 'application/json'},
      );

      if (response.statusCode == 200) {
        try {
          return json.decode(response.body) as Map<String, dynamic>;
        } catch (_) {
          throw const FormatException('La respuesta del servidor no es un JSON válido.');
        }
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al obtener integraciones (Status: ${response.statusCode})'));
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<bool> updateIntegrations(Map<String, dynamic> data) async {
    try {
      final response = await client.put(
        Uri.parse('$baseUrl/settings/integrations'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: json.encode(data),
      );

      if (response.statusCode == 200) {
        return true;
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al guardar integraciones (Status: ${response.statusCode})'));
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> testMercadoPagoConnection({String? mpAccessToken}) async {
    try {
      final Map<String, dynamic> payload = {};
      if (mpAccessToken != null) {
        payload['mp_access_token'] = mpAccessToken;
      }

      final response = await client.post(
        Uri.parse('$baseUrl/settings/integrations/mercadopago/test'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: json.encode(payload),
      );

      final Map<String, dynamic> decoded;
      try {
        decoded = json.decode(response.body) as Map<String, dynamic>;
      } catch (_) {
        throw const FormatException('La respuesta del servidor no es un JSON válido.');
      }

      if (response.statusCode == 200) {
        return {
          'success': decoded['success'] == true,
          'message': decoded['message']?.toString() ?? 'Conexión exitosa',
          'collector_id': decoded['collector_id'],
          'nickname': decoded['nickname'],
        };
      } else {
        return {
          'success': false,
          'message': decoded['message']?.toString() ?? 'Error al conectar con Mercado Pago',
        };
      }
    } on FormatException catch (e) {
      return {'success': false, 'message': e.message};
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        return {
          'success': false,
          'message': 'No se pudo conectar con el servidor principal.',
        };
      }
      return {
        'success': false,
        'message': 'Error inesperado al probar la conexión.',
      };
    }
  }

  @override
  Future<List<Map<String, dynamic>>> fetchMpPointDevices({String? mpAccessToken}) async {
    try {
      final uri = Uri.parse('$baseUrl/pos/mp/devices').replace(
        queryParameters: (mpAccessToken != null && mpAccessToken.trim().isNotEmpty)
            ? {'mp_access_token': mpAccessToken.trim()}
            : null,
      );
      final response = await client.get(
        uri,
        headers: {'Accept': 'application/json'},
      );

      if (response.statusCode == 200) {
        final decoded = json.decode(response.body);
        if (decoded is Map<String, dynamic> && decoded['devices'] is List) {
          return List<Map<String, dynamic>>.from(
            (decoded['devices'] as List).whereType<Map<String, dynamic>>(),
          );
        }
        return [];
      } else if (response.statusCode == 404) {
        throw const FormatException('ENDPOINT_NOT_FOUND');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al consultar terminales Point.'));
      }
    } catch (e) {
      if (e is FormatException && e.message == 'ENDPOINT_NOT_FOUND') rethrow;
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> updateMpPointDeviceOperatingMode({
    required String deviceId,
    required String operatingMode,
    String? mpAccessToken,
  }) async {
    try {
      final payload = <String, dynamic>{
        'device_id': deviceId,
        'operating_mode': operatingMode,
        if (mpAccessToken != null && mpAccessToken.trim().isNotEmpty)
          'mp_access_token': mpAccessToken.trim(),
      };
      final response = await client.patch(
        Uri.parse('$baseUrl/pos/mp/devices/operating-mode'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: json.encode(payload),
      );

      if (response.statusCode == 200) {
        return json.decode(response.body) as Map<String, dynamic>;
      } else if (response.statusCode == 404) {
        throw const FormatException('ENDPOINT_NOT_FOUND');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al actualizar modo de la terminal Point.'));
      }
    } catch (e) {
      if (e is FormatException && e.message == 'ENDPOINT_NOT_FOUND') rethrow;
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> uploadAfipCertificates({
    required String cuit,
    required List<int> certBytes,
    required String certFilename,
    required List<int> keyBytes,
    required String keyFilename,
    String? keyPassphrase,
  }) async {
    try {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('$baseUrl/settings/afip/upload-certificates'),
      );
      request.headers['Accept'] = 'application/json';

      request.fields['cuit'] = cuit;
      if (keyPassphrase != null && keyPassphrase.trim().isNotEmpty) {
        request.fields['key_passphrase'] = keyPassphrase.trim();
      }

      request.files.add(
        http.MultipartFile.fromBytes(
          'cert_file',
          certBytes,
          filename: certFilename,
        ),
      );

      if (keyBytes.isNotEmpty) {
        request.files.add(
          http.MultipartFile.fromBytes(
            'key_file',
            keyBytes,
            filename: keyFilename,
          ),
        );
      }

      final streamedResponse = await client.send(request);
      final response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200) {
        try {
          return json.decode(response.body) as Map<String, dynamic>;
        } catch (_) {
          throw const FormatException('La respuesta del servidor no es un JSON válido.');
        }
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al subir certificados de ARCA (Status: ${response.statusCode})'));
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> generateAfipCsr({
    required String cuit,
    String? companyName,
    bool forceNewKey = false,
  }) async {
    try {
      final response = await client.post(
        Uri.parse('$baseUrl/settings/afip/generate-csr'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: json.encode({
          'cuit': cuit,
          if (companyName != null && companyName.trim().isNotEmpty)
            'company_name': companyName.trim(),
          'force_new_key': forceNewKey,
        }),
      );

      if (response.statusCode == 200) {
        return json.decode(response.body) as Map<String, dynamic>;
      } else {
        throw Exception(_parseApiError(response.body, 'Error al generar solicitud CSR (Status: ${response.statusCode})'));
      }
    } catch (e) {
      rethrow;
    }
  }

  @override
  Future<List<EcommerceIntegrationModel>> fetchEcommerceIntegrations() async {
    try {
      final response = await client.get(
        Uri.parse('$baseUrl/ecommerce/integrations'),
        headers: {'Accept': 'application/json'},
      );

      if (response.statusCode == 200) {
        try {
          final decoded = json.decode(response.body);
          if (decoded is List) {
            return decoded
                .map((item) => EcommerceIntegrationModel.fromJson(item as Map<String, dynamic>))
                .toList();
          }
          return [];
        } catch (_) {
          throw const FormatException('La respuesta del servidor no es un JSON válido.');
        }
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al obtener integraciones de e-commerce (Status: ${response.statusCode})'));
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<EcommerceIntegrationModel> createEcommerceIntegration(Map<String, dynamic> data) async {
    try {
      final response = await client.post(
        Uri.parse('$baseUrl/ecommerce/integrations'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: json.encode(data),
      );

      if (response.statusCode == 200 || response.statusCode == 201) {
        try {
          final decoded = json.decode(response.body) as Map<String, dynamic>;
          final integrationJson = decoded['integration'] ?? decoded;
          return EcommerceIntegrationModel.fromJson(integrationJson as Map<String, dynamic>);
        } catch (_) {
          throw const FormatException('La respuesta del servidor no es un JSON válido.');
        }
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al crear integración de e-commerce (Status: ${response.statusCode})'));
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<EcommerceIntegrationModel> updateEcommerceIntegration(int id, Map<String, dynamic> data) async {
    try {
      final response = await client.put(
        Uri.parse('$baseUrl/ecommerce/integrations/$id'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: json.encode(data),
      );

      if (response.statusCode == 200) {
        try {
          final decoded = json.decode(response.body) as Map<String, dynamic>;
          final integrationJson = decoded['integration'] ?? decoded;
          return EcommerceIntegrationModel.fromJson(integrationJson as Map<String, dynamic>);
        } catch (_) {
          throw const FormatException('La respuesta del servidor no es un JSON válido.');
        }
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al actualizar integración de e-commerce (Status: ${response.statusCode})'));
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<bool> deleteEcommerceIntegration(int id) async {
    try {
      final response = await client.delete(
        Uri.parse('$baseUrl/ecommerce/integrations/$id'),
        headers: {'Accept': 'application/json'},
      );

      if (response.statusCode == 200) {
        return true;
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al eliminar integración de e-commerce (Status: ${response.statusCode})'));
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> testEcommerceConnection(int id) async {
    try {
      final response = await client.post(
        Uri.parse('$baseUrl/ecommerce/integrations/$id/test-connection'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
      );

      final Map<String, dynamic> decoded;
      try {
        decoded = json.decode(response.body) as Map<String, dynamic>;
      } catch (_) {
        throw const FormatException('La respuesta del servidor no es un JSON válido.');
      }

      if (response.statusCode == 200) {
        return {
          'success': decoded['success'] == true,
          'message': decoded['message']?.toString() ?? 'Conexión exitosa',
          ...decoded,
        };
      } else {
        return {
          'success': false,
          'message': decoded['message']?.toString() ?? 'Error al conectar con la plataforma',
          ...decoded,
        };
      }
    } on FormatException catch (e) {
      return {'success': false, 'message': e.message};
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        return {
          'success': false,
          'message': 'No se pudo conectar con el servidor principal.',
        };
      }
      return {
        'success': false,
        'message': 'Error inesperado al probar la conexión: $e',
      };
    }
  }

  @override
  Future<EcommerceIntegrationModel> toggleEcommerceActive(int id) async {
    try {
      final response = await client.post(
        Uri.parse('$baseUrl/ecommerce/integrations/$id/toggle-active'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
      );

      if (response.statusCode == 200) {
        try {
          final decoded = json.decode(response.body) as Map<String, dynamic>;
          final integrationJson = decoded['integration'] ?? decoded;
          return EcommerceIntegrationModel.fromJson(integrationJson as Map<String, dynamic>);
        } catch (_) {
          throw const FormatException('La respuesta del servidor no es un JSON válido.');
        }
      } else if (response.statusCode == 404) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      } else if (response.statusCode == 500) {
        throw Exception('Error interno del servidor. Contacte a soporte técnico.');
      } else {
        throw Exception(_parseApiError(response.body, 'Error al cambiar estado de la integración (Status: ${response.statusCode})'));
      }
    } on FormatException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('SocketException') ||
          errStr.contains('TimeoutException') ||
          errStr.contains('ClientException')) {
        throw Exception('Error de conexión: No se encontró el servidor. Verifica la URL configurada.');
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> importEcommerceCatalog(int id) async {
    try {
      final response = await client.post(
        Uri.parse('$baseUrl/ecommerce/integrations/$id/import-catalog'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
      );

      final Map<String, dynamic> decoded;
      try {
        decoded = json.decode(response.body) as Map<String, dynamic>;
      } catch (_) {
        throw const FormatException('La respuesta del servidor no es un JSON válido.');
      }

      if (response.statusCode == 200) {
        return {
          'success': true,
          ...decoded,
        };
      } else {
        return {
          'success': false,
          'message': decoded['message']?.toString() ?? 'Error al importar catálogo desde la web',
          ...decoded,
        };
      }
    } on FormatException catch (e) {
      return {'success': false, 'message': e.message};
    } catch (e) {
      return {
        'success': false,
        'message': 'Error de conexión al importar catálogo: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> exportEcommerceCatalog(int id) async {
    try {
      final response = await client.post(
        Uri.parse('$baseUrl/ecommerce/integrations/$id/export-catalog'),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
      );

      final Map<String, dynamic> decoded;
      try {
        decoded = json.decode(response.body) as Map<String, dynamic>;
      } catch (_) {
        throw const FormatException('La respuesta del servidor no es un JSON válido.');
      }

      if (response.statusCode == 200) {
        return {
          'success': true,
          ...decoded,
        };
      } else {
        return {
          'success': false,
          'message': decoded['message']?.toString() ?? 'Error al sembrar catálogo en la web',
          ...decoded,
        };
      }
    } on FormatException catch (e) {
      return {'success': false, 'message': e.message};
    } catch (e) {
      return {
        'success': false,
        'message': 'Error de conexión al sembrar catálogo: $e',
      };
    }
  }

  Future<Map<String, dynamic>> _callDemoEndpoint(
    String path, {
    bool isPost = false,
    Map<String, dynamic>? body,
    required String fallbackError,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl$path');
      final headers = {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      };
      final response = isPost
          ? await client.post(uri, headers: headers, body: json.encode(body ?? {}))
          : await client.get(uri, headers: headers);

      final Map<String, dynamic> decoded;
      try {
        decoded = json.decode(response.body) as Map<String, dynamic>;
      } catch (_) {
        throw const FormatException('La respuesta del servidor no es un JSON válido.');
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        return {
          'success': true,
          ...decoded,
        };
      }
      return {
        'success': false,
        'status_code': response.statusCode,
        'message': decoded['message']?.toString() ?? fallbackError,
        ...decoded,
      };
    } on FormatException catch (e) {
      return {'success': false, 'message': e.message};
    } catch (e) {
      return {
        'success': false,
        'message': '$fallbackError: $e',
      };
    }
  }

  @override
  Future<Map<String, dynamic>> fetchDemoStatus() => _callDemoEndpoint(
        '/system/demo/status',
        fallbackError: 'No se pudo consultar el estado del modo demo',
      );

  @override
  Future<Map<String, dynamic>> seedDemoEnvironment() => _callDemoEndpoint(
        '/system/demo/seed',
        isPost: true,
        fallbackError: 'Error al cargar los datos de ejemplo',
      );

  @override
  Future<Map<String, dynamic>> dismissDemoOnboarding() => _callDemoEndpoint(
        '/system/demo/dismiss-onboarding',
        isPost: true,
        fallbackError: 'No se pudo omitir la invitación inicial',
      );

  @override
  Future<Map<String, dynamic>> resetDemoEnvironment({
    required String adminPin,
    required String confirmationText,
  }) =>
      _callDemoEndpoint(
        '/system/demo/reset',
        isPost: true,
        body: {
          'admin_pin': adminPin,
          'confirmation_text': confirmationText,
        },
        fallbackError: 'No se pudieron limpiar los datos de ejemplo',
      );

  @override
  Future<Map<String, dynamic>> prepareCleanTrialEnvironment({
    required String adminPin,
    required String confirmationText,
  }) =>
      _callDemoEndpoint(
        '/system/demo/prepare-clean-trial',
        isPost: true,
        body: {
          'admin_pin': adminPin,
          'confirmation_text': confirmationText,
        },
        fallbackError: 'No se pudo reiniciar la base del período de prueba',
      );
}
