import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend_desktop/core/config/business_vertical_profile.dart';
import 'package:frontend_desktop/core/presentation/widgets/demo_environment_widgets.dart';
import 'package:frontend_desktop/core/services/license_heartbeat_service.dart';
import 'package:frontend_desktop/features/settings/data/models/business_settings_model.dart';
import 'package:frontend_desktop/features/settings/domain/entities/business_settings.dart';
import 'package:frontend_desktop/features/settings/domain/repositories/settings_repository.dart';
import 'package:frontend_desktop/features/settings/domain/usecases/get_settings_usecase.dart';
import 'package:frontend_desktop/features/settings/domain/usecases/update_settings_usecase.dart';
import 'package:frontend_desktop/features/settings/presentation/providers/settings_provider.dart';

class _FakeSettingsRepository extends Fake implements SettingsRepository {
  Map<String, dynamic> statusResponse = {
    'success': true,
    'demo_mode_active': true,
    'is_trial': true,
    'is_fresh_empty_store': false,
    'demo_onboarding_dismissed': true,
    'has_fiscal_block': false,
    'counts': {
      'products': 10,
      'sales': 18,
      'customers': 4,
      'suppliers': 3,
      'quotes': 2,
      'user_added_products_after_seed': 2,
    },
  };

  Map<String, dynamic> seedResponse = {
    'success': true,
    'message': 'Entorno de exploración cargado con datos de ejemplo.',
    'status': {
      'demo_mode_active': true,
      'is_trial': true,
      'is_fresh_empty_store': false,
      'demo_onboarding_dismissed': true,
    },
  };

  Map<String, dynamic> dismissResponse = {
    'success': true,
    'status': {
      'demo_mode_active': false,
      'is_trial': true,
      'is_fresh_empty_store': true,
      'demo_onboarding_dismissed': true,
    },
  };

  Map<String, dynamic> resetResponse = {
    'success': true,
    'message': 'Datos de ejemplo eliminados.',
    'status': {
      'demo_mode_active': false,
      'is_trial': true,
      'is_fresh_empty_store': true,
      'demo_onboarding_dismissed': true,
    },
  };

  Map<String, dynamic> prepareCleanTrialResponse = {
    'success': true,
    'message': 'Entorno de prueba reiniciado con respaldo automático.',
    'status': {
      'demo_mode_active': false,
      'is_trial': true,
      'is_fresh_empty_store': true,
      'demo_onboarding_dismissed': false,
    },
  };

  int seedCalls = 0;
  int dismissCalls = 0;
  int resetCalls = 0;
  int prepareCleanTrialCalls = 0;
  String? lastPin;
  String? lastConfirm;

  BusinessSettings currentSettings = const BusinessSettings(
    companyName: 'Comercio Demo',
    isTrial: true,
    demoModeActive: false,
    isFreshEmptyStore: true,
    businessType: 'hardware_store',
  );

  @override
  Future<BusinessSettings> getSettings() async => currentSettings;

  @override
  Future<Map<String, dynamic>> fetchDemoStatus() async => statusResponse;

  @override
  Future<Map<String, dynamic>> seedDemoEnvironment() async {
    seedCalls++;
    currentSettings = currentSettings.copyWith(
      demoModeActive: true,
      isFreshEmptyStore: false,
      demoOnboardingDismissed: true,
    );
    return seedResponse;
  }

  @override
  Future<Map<String, dynamic>> dismissDemoOnboarding() async {
    dismissCalls++;
    currentSettings = currentSettings.copyWith(demoOnboardingDismissed: true);
    return dismissResponse;
  }

  @override
  Future<Map<String, dynamic>> resetDemoEnvironment({
    required String adminPin,
    required String confirmationText,
  }) async {
    resetCalls++;
    lastPin = adminPin;
    lastConfirm = confirmationText;
    if (resetResponse['success'] == true) {
      currentSettings = currentSettings.copyWith(
        demoModeActive: false,
        demoOnboardingDismissed: true,
        isFreshEmptyStore: true,
      );
    }
    return resetResponse;
  }

  @override
  Future<Map<String, dynamic>> prepareCleanTrialEnvironment({
    required String adminPin,
    required String confirmationText,
  }) async {
    prepareCleanTrialCalls++;
    lastPin = adminPin;
    lastConfirm = confirmationText;
    if (prepareCleanTrialResponse['success'] == true) {
      currentSettings = currentSettings.copyWith(
        demoModeActive: false,
        demoOnboardingDismissed: false,
        isFreshEmptyStore: true,
      );
    }
    return prepareCleanTrialResponse;
  }

  @override
  Future<BusinessSettings> updateSettings(Map<String, dynamic> data) async =>
      currentSettings;
}

SettingsProvider _buildProvider(_FakeSettingsRepository repo) {
  return SettingsProvider(
    getSettingsUseCase: GetSettingsUseCase(repo),
    updateSettingsUseCase: UpdateSettingsUseCase(repo),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async => null);
  });

  tearDown(() {
    LicenseHeartbeatService().stop();
  });

  test('BusinessSettingsModel.fromJson parses demo flags cleanly', () {
    final modelTrue = BusinessSettingsModel.fromJson({
      'store_name': 'Ferreteria Norte',
      'demo_mode_active': '1',
      'demo_onboarding_dismissed': '1',
      'is_fresh_empty_store': false,
      'demo_seeded_at': '2026-11-25T14:30:00-03:00',
    });

    expect(modelTrue.demoModeActive, isTrue);
    expect(modelTrue.demoOnboardingDismissed, isTrue);
    expect(modelTrue.isFreshEmptyStore, isFalse);
    expect(modelTrue.demoSeededAt, '2026-11-25T14:30:00-03:00');

    final modelBool = BusinessSettingsModel.fromJson({
      'store_name': 'Kiosco Sur',
      'demo_mode_active': false,
      'demo_onboarding_dismissed': '0',
      'is_fresh_empty_store': true,
    });

    expect(modelBool.demoModeActive, isFalse);
    expect(modelBool.demoOnboardingDismissed, isFalse);
    expect(modelBool.isFreshEmptyStore, isTrue);
    expect(modelBool.demoSeededAt, isNull);
  });

  testWidgets('DemoModeBanner adapts admin vs cashier copy without overflow at 1024px',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              DemoModeBanner(isAdmin: true),
              Expanded(child: SizedBox()),
            ],
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('demo_banner_reset_btn')), findsOneWidget);
    expect(find.textContaining('MODO EXPLORACIÓN'), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              DemoModeBanner(isAdmin: false),
              Expanded(child: SizedBox()),
            ],
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('demo_banner_reset_btn')), findsNothing);
    expect(find.textContaining('pedile a un Administrador'), findsOneWidget);
  });

  testWidgets('DemoOnboardingDialog shows vertical and triggers seed or clean start',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final repo = _FakeSettingsRepository();
    final provider = _buildProvider(repo);
    final profile = BusinessVerticalProfile.fromType(
      BusinessVerticalProfile.hardwareStore,
    );

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: provider,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  key: const Key('open_onboarding_test_btn'),
                  onPressed: () => DemoOnboardingDialog.show(
                    ctx,
                    verticalProfile: profile,
                  ),
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('open_onboarding_test_btn')));
    await tester.pumpAndSettle();

    expect(find.textContaining(profile.displayLabel), findsOneWidget);
    expect(find.byKey(const Key('demo_onboarding_seed_btn')), findsOneWidget);
    expect(find.byKey(const Key('demo_onboarding_clean_btn')), findsOneWidget);

    await tester.tap(find.byKey(const Key('demo_onboarding_seed_btn')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(repo.seedCalls, 1);

    await tester.tap(find.byKey(const Key('open_onboarding_test_btn')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('demo_onboarding_clean_btn')));
    await tester.pumpAndSettle();
    expect(repo.dismissCalls, 1);
    LicenseHeartbeatService().stop();
  });

  testWidgets('DemoResetConfirmDialog validates LIMPIAR + PIN and shows backend error',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final repo = _FakeSettingsRepository();
    repo.resetResponse = {
      'success': false,
      'message': 'El PIN de administrador ingresado es incorrecto.',
      'error_code': 'INVALID_ADMIN_PIN',
    };
    final provider = _buildProvider(repo);

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: provider,
        child: const MaterialApp(
          home: Scaffold(
            body: DemoResetConfirmDialog(navigateHomeOnSuccess: false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // User-added products warning shown from fetched counts
    expect(find.textContaining('2 producto(s) propio(s)'), findsOneWidget);

    final submitBtn = find.byKey(const Key('demo_reset_submit_btn'));
    expect(tester.widget<ElevatedButton>(submitBtn).onPressed, isNull);

    await tester.enterText(
      find.byKey(const Key('demo_reset_confirm_text_field')),
      'LIMPIAR',
    );
    await tester.enterText(
      find.byKey(const Key('demo_reset_pin_field')),
      '0000',
    );
    await tester.pump();

    expect(tester.widget<ElevatedButton>(submitBtn).onPressed, isNotNull);

    await tester.tap(submitBtn);
    await tester.pumpAndSettle();

    expect(repo.resetCalls, 1);
    expect(repo.lastPin, '0000');
    expect(repo.lastConfirm, 'LIMPIAR');
    expect(
      find.text('El PIN de administrador ingresado es incorrecto.'),
      findsOneWidget,
    );
  });

  testWidgets(
      'DemoOnboardingDialog displays dynamic 30 días calendar count when licenseExpiresAt is 30 days ahead',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final now = DateTime.now();
    final repo = _FakeSettingsRepository();
    repo.currentSettings = repo.currentSettings.copyWith(
      licenseExpiresAt: DateTime(now.year, now.month, now.day + 30, 12),
    );
    final provider = _buildProvider(repo);
    await provider.loadSettings();

    final profile = BusinessVerticalProfile.fromType(
      BusinessVerticalProfile.hardwareStore,
    );

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: provider,
        child: MaterialApp(
          home: Scaffold(
            body: DemoOnboardingDialog(verticalProfile: profile),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('30 días'), findsOneWidget);
    expect(find.textContaining('15 días'), findsNothing);
    LicenseHeartbeatService().stop();
  });

  testWidgets(
      'DemoPrepareCleanTrialDialog displays real counts and requires REINICIAR PRUEBA + PIN',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final repo = _FakeSettingsRepository();
    final provider = _buildProvider(repo);

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: provider,
        child: const MaterialApp(
          home: Scaffold(
            body: DemoPrepareCleanTrialDialog(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Real counts summary shown
    expect(find.textContaining('Productos activos (10)'), findsOneWidget);
    expect(find.textContaining('Ventas, turnos y movimientos (18)'), findsOneWidget);

    final submitBtn = find.byKey(const Key('prepare_clean_trial_submit_btn'));
    expect(tester.widget<ElevatedButton>(submitBtn).onPressed, isNull);

    // Entering LIMPIAR must NOT enable submit button
    await tester.enterText(
      find.byKey(const Key('prepare_clean_trial_confirm_field')),
      'LIMPIAR',
    );
    await tester.enterText(
      find.byKey(const Key('prepare_clean_trial_pin_field')),
      '1234',
    );
    await tester.pump();
    expect(tester.widget<ElevatedButton>(submitBtn).onPressed, isNull);

    // Entering REINICIAR PRUEBA enables submit button
    await tester.enterText(
      find.byKey(const Key('prepare_clean_trial_confirm_field')),
      'REINICIAR PRUEBA',
    );
    await tester.pump();
    expect(tester.widget<ElevatedButton>(submitBtn).onPressed, isNotNull);

    await tester.tap(submitBtn);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(repo.prepareCleanTrialCalls, 1);
    expect(repo.lastPin, '1234');
    expect(repo.lastConfirm, 'REINICIAR PRUEBA');
    LicenseHeartbeatService().stop();
  });

  testWidgets(
      'Regression: DemoModeBanner LIMPIAR replaces stack to /home (Apertura de Caja) without black screen / empty Navigator',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final navKey = GlobalKey<NavigatorState>();
    final repo = _FakeSettingsRepository();
    repo.currentSettings = repo.currentSettings.copyWith(
      demoModeActive: true,
      isFreshEmptyStore: false,
    );
    final provider = _buildProvider(repo);
    await provider.loadSettings();

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: provider,
        child: MaterialApp(
          navigatorKey: navKey,
          builder: (context, child) {
            final settingsProv = context.watch<SettingsProvider>();
            if (!settingsProv.safeIsDemoModeActive) return child!;
            return Column(
              children: [
                DemoModeBanner(
                  isAdmin: true,
                  navigatorKey: navKey,
                ),
                Expanded(child: child!),
              ],
            );
          },
          initialRoute: '/pos',
          routes: {
            '/pos': (_) => const Scaffold(
                  key: Key('fake_pos_screen'),
                  body: Center(child: Text('Pantalla POS con Turno Demo')),
                ),
            '/home': (_) => const Scaffold(
                  key: Key('fake_open_shift_home_screen'),
                  body: Center(child: Text('Apertura de Caja Real')),
                ),
            '/settings': (ctx) => Scaffold(
                  key: const Key('fake_settings_screen'),
                  body: Center(
                    child: ElevatedButton(
                      key: const Key('settings_reset_trigger'),
                      onPressed: () => DemoResetConfirmDialog.show(
                        ctx,
                        navigatorKey: navKey,
                      ),
                      child: const Text('Limpiar desde Ajustes'),
                    ),
                  ),
                ),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('fake_pos_screen')), findsOneWidget);
    expect(find.byKey(const Key('demo_banner_reset_btn')), findsOneWidget);

    // 1. Tocar "Limpiar datos y empezar en limpio" desde el banner superior
    await tester.tap(find.byKey(const Key('demo_banner_reset_btn')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('demo_reset_confirm_text_field')),
      'LIMPIAR',
    );
    await tester.enterText(
      find.byKey(const Key('demo_reset_pin_field')),
      '1234',
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('demo_reset_submit_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // El toast flotante se muestra sobre la nueva pantalla `/home`
    expect(find.text('Datos de ejemplo eliminados.'), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    // Debe aterrizar exactamente en `/home` (Apertura de Caja), sin vaciar el Navigator ni dejar pantalla negra
    expect(repo.resetCalls, 1);
    expect(find.byKey(const Key('fake_open_shift_home_screen')), findsOneWidget);
    expect(find.text('Apertura de Caja Real'), findsOneWidget);
    expect(find.byType(DemoResetConfirmDialog), findsNothing);
    expect(navKey.currentState!.canPop(), isFalse);

    // 2. Verificar también limpieza disparada desde `/settings` sobre `/pos`
    repo.currentSettings = repo.currentSettings.copyWith(demoModeActive: true);
    await provider.loadSettings();
    navKey.currentState!.pushReplacementNamed('/pos');
    await tester.pumpAndSettle();
    navKey.currentState!.pushNamed('/settings');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('fake_settings_screen')), findsOneWidget);
    await tester.tap(find.byKey(const Key('settings_reset_trigger')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('demo_reset_confirm_text_field')),
      'LIMPIAR',
    );
    await tester.enterText(
      find.byKey(const Key('demo_reset_pin_field')),
      '9999',
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('demo_reset_submit_btn')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(repo.resetCalls, 2);
    expect(find.byKey(const Key('fake_open_shift_home_screen')), findsOneWidget);
    expect(navKey.currentState!.canPop(), isFalse);
    LicenseHeartbeatService().stop();
  });

  testWidgets(
      'Regression: DemoOnboardingDialog X / Omitir closes instantly with ZERO spinner on Explorar, blocks duplicate stacking, and navigates cleanly on seed',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final navKey = GlobalKey<NavigatorState>();
    final repo = _FakeSettingsRepository();
    repo.currentSettings = repo.currentSettings.copyWith(
      isTrial: true,
      isFreshEmptyStore: true,
      demoOnboardingDismissed: true,
      demoModeActive: false,
    );
    final provider = _buildProvider(repo);
    await provider.loadSettings();
    final profile = BusinessVerticalProfile.fromType(
      BusinessVerticalProfile.tech,
    );

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: provider,
        child: MaterialApp(
          navigatorKey: navKey,
          initialRoute: '/settings',
          routes: {
            '/home': (_) => const Scaffold(
                  key: Key('fake_pos_after_seed'),
                  body: Center(child: Text('POS Demo Activo')),
                ),
            '/settings': (ctx) => Scaffold(
                  key: const Key('fake_settings_sub'),
                  body: Center(
                    child: ElevatedButton(
                      key: const Key('ver_opciones_inicio_btn'),
                      onPressed: () {
                        // Disparar dos veces seguidas para verificar el candado anti-duplicado
                        DemoOnboardingDialog.show(
                          ctx,
                          verticalProfile: profile,
                          navigatorKey: navKey,
                          navigateHomeOnSeed: true,
                        );
                        DemoOnboardingDialog.show(
                          ctx,
                          verticalProfile: profile,
                          navigatorKey: navKey,
                          navigateHomeOnSeed: true,
                        );
                      },
                      child: const Text('Ver opciones de inicio'),
                    ),
                  ),
                ),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Abrir desde "Ver opciones de inicio" (incluso invocado 2 veces en simultáneo -> 1 solo modal)
    await tester.tap(find.byKey(const Key('ver_opciones_inicio_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(DemoOnboardingDialog), findsOneWidget);

    // 2. Tocar "Omitir por ahora": debe cerrar sin mostrar spinner en "Explorar con datos de ejemplo" ni disparar red redundante
    await tester.tap(find.byKey(const Key('demo_onboarding_skip_btn')));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const Key('demo_onboarding_seed_btn')),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsNothing,
    );
    await tester.pumpAndSettle();
    expect(find.byType(DemoOnboardingDialog), findsNothing);
    expect(repo.dismissCalls, 0);

    // 3. Reabrir y tocar la X del encabezado: cierre limpio en 1 clic (prueba que no quedó un 2° modal debajo)
    await tester.tap(find.byKey(const Key('ver_opciones_inicio_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(DemoOnboardingDialog), findsOneWidget);

    await tester.tap(find.byTooltip('Cerrar (Esc)'));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const Key('demo_onboarding_seed_btn')),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsNothing,
    );
    await tester.pumpAndSettle();
    expect(find.byType(DemoOnboardingDialog), findsNothing);

    // 4. Reabrir y elegir "Explorar con datos de ejemplo" con navigateHomeOnSeed=true: aterriza en /home sin trabarse
    await tester.tap(find.byKey(const Key('ver_opciones_inicio_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('demo_onboarding_seed_btn')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(repo.seedCalls, 1);
    expect(find.byType(DemoOnboardingDialog), findsNothing);
    expect(find.byKey(const Key('fake_pos_after_seed')), findsOneWidget);
    expect(navKey.currentState!.canPop(), isFalse);
    LicenseHeartbeatService().stop();
  });
}
