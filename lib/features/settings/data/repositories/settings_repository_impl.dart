import '../../domain/entities/business_settings.dart';
import '../../domain/entities/ecommerce_integration.dart';
import '../../domain/repositories/settings_repository.dart';
import '../datasources/settings_remote_datasource.dart';

class SettingsRepositoryImpl implements SettingsRepository {
  final SettingsRemoteDataSource remoteDataSource;

  SettingsRepositoryImpl({required this.remoteDataSource});

  @override
  Future<BusinessSettings> getSettings() async {
    return await remoteDataSource.fetchSettings();
  }

  @override
  Future<BusinessSettings> updateSettings(Map<String, dynamic> data) async {
    return await remoteDataSource.updateSettings(data);
  }

  @override
  Future<String> uploadLogo(String filePath, {List<int>? bytes, String? filename}) async {
    return await remoteDataSource.uploadLogo(filePath, bytes: bytes, filename: filename);
  }

  @override
  Future<Map<String, dynamic>> fetchIntegrations() async {
    return await remoteDataSource.fetchIntegrations();
  }

  @override
  Future<bool> updateIntegrations(Map<String, dynamic> data) async {
    return await remoteDataSource.updateIntegrations(data);
  }

  @override
  Future<Map<String, dynamic>> testMercadoPagoConnection({String? mpAccessToken}) async {
    return await remoteDataSource.testMercadoPagoConnection(mpAccessToken: mpAccessToken);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchMpPointDevices({String? mpAccessToken}) async {
    return await remoteDataSource.fetchMpPointDevices(mpAccessToken: mpAccessToken);
  }

  @override
  Future<Map<String, dynamic>> updateMpPointDeviceOperatingMode({
    required String deviceId,
    required String operatingMode,
    String? mpAccessToken,
  }) async {
    return await remoteDataSource.updateMpPointDeviceOperatingMode(
      deviceId: deviceId,
      operatingMode: operatingMode,
      mpAccessToken: mpAccessToken,
    );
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
    return await remoteDataSource.uploadAfipCertificates(
      cuit: cuit,
      certBytes: certBytes,
      certFilename: certFilename,
      keyBytes: keyBytes,
      keyFilename: keyFilename,
      keyPassphrase: keyPassphrase,
    );
  }

  @override
  Future<Map<String, dynamic>> generateAfipCsr({
    required String cuit,
    String? companyName,
    bool forceNewKey = false,
  }) async {
    return await remoteDataSource.generateAfipCsr(
      cuit: cuit,
      companyName: companyName,
      forceNewKey: forceNewKey,
    );
  }

  @override
  Future<List<EcommerceIntegration>> getEcommerceIntegrations() async {
    final list = await remoteDataSource.fetchEcommerceIntegrations();
    return List<EcommerceIntegration>.from(list);
  }

  @override
  Future<EcommerceIntegration> createEcommerceIntegration(Map<String, dynamic> data) async {
    return await remoteDataSource.createEcommerceIntegration(data);
  }

  @override
  Future<EcommerceIntegration> updateEcommerceIntegration(int id, Map<String, dynamic> data) async {
    return await remoteDataSource.updateEcommerceIntegration(id, data);
  }

  @override
  Future<bool> deleteEcommerceIntegration(int id) async {
    return await remoteDataSource.deleteEcommerceIntegration(id);
  }

  @override
  Future<Map<String, dynamic>> testEcommerceConnection(int id) async {
    return await remoteDataSource.testEcommerceConnection(id);
  }

  @override
  Future<EcommerceIntegration> toggleEcommerceActive(int id) async {
    return await remoteDataSource.toggleEcommerceActive(id);
  }

  @override
  Future<Map<String, dynamic>> importEcommerceCatalog(int id) async {
    return await remoteDataSource.importEcommerceCatalog(id);
  }

  @override
  Future<Map<String, dynamic>> exportEcommerceCatalog(int id) async {
    return await remoteDataSource.exportEcommerceCatalog(id);
  }

  @override
  Future<Map<String, dynamic>> fetchDemoStatus() async {
    return await remoteDataSource.fetchDemoStatus();
  }

  @override
  Future<Map<String, dynamic>> seedDemoEnvironment() async {
    return await remoteDataSource.seedDemoEnvironment();
  }

  @override
  Future<Map<String, dynamic>> dismissDemoOnboarding() async {
    return await remoteDataSource.dismissDemoOnboarding();
  }

  @override
  Future<Map<String, dynamic>> resetDemoEnvironment({
    required String adminPin,
    required String confirmationText,
  }) async {
    return await remoteDataSource.resetDemoEnvironment(
      adminPin: adminPin,
      confirmationText: confirmationText,
    );
  }

  @override
  Future<Map<String, dynamic>> prepareCleanTrialEnvironment({
    required String adminPin,
    required String confirmationText,
  }) async {
    return await remoteDataSource.prepareCleanTrialEnvironment(
      adminPin: adminPin,
      confirmationText: confirmationText,
    );
  }

  @override
  void updateBaseUrl(String newUrl) {
    if (remoteDataSource is SettingsRemoteDataSourceImpl) {
      (remoteDataSource as SettingsRemoteDataSourceImpl).updateBaseUrl(newUrl);
    }
  }
}
