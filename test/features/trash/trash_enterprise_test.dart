import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:frontend_desktop/core/network/api_client.dart';
import 'package:frontend_desktop/core/providers/local_terminal_provider.dart';
import 'package:frontend_desktop/features/auth/presentation/providers/auth_provider.dart';
import 'package:frontend_desktop/features/catalog/presentation/providers/catalog_provider.dart';
import 'package:frontend_desktop/features/reports/presentation/providers/inventory_alerts_provider.dart';
import 'package:frontend_desktop/features/reports/presentation/providers/reports_provider.dart';
import 'package:frontend_desktop/features/settings/domain/entities/business_settings.dart';
import 'package:frontend_desktop/features/settings/presentation/providers/settings_provider.dart';
import 'package:frontend_desktop/features/suppliers/providers/supplier_provider.dart';
import 'package:frontend_desktop/features/trash/presentation/screens/trash_screen.dart';
import 'package:frontend_desktop/features/trash/providers/trash_provider.dart';

class _FakeSettingsProvider extends ChangeNotifier implements SettingsProvider {
  @override
  BusinessSettings? get settings => const BusinessSettings(companyName: 'Caja4U Test');
  @override
  bool get isLoading => false;
  @override
  String? get errorMessage => null;
  @override
  String get currentPlan => 'premium';
  @override
  FeatureFlags get features => const FeatureFlags(fastPos: true);
  @override
  bool hasFeature(String featureName) => true;
  @override
  bool get isLicenseActive => true;
  @override
  List<String> get allowedAddons => const [];
  @override
  int get assignedRegisterId => 1;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLocalTerminalProvider extends ChangeNotifier
    implements LocalTerminalProvider {
  @override
  bool get autoOpenCashDrawer => false;
  @override
  String get printerFormat => 'thermal_80';
  @override
  String get printerConnection => 'none';
  @override
  String get pdfPaperSize => 'a4';
  @override
  String get scaleComPort => '';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthProvider extends ChangeNotifier implements AuthProvider {
  @override
  Map<String, dynamic>? get currentUser =>
      const {'id': 1, 'name': 'Admin Test', 'role': 'admin'};
  @override
  bool get isAdmin => true;
  @override
  bool hasPermission(String permission) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyInventoryAlertsProvider extends ChangeNotifier
    implements InventoryAlertsProvider {
  int fetchAlertsCalls = 0;

  @override
  List<dynamic> get alerts => const [];
  @override
  int get totalAlertsCount => 0;
  @override
  List<dynamic> get reactiveAlerts => const [];
  @override
  List<dynamic> get predictiveCriticalAlerts => const [];

  @override
  Future<void> fetchAlerts({int threshold = 3}) async {
    fetchAlertsCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyCatalogProvider extends ChangeNotifier implements CatalogProvider {
  int loadProductsCalls = 0;
  int loadMetadataCalls = 0;
  int loadBrandsCalls = 0;
  int loadRubrosCalls = 0;

  @override
  Future<void> loadProducts({
    int page = 1,
    int? perPage,
    String? search,
    String? sortBy,
    String? sortDirection,
  }) async {
    loadProductsCalls++;
  }

  @override
  Future<void> loadMetadata({bool force = false}) async {
    loadMetadataCalls++;
  }

  @override
  Future<void> loadBrands() async {
    loadBrandsCalls++;
  }

  @override
  Future<void> loadRubros() async {
    loadRubrosCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpySupplierProvider extends ChangeNotifier implements SupplierProvider {
  int fetchSuppliersCalls = 0;

  @override
  Future<void> fetchSuppliers({String? search}) async {
    fetchSuppliersCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyReportsProvider extends ChangeNotifier implements ReportsProvider {
  int clearCachedDataCalls = 0;

  @override
  void clearCachedData() {
    clearCachedDataCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const baseUrl = 'http://localhost:8080/api';

  Map<String, dynamic> buildSummaryPayload() => {
        'counts': {
          'products': 3,
          'categories': 1,
          'brands': 0,
          'rubros': 1,
          'offers': 2,
          'quotes': 1,
          'customers': 1,
          'suppliers': 0,
          'supplier_invoices': 1,
          'cash_movements': 2,
          'expense_categories': 0,
          'cash_registers': 0,
          'payment_methods': 0,
          'users': 1,
        },
        'total': 13,
        'restorable_total': 11,
      };

  Map<String, dynamic> buildProductsPagePayload() => {
        'current_page': 1,
        'last_page': 2,
        'per_page': 2,
        'total': 3,
        'data': [
          {
            'id': 101,
            'name': 'Taladro Percutor 750W',
            'barcode': '7790001000200',
            'internal_code': 'TAL01',
            'selling_price': '125000.00',
            'stock': '4.000',
            'deleted_at': '2026-11-26T14:30:00.000000Z',
            'deleted_by': {'id': 1, 'name': 'Admin'},
            'can_restore': true,
            'can_force_delete': false,
            'protection_reason': 'Tiene movimientos registrados en el Kardex de stock.',
          },
          {
            'id': 102,
            'name': 'Mecha Copa 32mm',
            'barcode': null,
            'internal_code': 'MEC32',
            'selling_price': '8500.00',
            'stock': '0.000',
            'deleted_at': '2026-11-26T15:00:00.000000Z',
            'deleted_by': {'id': 1, 'name': 'Admin'},
            'can_restore': true,
            'can_force_delete': true,
            'protection_reason': null,
          },
        ],
      };

  group('TrashProvider — Protocolo Masivo, Paginación y No Doble PIN', () {
    test('Carga summary de 14 módulos, paginación real y evita doble AdminPinDialog ante 403 con admin_pin en body', () async {
      int pinModalPrompts = 0;

      final mockHttp = MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/trash/summary')) {
          return http.Response(json.encode(buildSummaryPayload()), 200);
        }
        if (path.endsWith('/trash/products') && request.method == 'GET') {
          return http.Response(json.encode(buildProductsPagePayload()), 200);
        }
        if (path.endsWith('/trash/products/bulk-force-delete') &&
            request.method == 'POST') {
          final body = json.decode(request.body) as Map<String, dynamic>;
          if (body['admin_pin'] == '0000') {
            return http.Response(
              json.encode({
                'message': 'El PIN de administrador ingresado es incorrecto.',
                'error_code': 'INVALID_ADMIN_PIN',
              }),
              403,
            );
          }
          return http.Response(
            json.encode({
              'processed_count': 1,
              'skipped_count': 1,
              'skipped_details': [
                {
                  'id': 101,
                  'model': 'products',
                  'title': 'Taladro Percutor 750W',
                  'reason': 'Tiene movimientos registrados en el Kardex de stock.',
                }
              ],
              'message': 'Se eliminó definitivamente 1 elemento. Se conservaron 1 por historial.',
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final apiClient = ApiClient(mockHttp)
        ..sessionToken = 'tok_test'
        ..onPermissionDenied = (_) async {
          pinModalPrompts++;
          return '9999';
        };

      final provider = TrashProvider(baseUrl: baseUrl, client: apiClient);
      await provider.fetchTrash('products');

      expect(provider.totalTrashed, 13);
      expect(provider.restorableTotal, 11);
      expect(provider.totalItems, 3);
      expect(provider.lastPage, 2);
      expect(provider.items.length, 2);
      expect(provider.items.first.canForceDelete, isFalse);
      expect(provider.items.first.deletedByName, 'Admin');

      // Selección de página + extensión a toda la categoría
      provider.toggleSelectPage();
      expect(provider.isAllPageSelected, isTrue);
      expect(provider.effectiveSelectedCount, 2);

      provider.enableSelectAllInCategory();
      expect(provider.effectiveSelectedCount, 3);

      provider.clearSelection();
      provider.toggleItemSelection(101);
      provider.toggleItemSelection(102);

      // PIN incorrecto: ApiClient detecta admin_pin en body y NO abre segundo AdminPinDialog
      await expectLater(
        () => provider.bulkForceDeleteSelected(adminPin: '0000'),
        throwsException,
      );
      expect(pinModalPrompts, 0);

      // PIN correcto: éxito parcial procesado limpiamente
      final res = await provider.bulkForceDeleteSelected(adminPin: '1234');
      expect(res.processedCount, 1);
      expect(res.skippedCount, 1);
      expect(res.skippedDetails.first.title, 'Taladro Percutor 750W');
      expect(pinModalPrompts, 0);
    });

    test('Degrada con mensaje amigable en Caja Secundaria LAN si el Servidor Principal aún está en v1.8.5 (404)', () async {
      final mockHttp = MockClient((request) async {
        if (request.url.path.endsWith('/trash/summary')) {
          return http.Response('{"message":"Modelo no soportado"}', 404);
        }
        if (request.url.path.endsWith('/trash/categories')) {
          return http.Response('{"message":"Modelo no soportado"}', 404);
        }
        if (request.url.path.endsWith('/trash/restore-all')) {
          return http.Response(
            '{"message":"The route api/trash/restore-all could not be found."}',
            404,
          );
        }
        return http.Response('{}', 404);
      });

      final apiClient = ApiClient(mockHttp)..sessionToken = 'tok_legacy_lan';
      final provider = TrashProvider(baseUrl: baseUrl, client: apiClient);

      await provider.fetchTrash('categories');

      expect(provider.items, isEmpty);
      expect(provider.totalItems, 0);
      expect(
        provider.errorMessage,
        contains('actualización del Servidor Principal a v2.2.1'),
      );

      await expectLater(
        () => provider.restoreAll(),
        throwsA(
          predicate(
            (e) => e
                .toString()
                .contains('actualización del Servidor Principal a v2.2.1'),
          ),
        ),
      );
    });
  });

  group('TrashScreen — UI Responsiva, Selección Múltiple y Sincronización de Providers', () {
    testWidgets('Renderiza insignia Protegido por historial, ejecuta restauración masiva con reporte parcial y refresca providers', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final spyCatalog = _SpyCatalogProvider();
      final spySuppliers = _SpySupplierProvider();
      final spyAlerts = _SpyInventoryAlertsProvider();
      final spyReports = _SpyReportsProvider();

      final mockHttp = MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/trash/summary')) {
          return http.Response(json.encode(buildSummaryPayload()), 200);
        }
        if (path.endsWith('/trash/products') && request.method == 'GET') {
          return http.Response(json.encode(buildProductsPagePayload()), 200);
        }
        if (path.endsWith('/trash/products/bulk-restore') &&
            request.method == 'POST') {
          return http.Response(
            json.encode({
              'processed_count': 1,
              'skipped_count': 1,
              'skipped_details': [
                {
                  'id': 101,
                  'model': 'products',
                  'title': 'Taladro Percutor 750W',
                  'reason': 'Su código de barras ya está asignado a otro producto activo.',
                }
              ],
              'message': 'Se restauró 1 elemento exitosamente. Se omitieron 1 por conflicto.',
            }),
            200,
          );
        }
        if (path.endsWith('/trash/empty') && request.method == 'POST') {
          return http.Response(
            json.encode({
              'processed_count': 4,
              'skipped_count': 0,
              'skipped_details': [],
              'by_model': {'offers': 2, 'quotes': 1, 'products': 1},
              'message': 'Se eliminaron definitivamente 4 elementos exitosamente.',
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final apiClient = ApiClient(mockHttp)..sessionToken = 'tok_ui_test';
      final trashProvider = TrashProvider(baseUrl: baseUrl, client: apiClient);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(
                value: _FakeSettingsProvider()),
            ChangeNotifierProvider<LocalTerminalProvider>.value(
                value: _FakeLocalTerminalProvider()),
            ChangeNotifierProvider<AuthProvider>.value(
                value: _FakeAuthProvider()),
            ChangeNotifierProvider<InventoryAlertsProvider>.value(
                value: spyAlerts),
            ChangeNotifierProvider<CatalogProvider>.value(value: spyCatalog),
            ChangeNotifierProvider<SupplierProvider>.value(value: spySuppliers),
            ChangeNotifierProvider<ReportsProvider>.value(value: spyReports),
            ChangeNotifierProvider<TrashProvider>.value(value: trashProvider),
          ],
          child: const MaterialApp(
            home: TrashScreen(),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verifica pestañas nuevas (haciendo scroll en el panel lateral para el ítem 14) y badge de protección contable
      expect(find.text('Categorías'), findsOneWidget);
      expect(find.text('Marcas'), findsOneWidget);
      expect(find.text('Ofertas y Promos'), findsOneWidget);
      expect(find.text('Presupuestos'), findsOneWidget);
      expect(find.text('Protegido por historial'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Empleados'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Empleados'), findsOneWidget);

      // Seleccionar toda la página (2 productos)
      await tester.tap(find.byKey(const Key('trash_select_page_checkbox')));
      await tester.pumpAndSettle();

      expect(find.text('2 elemento(s) seleccionado(s)'), findsOneWidget);

      // Restaurar seleccionados -> Confirmar -> Verifica modal de omitidos + refresco de providers
      await tester.tap(find.byKey(const Key('trash_bulk_restore_btn')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('trash_confirm_restore_btn')));
      await tester.pumpAndSettle();

      expect(find.text('Resumen de Restauración en Lote'), findsOneWidget);
      expect(
        find.text('Su código de barras ya está asignado a otro producto activo.'),
        findsOneWidget,
      );
      expect(spyCatalog.loadProductsCalls, greaterThanOrEqualTo(1));
      expect(spyCatalog.loadMetadataCalls, greaterThanOrEqualTo(1));
      expect(spyCatalog.loadBrandsCalls, greaterThanOrEqualTo(1));
      expect(spyCatalog.loadRubrosCalls, greaterThanOrEqualTo(1));
      expect(spySuppliers.fetchSuppliersCalls, greaterThanOrEqualTo(1));
      expect(spyAlerts.fetchAlertsCalls, greaterThanOrEqualTo(1));
      expect(spyReports.clearCachedDataCalls, greaterThanOrEqualTo(1));

      await tester.tap(find.text('Entendido'));
      await tester.pumpAndSettle();

      // Vaciar toda la papelera -> exige PIN de Administrador
      await tester.tap(find.byKey(const Key('trash_global_empty_btn')));
      await tester.pumpAndSettle();

      final confirmBtn = tester.widget<FilledButton>(
        find.byKey(const Key('trash_destructive_confirm_btn')),
      );
      expect(confirmBtn.onPressed, isNull);

      await tester.enterText(
        find.byKey(const Key('trash_destructive_pin_field')),
        '1234',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('trash_destructive_confirm_btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('trash_destructive_pin_field')), findsNothing);
    });
  });
}
