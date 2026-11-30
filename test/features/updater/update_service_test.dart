import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend_desktop/core/presentation/widgets/global_app_bar.dart';
import 'package:frontend_desktop/features/settings/data/models/business_settings_model.dart';
import 'package:frontend_desktop/features/settings/domain/entities/business_settings.dart';
import 'package:frontend_desktop/features/settings/domain/repositories/settings_repository.dart';
import 'package:frontend_desktop/features/settings/domain/usecases/get_settings_usecase.dart';
import 'package:frontend_desktop/features/settings/domain/usecases/update_settings_usecase.dart';
import 'package:frontend_desktop/features/settings/presentation/providers/settings_provider.dart';
import 'package:frontend_desktop/features/updater/data/models/update_info.dart';
import 'package:frontend_desktop/features/updater/data/services/ota_startup_checker.dart';
import 'package:frontend_desktop/features/updater/data/services/update_service.dart';
import 'package:frontend_desktop/features/updater/presentation/widgets/upgrade_news_dialog.dart';

class _StubLegacySettingsRepo implements SettingsRepository {
  final BusinessSettings stubSettings;
  _StubLegacySettingsRepo(this.stubSettings);

  @override
  Future<BusinessSettings> getSettings() async => stubSettings;

  @override
  Future<BusinessSettings> updateSettings(Map<String, dynamic> data) async =>
      stubSettings;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UpdateService().resetForTesting();
  });

  tearDown(() {
    UpdateService().resetForTesting();
  });

  group('UpdateService - Singleton, Anti Race-Condition y Canales', () {
    test('UpdateService retorna siempre la misma instancia singleton', () {
      final a = UpdateService();
      final b = UpdateService.instance;
      expect(identical(a, b), isTrue);
    });

    test('Anti race-condition: respuesta lenta de beta queda descartada tras cambio rápido a stable', () async {
      final betaFrontendGate = Completer<void>();
      final requestsLog = <String>[];

      final client = MockClient((request) async {
        if (request.url.path.endsWith('/version-check')) {
          return http.Response(jsonEncode({'version': '2.1.2'}), 200);
        }
        final channel = request.url.queryParameters['channel'] ?? 'stable';
        final component = request.url.queryParameters['component'] ?? 'frontend';
        requestsLog.add('$channel:$component');

        if (channel == 'beta') {
          if (component == 'frontend') {
            await betaFrontendGate.future;
            return http.Response(
              jsonEncode({
                'success': true,
                'update_available': true,
                'data': {
                  'version': '2.9.9-beta',
                  'download_url': 'https://example.com/beta.zip',
                  'changelog': 'Beta feature',
                  'is_critical': false,
                },
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({'success': true, 'update_available': false}),
            200,
          );
        }

        // Canal stable responde sin actualizaciones pendientes
        return http.Response(
          jsonEncode({'success': true, 'update_available': false}),
          200,
        );
      });

      final service = UpdateService();
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.1.2',
        forceAllowInDebug: true,
      );

      // 1. Dispara cambio a beta (quedará suspendido en frontend check)
      final betaFuture = service.setChannel('beta');
      // Permitir que llegue hasta betaFrontendGate
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(UpdateService.isSwitchingChannelNotifier.value, isTrue);

      // 2. Usuario vuelve rápidamente a stable antes de que beta responda
      final stableResult = await service.setChannel('stable');
      expect(stableResult.channel, 'stable');
      expect(stableResult.hasAny, isFalse);
      expect(UpdateService.updateNotifier.value?.channel, 'stable');
      expect(UpdateService.updateNotifier.value?.hasAny, isFalse);
      expect(UpdateService.isSwitchingChannelNotifier.value, isFalse);

      // 3. Finalmente llega la respuesta tardía de beta: debe descartarse y NO pisar stable
      betaFrontendGate.complete();
      final lateBetaReturn = await betaFuture;

      expect(lateBetaReturn.channel, 'stable');
      expect(UpdateService.updateNotifier.value?.channel, 'stable');
      expect(UpdateService.updateNotifier.value?.hasAny, isFalse);
      expect(UpdateService.channelNotifier.value, 'stable');
    });

    test('setChannel limpia inmediatamente updateNotifier antes de completar la red', () async {
      final netGate = Completer<void>();

      final client = MockClient((request) async {
        if (request.url.path.endsWith('/version-check')) {
          return http.Response(jsonEncode({'version': '2.1.2'}), 200);
        }
        await netGate.future;
        return http.Response(
          jsonEncode({'success': true, 'update_available': false}),
          200,
        );
      });

      final service = UpdateService();
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.1.2',
        forceAllowInDebug: true,
      );

      // Simular que había un update beta mostrado en la barra
      UpdateService.updateNotifier.value = UpdateCheckResult(
        channel: 'beta',
        frontendUpdate: UpdateInfo(
          version: '2.2.0-beta.1',
          downloadUrl: 'https://example.com/fe.zip',
          changelog: 'Test beta',
          isCritical: false,
          component: 'frontend',
        ),
      );

      // Cambiar a stable: debe borrar el badge inmediatamente antes del await de red
      final pending = service.setChannel('stable');
      expect(UpdateService.updateNotifier.value, isNull);
      expect(UpdateService.channelNotifier.value, 'stable');
      expect(UpdateService.isSwitchingChannelNotifier.value, isTrue);

      netGate.complete();
      await pending;
      expect(UpdateService.isSwitchingChannelNotifier.value, isFalse);
      expect(UpdateService.updateNotifier.value?.hasAny, isFalse);
    });

    test('Polling singleton no duplica timers y falla en silencio cuando está offline', () async {
      int hitCount = 0;
      int cloudCheckCount = 0;
      final client = MockClient((request) async {
        hitCount++;
        if (request.url.path.endsWith('/api/check-update')) {
          cloudCheckCount++;
        }
        throw const SocketException('Sin conexión');
      });

      final service = UpdateService();
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.1.2',
        forceAllowInDebug: true,
      );

      // Estado previo existente que no debe borrarse por un hipo offline del polling
      final existing = UpdateCheckResult(
        channel: 'stable',
        frontendUpdate: UpdateInfo(
          version: '2.2.0',
          downloadUrl: 'https://example.com/app.zip',
          changelog: 'Stable update',
          isCritical: false,
          component: 'frontend',
        ),
      );
      UpdateService.updateNotifier.value = existing;

      // Polling silencioso directo no lanza excepción ni destruye badge existente
      final offlinePoll = await service.checkUpdate(throwErrors: false);
      expect(offlinePoll.serverChecked, isFalse);
      expect(UpdateService.updateNotifier.value?.frontendUpdate?.version, '2.2.0');

      // Llamar startPeriodicCheck varias veces mantiene un único timer activo
      service.startPeriodicCheck(
        interval: const Duration(milliseconds: 30),
        allowInDebug: true,
      );
      service.startPeriodicCheck(
        interval: const Duration(milliseconds: 30),
        allowInDebug: true,
      );
      expect(service.isPeriodicCheckActive, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 95));
      service.stopPeriodicCheck();
      expect(service.isPeriodicCheckActive, isFalse);
      // Con intervalo 30ms en ~95ms solo hubo 1 llamada manual + ~2-3 ticks de 1 único timer
      // (cloudCheckCount mide exactamente 1 consulta remota por ciclo)
      expect(cloudCheckCount, greaterThanOrEqualTo(2));
      expect(cloudCheckCount, lessThanOrEqualTo(5));
      expect(hitCount, greaterThanOrEqualTo(4));
      expect(hitCount, lessThanOrEqualTo(36));
    });

    test(
        'Fase 2 Auto-Resume: llamadas concurrentes a checkUpdate sobre el mismo canal completan ambas sin cancelarse mutuamente',
        () async {
      final serverGate = Completer<void>();

      final client = MockClient((request) async {
        if (request.url.path.endsWith('/version-check')) {
          return http.Response(jsonEncode({'version': '2.1.0'}), 200);
        }
        final component = request.url.queryParameters['component'];
        await serverGate.future;
        if (component == 'backend') {
          return http.Response(
            jsonEncode({
              'success': true,
              'update_available': true,
              'data': {
                'version': '2.1.2',
                'download_url': 'https://example.com/backend_2.1.2.zip',
                'changelog': 'Backend update',
                'is_critical': false,
              },
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({'success': true, 'update_available': false}),
          200,
        );
      });

      final service = UpdateService();
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.1.2',
        forceAllowInDebug: true,
      );

      // Simula main.dart (Auto-Resume post-OTA) y LoginScreen._checkForUpdates()
      // invocando checkUpdate() casi al mismo instante tras relanzar Sistema_POS.exe
      final autoResumeFuture = service.checkUpdate();
      final loginCheckFuture = service.checkUpdate(throwErrors: true);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      serverGate.complete();

      final results = await Future.wait([autoResumeFuture, loginCheckFuture]);
      expect(results[0].serverChecked, isTrue);
      expect(results[0].backendUpdate?.version, equals('2.1.2'));
      expect(results[1].serverChecked, isTrue);
      expect(results[1].backendUpdate?.version, equals('2.1.2'));
      expect(UpdateService.isCheckingNotifier.value, isFalse);
    });

    test(
        'Anti-Split-Brain: detecta desfase local (Backend 1.8.5 < App 2.2.2) solo en PC Servidor Principal y no en Terminales Secundarias',
        () async {
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/version-check')) {
          return http.Response(jsonEncode({'version': '1.8.5'}), 200);
        }
        return http.Response(
          jsonEncode({
            'success': true,
            'update_available': true,
            'data': {
              'version': '2.2.2',
              'download_url': null,
              'changelog': 'Salto 2.2.2',
              'is_critical': false,
              'can_auto_update': false,
              'ota_block_reason': 'missing_license',
            },
          }),
          200,
        );
      });

      final service = UpdateService();
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.2.2',
        isLocalMachineChecker: (_) async => true,
        forceAllowInDebug: true,
      );

      final mainServerRes = await service.checkUpdate(throwErrors: true);
      expect(mainServerRes.hasLocalServerSplitBrain, isTrue);
      expect(mainServerRes.currentRemoteBackendVersion, equals('1.8.5'));
      expect(mainServerRes.canAutoUpdate, isFalse);

      // En Caja Secundaria LAN jamás marca hasLocalServerSplitBrain local
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.2.2',
        isLocalMachineChecker: (_) async => false,
        forceAllowInDebug: true,
      );
      final secondaryRes = await service.checkUpdate(throwErrors: true);
      expect(secondaryRes.hasLocalServerSplitBrain, isFalse);
      expect(secondaryRes.isSecondaryLanTerminal, isTrue);

      // Comparador SemVer puro
      expect(UpdateService.compareSemver('1.8.5', '2.2.2'), lessThan(0));
      expect(UpdateService.compareSemver('v2.2.2', '2.2.2+15'), equals(0));
      expect(UpdateService.compareSemver('2.3.0', '2.2.9'), greaterThan(0));
    });

    test(
        'OTA Bridge v2.2.3: tolera HTTP 500 transitorios en /version-check (hasta 3 intentos), gestiona pending_backend_ota_target y distingue hasRemoteServerBehindApp en Caja Secundaria',
        () async {
      SharedPreferences.setMockInitialValues({
        UpdateService.kPendingBackendOtaTargetPrefKey: '2.2.3',
      });

      int versionCheckHits = 0;
      String simulatedLocalBackendVersion = '1.8.5';

      final client = MockClient((request) async {
        if (request.url.path.endsWith('/version-check')) {
          versionCheckHits++;
          // Simula 2 fallos HTTP 500 transitorios de bootstrap/cache/services.php en v1.8.5 seguidos de 200 OK
          if (versionCheckHits <= 2) {
            return http.Response('Internal Server Error', 500);
          }
          return http.Response(
            jsonEncode({
              'version': simulatedLocalBackendVersion,
              if (simulatedLocalBackendVersion == '2.2.3')
                'vendor_hash':
                    '0943abb386f80aa023c9f713e6f5943456ea95af5183c502495b3b2efcdf490d',
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'success': true,
            'update_available': simulatedLocalBackendVersion != '2.2.3',
            'data': simulatedLocalBackendVersion != '2.2.3'
                ? {
                    'version': '2.2.3',
                    'download_url':
                        'https://example.com/update_backend_v2.2.3.zip',
                    'changelog': 'Puente manos libres',
                    'is_critical': false,
                    'can_auto_update': true,
                  }
                : null,
          }),
          200,
        );
      });

      final service = UpdateService();
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.2.3',
        isLocalMachineChecker: (_) async => true,
        forceAllowInDebug: true,
      );

      // 1. Recupera en el 3er intento tras dos HTTP 500 y detecta Split-Brain local + paquete listo
      final resSplit = await service.checkUpdate(throwErrors: true);
      expect(versionCheckHits, equals(3));
      expect(resSplit.remoteServerVersionVerified, isTrue);
      expect(resSplit.currentRemoteBackendVersion, equals('1.8.5'));
      expect(resSplit.hasLocalServerSplitBrain, isTrue);
      expect(resSplit.backendUpdate?.canAutoUpdate, isTrue);

      // 2. En Caja Secundaria LAN contra servidor aún en 1.8.5 -> marca hasRemoteServerBehindApp (pasivo), nunca Split-Brain local
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.2.3',
        isLocalMachineChecker: (_) async => false,
        forceAllowInDebug: true,
      );
      final resSecondary = await service.checkUpdate(throwErrors: true);
      expect(resSecondary.hasLocalServerSplitBrain, isFalse);
      expect(resSecondary.hasRemoteServerBehindApp, isTrue);

      // 3. Una vez que el Servidor Local sube a 2.2.3, limpia automáticamente pending_backend_ota_target
      simulatedLocalBackendVersion = '2.2.3';
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.2.3',
        isLocalMachineChecker: (_) async => true,
        forceAllowInDebug: true,
      );
      final resSynced = await service.checkUpdate(throwErrors: true);
      expect(resSynced.hasLocalServerSplitBrain, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(UpdateService.kPendingBackendOtaTargetPrefKey),
        isNull,
      );
    });
  });

  group('UpdateBadgeWidget - Reactividad Visual Stable vs Beta', () {
    testWidgets('Muestra pill BETA cuando el canal es beta y Verificando Beta durante el cambio', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: UpdateBadgeWidget()),
          ),
        ),
      );

      // Sin updates ni cambio de canal -> oculto
      expect(find.text('Actualizar'), findsNothing);

      // Cambiando a Beta -> spinner de verificación
      UpdateService.channelNotifier.value = 'beta';
      UpdateService.isSwitchingChannelNotifier.value = true;
      await tester.pump();
      expect(find.text('Verificando Beta...'), findsOneWidget);

      // Llega actualización Beta
      UpdateService.isSwitchingChannelNotifier.value = false;
      UpdateService.updateNotifier.value = UpdateCheckResult(
        channel: 'beta',
        frontendUpdate: UpdateInfo(
          version: '2.3.0-beta.1',
          downloadUrl: 'https://example.com/beta.zip',
          changelog: 'Beta',
          isCritical: false,
          component: 'frontend',
        ),
      );
      await tester.pump();
      expect(find.text('Actualizar'), findsOneWidget);
      expect(find.text('BETA'), findsOneWidget);

      // Al volver a stable sin updates -> desaparece por completo
      UpdateService.updateNotifier.value = UpdateCheckResult(channel: 'stable');
      await tester.pump();
      expect(find.text('Actualizar'), findsNothing);
      expect(find.text('BETA'), findsNothing);
    });

    test('checkUpdate envía X-Ota-Protocol: 2 y X-Ota-Token desde SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({
        'license_ota_token': 'abc123tokenhash',
      });

      final capturedHeaders = <Map<String, String>>[];
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/version-check')) {
          return http.Response(jsonEncode({'version': '2.2.0'}), 200);
        }
        capturedHeaders.add(Map<String, String>.from(request.headers));
        return http.Response(
          jsonEncode({'success': true, 'update_available': false}),
          200,
        );
      });

      final service = UpdateService();
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.2.0',
        forceAllowInDebug: true,
      );

      final res = await service.checkUpdate();
      expect(res.currentFrontendVersion, '2.2.0');
      expect(capturedHeaders, hasLength(2));
      for (final h in capturedHeaders) {
        expect(h['X-Ota-Protocol'], '2');
        expect(h['X-Ota-Token'], 'abc123tokenhash');
      }
    });

    testWidgets('Lifetime bloqueado muestra badge sutil ✨ Novedades, abre UpgradeNewsDialog y permite ocultar versión hasta la siguiente', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      UpdateService.updateNotifier.value = UpdateCheckResult(
        channel: 'stable',
        currentFrontendVersion: '2.2.0',
        frontendUpdate: UpdateInfo(
          version: '2.3.0',
          downloadUrl: '',
          changelog: '• Facturación rápida\n• Reporte de caja mejorado',
          isCritical: false,
          canAutoUpdate: false,
          otaBlockReason: 'lifetime_upgrade_required',
          component: 'frontend',
        ),
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: UpdateBadgeWidget()),
          ),
        ),
      );

      expect(find.text('✨ Novedades v2.3.0'), findsOneWidget);
      expect(find.text('Actualizar'), findsNothing);

      await tester.tap(find.text('✨ Novedades v2.3.0'));
      await tester.pumpAndSettle();

      expect(find.byType(UpgradeNewsDialog), findsOneWidget);
      expect(find.textContaining('Tu licencia actual es Pago Único (v2.2.0)'), findsOneWidget);
      expect(find.text('Ocultar aviso de esta versión'), findsOneWidget);

      await tester.tap(find.text('Ocultar aviso de esta versión'));
      await tester.pumpAndSettle();

      // El badge de la 2.3.0 desaparece de la barra superior
      expect(find.text('✨ Novedades v2.3.0'), findsNothing);

      // Si llega una versión más nueva (2.4.0), vuelve a mostrarse
      UpdateService.updateNotifier.value = UpdateCheckResult(
        channel: 'stable',
        currentFrontendVersion: '2.2.0',
        frontendUpdate: UpdateInfo(
          version: '2.4.0',
          downloadUrl: '',
          changelog: 'Novedades v2.4.0',
          isCritical: false,
          canAutoUpdate: false,
          otaBlockReason: 'lifetime_upgrade_required',
          component: 'frontend',
        ),
      );
      await tester.pump();
      expect(find.text('✨ Novedades v2.4.0'), findsOneWidget);
    });

    testWidgets('SaaS vencido o sin licencia no muestran badge comercial en UpdateBadgeWidget', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: UpdateBadgeWidget()),
          ),
        ),
      );

      UpdateService.updateNotifier.value = UpdateCheckResult(
        channel: 'stable',
        currentFrontendVersion: '2.2.0',
        frontendUpdate: UpdateInfo(
          version: '2.3.0',
          downloadUrl: '',
          changelog: 'Novedades',
          isCritical: false,
          canAutoUpdate: false,
          otaBlockReason: 'subscription_expired',
          component: 'frontend',
        ),
      );
      await tester.pump();
      expect(find.textContaining('Novedades'), findsNothing);
      expect(find.text('Actualizar'), findsNothing);

      UpdateService.updateNotifier.value = UpdateCheckResult(
        channel: 'stable',
        currentFrontendVersion: '2.2.0',
        frontendUpdate: UpdateInfo(
          version: '2.3.0',
          downloadUrl: '',
          changelog: 'Novedades',
          isCritical: false,
          canAutoUpdate: false,
          otaBlockReason: 'missing_license',
          component: 'frontend',
        ),
      );
      await tester.pump();
      expect(find.textContaining('Novedades'), findsNothing);
      expect(find.text('Actualizar'), findsNothing);
    });

    test(
        'B-01: deriva localmente license_ota_token ante backend legado (< v2.2.0) con license_key en claro, pero ignora claves enmascaradas pos_****',
        () async {
      const rawPlainKey = 'pos_1234567890abcdef1234567890abcdef';
      final expectedToken = sha256
          .convert(utf8.encode('caja4u-ota-v2:$rawPlainKey'))
          .toString();

      // 1. Backend v2.1.2: sin license_ota_token, con license_key en texto plano
      final legacyModel = BusinessSettingsModel.fromJson({
        'company_name': 'Comercio v2.1.2',
        'app_plan': 'pro',
        'license_plan_mode': 'saas',
        'license_key': rawPlainKey,
      });
      expect(legacyModel.licenseOtaToken, equals(expectedToken));

      // 2. Clave enmascarada pos_**** sin license_ota_token jamás debe hashearse
      final maskedWithoutToken = BusinessSettingsModel.fromJson({
        'company_name': 'Comercio Enmascarado',
        'license_key': 'pos_****cdef',
      });
      expect(maskedWithoutToken.licenseOtaToken, isNull);
      expect(
        BusinessSettingsModel.computeFallbackOtaToken('pos_****cdef'),
        isNull,
      );
      expect(BusinessSettingsModel.computeFallbackOtaToken('   '), isNull);

      // 3. Flujo completo Fase 2 Auto-Resume: SettingsProvider persiste el token derivado
      // y UpdateService.checkUpdate() lo envía en X-Ota-Token contra /api/check-update
      final repo = _StubLegacySettingsRepo(legacyModel);
      final settingsProv = SettingsProvider(
        getSettingsUseCase: GetSettingsUseCase(repo),
        updateSettingsUseCase: UpdateSettingsUseCase(repo),
      );
      await settingsProv.loadSettings();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('license_ota_token'), equals(expectedToken));

      final capturedHeaders = <Map<String, String>>[];
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/version-check')) {
          return http.Response(jsonEncode({'version': '2.1.2'}), 200);
        }
        capturedHeaders.add(Map<String, String>.from(request.headers));
        return http.Response(
          jsonEncode({
            'success': true,
            'update_available': true,
            'data': {
              'version': '2.2.0',
              'download_url': 'https://r2.example.com/backend_2.2.0.zip',
              'changelog': 'Backend v2.2.0',
              'is_critical': false,
              'can_auto_update': true,
            },
          }),
          200,
        );
      });

      final service = UpdateService();
      service.configureForTesting(
        httpClient: client,
        frontendVersionProvider: () async => '2.2.0',
        forceAllowInDebug: true,
      );

      final check = await service.checkUpdate();
      expect(check.backendUpdate?.canAutoUpdate, isTrue);
      expect(capturedHeaders, isNotEmpty);
      for (final h in capturedHeaders) {
        expect(h['X-Ota-Protocol'], equals('2'));
        expect(h['X-Ota-Token'], equals(expectedToken));
      }
      settingsProv.dispose();
    });

    testWidgets(
        'OTA-01 & OTA-02: PC Principal recibe Integral, PC Secundaria LAN retiene backendUpdate y frontendUpdate (waitingForMainServerUpdate) hasta que actualice la Principal, y luego habilita solo Actualiz. App',
        (tester) async {
      final capturedBackendParams = <Map<String, String>>[];

      MockClient buildOtaMockClient({
        required String remoteBackendVersion,
        required bool backendHasUpdate,
        required bool frontendHasUpdate,
        bool isCritical = false,
      }) {
        return MockClient((request) async {
          if (request.url.path.endsWith('/version-check')) {
            return http.Response(
              jsonEncode({'version': remoteBackendVersion}),
              200,
            );
          }
          final component = request.url.queryParameters['component'];
          if (component == 'backend') {
            capturedBackendParams.add(
              Map<String, String>.from(request.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'success': true,
                'update_available': backendHasUpdate,
                'data': backendHasUpdate
                    ? {
                        'version': '2.2.1',
                        'download_url':
                            'https://r2.example.com/backend_2.2.1.zip',
                        'changelog': 'Mejoras servidor v2.2.1',
                        'is_critical': isCritical,
                        'can_auto_update': true,
                      }
                    : null,
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'success': true,
              'update_available': frontendHasUpdate,
              'data': frontendHasUpdate
                  ? {
                      'version': '2.2.1',
                      'download_url': 'https://r2.example.com/app_2.2.1.zip',
                      'changelog': 'Mejoras app v2.2.1',
                      'is_critical': isCritical,
                      'can_auto_update': true,
                    }
                  : null,
            }),
            200,
          );
        });
      }

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: UpdateBadgeWidget()),
          ),
        ),
      );

      // 1) PC Principal (127.0.0.1): envía current_frontend_version en backend y habilita Actualización Integral
      SharedPreferences.setMockInitialValues({
        'pos_api': 'http://127.0.0.1/Sistema_POS/pos-backend/public/api',
      });
      final service = UpdateService();
      service.configureForTesting(
        httpClient: buildOtaMockClient(
          remoteBackendVersion: '1.8.5',
          backendHasUpdate: true,
          frontendHasUpdate: true,
        ),
        frontendVersionProvider: () async => '2.2.0',
        isLocalMachineChecker: (_) async => true,
        forceAllowInDebug: true,
      );

      final primaryRes = await service.checkUpdate();
      expect(primaryRes.isSecondaryLanTerminal, isFalse);
      expect(primaryRes.waitingForMainServerUpdate, isFalse);
      expect(primaryRes.frontendUpdate?.version, '2.2.1');
      expect(primaryRes.backendUpdate?.version, '2.2.1');
      expect(primaryRes.isFullSystemUpdate, isTrue);
      expect(primaryRes.hasRemoteBackendPendingNotice, isFalse);
      expect(capturedBackendParams.last['current_version'], '1.8.5');
      expect(capturedBackendParams.last['current_frontend_version'], '2.2.0');

      // 2) PC Secundaria LAN (192.168.1.150) con App 2.2.0 y Servidor Principal aún en 1.8.5 (incluso con isCritical=true):
      //    NO habilita ni backendUpdate ni frontendUpdate (waitingForMainServerUpdate == true) para impedir que un cajero adelante la Secundaria.
      SharedPreferences.setMockInitialValues({
        'pos_api': 'http://192.168.1.150/Sistema_POS/pos-backend/public/api',
      });
      service.configureForTesting(
        httpClient: buildOtaMockClient(
          remoteBackendVersion: '1.8.5',
          backendHasUpdate: true,
          frontendHasUpdate: true,
          isCritical: true,
        ),
        frontendVersionProvider: () async => '2.2.0',
        isLocalMachineChecker: (_) async => false,
        forceAllowInDebug: true,
      );

      final secBlockedUntilMain = await service.checkUpdate();
      expect(secBlockedUntilMain.isSecondaryLanTerminal, isTrue);
      expect(secBlockedUntilMain.waitingForMainServerUpdate, isTrue);
      expect(secBlockedUntilMain.waitingMainServerTargetVersion, '2.2.1');
      expect(secBlockedUntilMain.heldFrontendVersion, '2.2.1');
      expect(secBlockedUntilMain.frontendUpdate, isNull);
      expect(secBlockedUntilMain.backendUpdate, isNull);
      expect(secBlockedUntilMain.hasAny, isFalse);
      expect(secBlockedUntilMain.canAutoUpdate, isFalse);
      expect(secBlockedUntilMain.isFullSystemUpdate, isFalse);
      expect(secBlockedUntilMain.hasRemoteBackendPendingNotice, isTrue);
      expect(secBlockedUntilMain.remoteBackendPendingInfo?.canAutoUpdate, isFalse);
      expect(secBlockedUntilMain.remoteBackendPendingInfo?.downloadUrl, isEmpty);
      expect(
        secBlockedUntilMain.remoteBackendNotice,
        contains('Primero debés actualizar la PC Servidor Principal (192.168.1.150'),
      );

      await tester.pump();
      expect(find.text('Actualizar'), findsNothing);
      expect(find.textContaining('Novedades'), findsNothing);

      // 3) Apenas la PC Principal actualiza su Backend a 2.2.1 (backendHasUpdate == false):
      //    waitingForMainServerUpdate pasa a false y la Secundaria habilita normalmente "Actualiz. App" (solo Frontend).
      service.configureForTesting(
        httpClient: buildOtaMockClient(
          remoteBackendVersion: '2.2.1',
          backendHasUpdate: false,
          frontendHasUpdate: true,
        ),
        frontendVersionProvider: () async => '2.2.0',
        isLocalMachineChecker: (_) async => false,
        forceAllowInDebug: true,
      );

      final secReadyForAppOnly = await service.checkUpdate();
      expect(secReadyForAppOnly.isSecondaryLanTerminal, isTrue);
      expect(secReadyForAppOnly.waitingForMainServerUpdate, isFalse);
      expect(secReadyForAppOnly.backendUpdate, isNull);
      expect(secReadyForAppOnly.frontendUpdate?.version, '2.2.1');
      expect(secReadyForAppOnly.hasAny, isTrue);
      expect(secReadyForAppOnly.canAutoUpdate, isTrue);
      expect(secReadyForAppOnly.isFullSystemUpdate, isFalse);
      expect(secReadyForAppOnly.hasRemoteBackendPendingNotice, isFalse);

      await tester.pump();
      expect(find.text('Actualizar'), findsOneWidget);

      // 4) PC Secundaria LAN ya en 2.2.1 mientras la PC Principal sigue en 1.8.5:
      //    hasAny == false, barra superior NO muestra badge permanente "Actualizar", y conserva aviso informativo.
      service.configureForTesting(
        httpClient: buildOtaMockClient(
          remoteBackendVersion: '1.8.5',
          backendHasUpdate: true,
          frontendHasUpdate: false,
        ),
        frontendVersionProvider: () async => '2.2.1',
        isLocalMachineChecker: (_) async => false,
        forceAllowInDebug: true,
      );

      final secAlreadyUpdated = await service.checkUpdate();
      expect(secAlreadyUpdated.isSecondaryLanTerminal, isTrue);
      expect(secAlreadyUpdated.waitingForMainServerUpdate, isTrue);
      expect(secAlreadyUpdated.frontendUpdate, isNull);
      expect(secAlreadyUpdated.backendUpdate, isNull);
      expect(secAlreadyUpdated.hasAny, isFalse);
      expect(secAlreadyUpdated.hasRemoteBackendPendingNotice, isTrue);
      expect(secAlreadyUpdated.remoteServerHost, '192.168.1.150');
      expect(secAlreadyUpdated.remoteBackendNotice, contains('192.168.1.150'));
      expect(secAlreadyUpdated.remoteBackendNotice, contains('v1.8.5'));
      expect(secAlreadyUpdated.remoteBackendNotice, contains('v2.2.1'));

      await tester.pump();
      expect(find.text('Actualizar'), findsNothing);
    });

    test(
        'OTA-02: cuando throwErrors=true y falla la conexión, distingue entre servidor principal (con IP/host) en Caja Secundaria LAN y servidor local en PC Principal',
        () async {
      final service = UpdateService();

      // 1) Caja Secundaria LAN con SocketException -> menciona servidor principal + IP
      SharedPreferences.setMockInitialValues({
        'pos_api': 'http://192.168.1.150:8000/Sistema_POS/pos-backend/public/api',
      });
      service.configureForTesting(
        httpClient: MockClient((_) async {
          throw const SocketException('Connection refused');
        }),
        frontendVersionProvider: () async => '2.2.1',
        isLocalMachineChecker: (_) async => false,
        forceAllowInDebug: true,
      );

      await expectLater(
        () => service.checkUpdate(throwErrors: true),
        throwsA(
          predicate(
            (e) =>
                e.toString().contains(
                    'El servidor principal (192.168.1.150) está apagado o inaccesible.') &&
                !e.toString().contains('servidor local'),
          ),
        ),
      );

      // 2) Caja Secundaria LAN con TimeoutException -> menciona servidor principal + IP (Timeout)
      service.configureForTesting(
        httpClient: MockClient((_) async {
          throw TimeoutException('Timed out');
        }),
        frontendVersionProvider: () async => '2.2.1',
        isLocalMachineChecker: (_) async => false,
        forceAllowInDebug: true,
      );

      await expectLater(
        () => service.checkUpdate(throwErrors: true),
        throwsA(
          predicate(
            (e) =>
                e.toString().contains(
                    'El servidor principal (192.168.1.150) está apagado o iniciando (Timeout).') &&
                !e.toString().contains('servidor local'),
          ),
        ),
      );

      // 3) PC Principal con SocketException -> mantiene mensaje de servidor local
      SharedPreferences.setMockInitialValues({
        'pos_api': 'http://127.0.0.1/Sistema_POS/pos-backend/public/api',
      });
      service.configureForTesting(
        httpClient: MockClient((_) async {
          throw const SocketException('Connection refused');
        }),
        frontendVersionProvider: () async => '2.2.1',
        isLocalMachineChecker: (_) async => true,
        forceAllowInDebug: true,
      );

      await expectLater(
        () => service.checkUpdate(throwErrors: true),
        throwsA(
          predicate(
            (e) => e
                .toString()
                .contains('El servidor local está apagado o inaccesible.'),
          ),
        ),
      );
    });

    test(
        'Escenario Real v1.8.5 -> v2.2.4 Virgen: reconcilia AppData sucio, deriva X-Ota-Token desde license_key cruda con HTTP 500 inicial, aplica fallback stable->beta y frena spam license/sync',
        () async {
      // 1) Simular AppData real: com.example\frontend_desktop en beta (sin license_ota_token)
      //    y Dev4U\Caja4U preexistente sucio con update_channel=stable y caja4u_desktop_brand_v3_migrated=true
      final legacyPrefsFrom185 = <String, dynamic>{
        'flutter.pos_api':
            'http://192.168.1.150/Sistema_POS/pos-backend/public/api',
        'flutter.pos_api_local':
            'http://192.168.1.150/Sistema_POS/pos-backend/public/api',
        'flutter.backend_install_path':
            r'C:\laragon\www\Sistema_POS\pos-backend',
        'flutter.update_channel': 'beta',
      };
      final preExistingCaja4uPrefs = <String, dynamic>{
        'flutter.caja4u_desktop_brand_v3_migrated': true,
        'flutter.pos_api':
            'http://192.168.1.200/Sistema_POS/pos-backend/public/api',
        'flutter.update_channel': 'stable',
      };

      final didReconcile = OtaStartupChecker.reconcileLegacyPreferencesMap(
        legacyMap: legacyPrefsFrom185,
        newMap: preExistingCaja4uPrefs,
        legacyMtimeMs: 1796050121000,
        legacyIsNewer: true,
        forceLegacySync: true,
      );
      expect(didReconcile, isTrue);
      expect(preExistingCaja4uPrefs['flutter.update_channel'], 'beta');
      expect(
        preExistingCaja4uPrefs['flutter.pos_api'],
        'http://192.168.1.150/Sistema_POS/pos-backend/public/api',
      );
      expect(
        preExistingCaja4uPrefs['flutter.backend_install_path'],
        r'C:\laragon\www\Sistema_POS\pos-backend',
      );

      // 2) Simular el peor caso defensivo: incluso si update_channel hubiera quedado en 'stable'
      //    y NO existe license_ota_token en prefs, contra un Backend v1.8.5 que lanza HTTP 500 inicial
      const rawKey185 = 'pos_VIRGIN_185_NOTEBOOK_KEY';
      final expectedToken = sha256
          .convert(utf8.encode('caja4u-ota-v2:$rawKey185'))
          .toString();

      SharedPreferences.setMockInitialValues({
        'pos_api': 'http://192.168.1.150/Sistema_POS/pos-backend/public/api',
        'backend_install_path': r'C:\laragon\www\Sistema_POS\pos-backend',
        'update_channel': 'stable', // Peor caso: forzamos que arranque en stable para probar también el fallback a beta
        UpdateService.kPendingBackendOtaTargetPrefKey: '2.2.4',
        UpdateService.kPendingBackendOtaChannelHintPrefKey: 'beta',
      });

      int settingsHits = 0;
      int versionCheckHits = 0;
      final List<String> checkedChannels = <String>[];
      final List<String?> sentOtaTokens = <String?>[];

      final service = UpdateService();
      service.configureForTesting(
        frontendVersionProvider: () async => '2.2.4',
        isLocalMachineChecker: (_) async => true,
        forceAllowInDebug: true,
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/settings')) {
            settingsHits++;
            if (settingsHits == 1) {
              // Hipo HTTP 500 clásico de SistemaPOS_Schedule en v1.8.5
              return http.Response('Target class [view] does not exist', 500);
            }
            // Respuesta real de SettingController::index() en v1.8.5 (sin license_ota_token, clave cruda)
            return http.Response(
              jsonEncode({
                'company_name': 'Despensa Notebook',
                'license_key': rawKey185,
                'app_plan': 'pro',
                'license_plan_mode': 'lifetime',
                'license_is_lifetime': '1',
                'last_license_check': '2026-09-01T10:00:00Z',
              }),
              200,
            );
          }

          if (request.url.path.endsWith('/version-check')) {
            versionCheckHits++;
            if (versionCheckHits == 1) {
              return http.Response('rename(packages.php): Access denied', 500);
            }
            return http.Response(jsonEncode({'version': '1.8.5'}), 200);
          }

          if (request.url.path.endsWith('/api/check-update')) {
            final comp = request.url.queryParameters['component'];
            final ch = request.url.queryParameters['channel'] ?? 'stable';
            checkedChannels.add('$comp:$ch');
            sentOtaTokens.add(request.headers['X-Ota-Token']);

            // En stable aún NO existe 2.2.4
            if (ch == 'stable') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'update_available': false,
                  'data': null,
                }),
                200,
              );
            }

            // En beta SÍ existe 2.2.4; requiere X-Ota-Token válido para devolver download_url
            if (comp == 'backend' && ch == 'beta') {
              final hasValidToken =
                  request.headers['X-Ota-Token'] == expectedToken;
              return http.Response(
                jsonEncode({
                  'success': true,
                  'update_available': true,
                  'data': {
                    'version': '2.2.4',
                    'download_url': hasValidToken
                        ? 'https://r2.caja4u.com/update_backend_v2.2.4.zip'
                        : null,
                    'app_download_url': hasValidToken
                        ? 'https://r2.caja4u.com/update_backend_app_v2.2.4.zip'
                        : null,
                    'vendor_hash': hasValidToken ? 'f' * 64 : null,
                    'changelog': 'Backend 2.2.4',
                    'is_critical': false,
                    'can_auto_update': hasValidToken,
                    'ota_block_reason':
                        hasValidToken ? null : 'missing_license',
                  },
                }),
                200,
              );
            }

            return http.Response(
              jsonEncode({
                'success': true,
                'update_available': false,
                'data': null,
              }),
              200,
            );
          }

          return http.Response('Not Found', 404);
        }),
      );

      final result = await service.checkUpdate(throwErrors: true);

      // Verificaciones de Causa Raíz A + B:
      expect(settingsHits, 2,
          reason: 'Superó el HTTP 500 inicial en /settings y obtuvo license_key');
      expect(versionCheckHits, 2,
          reason: 'Superó el HTTP 500 inicial en /version-check');
      expect(sentOtaTokens, everyElement(equals(expectedToken)),
          reason:
              'Todas las consultas a check-update enviaron X-Ota-Token derivado localmente');
      expect(checkedChannels, containsAllInOrder(['backend:stable', 'backend:beta']),
          reason:
              'Al recibir update_available:false en stable, ejecutó fallback automático a beta');
      expect(result.hasLocalServerSplitBrain, isTrue);
      expect(result.backendUpdate, isNotNull);
      expect(result.backendUpdate!.version, '2.2.4');
      expect(result.backendUpdate!.canAutoUpdate, isTrue);
      expect(result.backendUpdate!.useLightweightAppPackage, isFalse,
          reason:
              'Contra Backend 1.8.5 sin vendor_hash descarga el ZIP completo con vendor/');
      expect(
        result.backendUpdate!.effectiveDownloadUrl,
        'https://r2.caja4u.com/update_backend_v2.2.4.zip',
      );
      expect(result.channel, 'beta');

      final prefsAfter = await SharedPreferences.getInstance();
      expect(prefsAfter.getString('license_ota_token'), expectedToken);
      expect(prefsAfter.getString('update_channel'), 'beta');
      expect(UpdateService.isLocalBackendKnownPreV2(), isTrue);

      // Verificar que BusinessSettingsModel marca isLegacyBackendWithoutOtaToken = true
      // para frenar sincronizaciones automáticas en vano contra POST /api/settings/license/sync
      final parsedLegacySettings = BusinessSettingsModel.fromJson({
        'license_key': rawKey185,
        'app_plan': 'pro',
        'last_license_check': '2026-01-01T00:00:00Z',
      });
      expect(parsedLegacySettings.isLegacyBackendWithoutOtaToken, isTrue);
      expect(parsedLegacySettings.licenseOtaToken, expectedToken);
    });
  });
}
