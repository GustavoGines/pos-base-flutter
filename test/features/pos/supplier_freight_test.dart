import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend_desktop/features/catalog/domain/entities/product.dart';
import 'package:frontend_desktop/features/catalog/presentation/widgets/catalog_freight_helper_panel.dart';
import 'package:frontend_desktop/features/pos/domain/entities/cart_item.dart';
import 'package:frontend_desktop/features/pos/domain/repositories/pos_repository.dart';
import 'package:frontend_desktop/features/pos/domain/services/supplier_freight_calculator.dart';
import 'package:frontend_desktop/features/pos/domain/usecases/process_sale_usecase.dart';
import 'package:frontend_desktop/features/pos/domain/usecases/search_products_usecase.dart';
import 'package:frontend_desktop/features/pos/presentation/providers/pos_provider.dart';
import 'package:frontend_desktop/features/pos/presentation/widgets/pos_rename_cart_item_dialog.dart';

class _FakePosRepo implements PosRepository {
  @override
  Future<List<Map<String, dynamic>>> fetchPaymentMethods() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  Product buildProduct({
    int id = 10,
    String name = 'Taladro Percutor 750W',
    double costPrice = 10000.0,
    double sellingPrice = 14000.0,
    bool isService = false,
  }) {
    return Product(
      id: id,
      name: name,
      internalCode: 'P-$id',
      barcode: '7790000000$id',
      costPrice: costPrice,
      sellingPrice: sellingPrice,
      stock: 25,
      active: true,
      isSoldByWeight: false,
      isService: isService,
    );
  }

  group('SupplierFreightCalculator - Cálculos por línea y prorrateo global', () {
    test('Modo absorb (por defecto): sube el costo con flete y mantiene el precio de venta intacto', () {
      final res = SupplierFreightCalculator.calculateLineFreight(
        baseUnitCost: 10000.0,
        anchorSellingPrice: 14000.0,
        quantity: 2.0,
        inputMode: SupplierFreightInputMode.perUnit,
        rawInputValue: 1500.0,
        priceImpact: SupplierFreightPriceImpact.absorb,
      );

      expect(res.unitFreight, 1500.0);
      expect(res.totalLineFreight, 3000.0);
      expect(res.effectiveUnitCost, 11500.0);
      expect(res.effectiveUnitPrice, 14000.0);
      expect(res.effectiveLineSubtotal, 28000.0);
      expect(res.exactManualSubtotal, isNull);
      expect(res.resultingMarginPct, closeTo(21.7391, 0.01));
    });

    test('Modo totalBatch + passThroughExact en 3 unidades cierra al peso exacto sin perder \$0,01', () {
      final res = SupplierFreightCalculator.calculateLineFreight(
        baseUnitCost: 10000.0,
        anchorSellingPrice: 14000.0,
        quantity: 3.0,
        inputMode: SupplierFreightInputMode.totalBatch,
        rawInputValue: 1000.0, // 1000 / 3 = 333.33 -> 3 * 14333.33 = 42999.99 vs exacto 43000.00
        priceImpact: SupplierFreightPriceImpact.passThroughExact,
      );

      expect(res.unitFreight, 333.33);
      expect(res.effectiveUnitCost, 10333.33);
      expect(res.effectiveUnitPrice, 14333.33);
      expect(res.effectiveLineSubtotal, 43000.0);
      expect(res.exactManualSubtotal, 43000.0);
    });

    test('Modo percentOfCost + keepMargin conserva el % de margen original sobre Costo + Flete', () {
      final res = SupplierFreightCalculator.calculateLineFreight(
        baseUnitCost: 10000.0,
        anchorSellingPrice: 14000.0, // 40% margen
        quantity: 1.0,
        inputMode: SupplierFreightInputMode.percentOfCost,
        rawInputValue: 10.0, // +10% sobre costo = +1.000 -> costo 11.000
        priceImpact: SupplierFreightPriceImpact.keepMargin,
      );

      expect(res.unitFreight, 1000.0);
      expect(res.effectiveUnitCost, 11000.0);
      expect(res.effectiveUnitPrice, 15400.0); // 11.000 * 1.40
      expect(res.resultingMarginPct, closeTo(40.0, 0.001));
    });

    test('prorateGlobalFreight pondera por costo de línea, omite servicios y cierra exacto al centavo', () {
      final allocations = SupplierFreightCalculator.prorateGlobalFreight(
        items: const [
          SupplierGlobalFreightItemInput(
            index: 0,
            quantity: 2.0,
            baseUnitCost: 5000.0, // costo línea = 10.000 (25%)
            baseLineSubtotal: 15000.0,
          ),
          SupplierGlobalFreightItemInput(
            index: 1,
            quantity: 3.0,
            baseUnitCost: 10000.0, // costo línea = 30.000 (75%)
            baseLineSubtotal: 42000.0,
          ),
          SupplierGlobalFreightItemInput(
            index: 2,
            quantity: 1.0,
            baseUnitCost: 0.0,
            baseLineSubtotal: 5000.0,
            isService: true, // debe ignorarse al existir productos físicos
          ),
        ],
        totalFreightAmount: 4000.0,
        passToCustomer: true,
      );

      expect(allocations.length, 2);
      expect(allocations[0].index, 0);
      expect(allocations[0].allocatedTotalFreight, 1000.0);
      expect(allocations[0].newUnitCost, 5500.0);
      expect(allocations[0].newLineSubtotal, 16000.0);

      expect(allocations[1].index, 1);
      expect(allocations[1].allocatedTotalFreight, 3000.0);
      expect(allocations[1].newUnitCost, 11000.0);
      expect(allocations[1].newLineSubtotal, 45000.0);
    });
  });

  group('PosProvider - Flete global de proveedor idempotente en Cobrar', () {
    test('applyCheckoutSupplierFreight es reversible, no acumula al editar y genera custom_cost_price exacto', () {
      final repo = _FakePosRepo();
      final provider = PosProvider(
        processSaleUseCase: ProcessSaleUseCase(repo),
        searchProductsUseCase: SearchProductsUseCase(repo),
        repository: repo,
      );

      final p1 = buildProduct(id: 1, costPrice: 5000.0, sellingPrice: 8000.0);
      final p2 = buildProduct(id: 2, costPrice: 15000.0, sellingPrice: 22000.0);
      provider.requestAddToCart(p1);
      provider.requestAddToCart(p2);

      expect(provider.cartSubtotal, 30000.0);

      // 1. Modo Absorber ($4.000): sube costos (25% = +1.000 y 75% = +3.000), subtotal venta sigue $30.000
      provider.applyCheckoutSupplierFreight(4000.0, passToCustomer: false);
      expect(provider.cartSubtotal, 30000.0);
      expect(provider.cart[0].effectiveCostPrice, 6000.0);
      expect(provider.cart[1].effectiveCostPrice, 18000.0);
      expect(provider.cart[0].toSalePayload()['custom_cost_price'], 6000.0);
      expect(provider.cart[1].toSalePayload()['custom_cost_price'], 18000.0);

      // 2. Cambiar monto a $2.000 y pasar a Sumar al cobro: NO acumula sobre los $4.000 previos
      provider.applyCheckoutSupplierFreight(2000.0, passToCustomer: true);
      expect(provider.cartSubtotal, 32000.0);
      expect(provider.cart[0].effectiveCostPrice, 5500.0);
      expect(provider.cart[1].effectiveCostPrice, 16500.0);

      // 3. Limpiar flete ($0): restaura precios y costos originales de catálogo sin residuos
      provider.applyCheckoutSupplierFreight(0.0, passToCustomer: false);
      expect(provider.cartSubtotal, 30000.0);
      expect(provider.cart[0].manualCostPrice, isNull);
      expect(provider.cart[1].manualCostPrice, isNull);
      expect(provider.cart[0].manualUnitPrice, isNull);
      expect(provider.cart[1].manualUnitPrice, isNull);
    });

    test('Cambiar cantidad en carrito recalcula totalBatch por línea y re-prorratea flete global activo', () {
      final repo = _FakePosRepo();
      final provider = PosProvider(
        processSaleUseCase: ProcessSaleUseCase(repo),
        searchProductsUseCase: SearchProductsUseCase(repo),
        repository: repo,
      );

      final p1 = buildProduct(id: 1, costPrice: 10000.0, sellingPrice: 14000.0);
      final p2 = buildProduct(id: 2, costPrice: 10000.0, sellingPrice: 14000.0);
      provider.requestAddToCart(p1);
      provider.updateQuantity(provider.cart[0], 2.0);

      // Aplicar flete por bulto de $6.000 en 2 unidades -> +$3.000/u -> costo 13.000
      provider.updateCartItemCustomDescription(
        provider.cart[0],
        newCostPrice: 13000.0,
        supplierFreightPerUnit: 3000.0,
        supplierFreightInputMode: SupplierFreightInputMode.totalBatch,
        supplierFreightInputValue: 6000.0,
        supplierFreightPriceImpact: SupplierFreightPriceImpact.absorb,
      );
      expect(provider.cart[0].effectiveCostPrice, 13000.0);

      // Si el cajero sube la cantidad a 3 con el botón '+', el flete del bulto ($6.000) pasa a +$2.000/u -> costo 12.000
      provider.updateQuantity(provider.cart[0], 3.0);
      expect(provider.cart[0].effectiveCostPrice, 12000.0);
      expect(provider.cart[0].supplierFreightPerUnit, 2000.0);

      // Si además había un flete global en Cobrar ($1.000) y se agrega un segundo producto al carrito, re-prorratea limpio
      provider.applyCheckoutSupplierFreight(1000.0, passToCustomer: true);
      expect(provider.cartSubtotal, 43000.0); // 3 * 14.000 + 1.000
      provider.requestAddToCart(p2);
      expect(provider.cartSubtotal, 57000.0); // (3 * 14.000 + 14.000) + 1.000 exactos
    });
  });

  group('PosRenameCartItemDialog - UI Flete Proveedor (Temporal y Catálogo BD)', () {
    testWidgets(
      'Flete Proveedor por defecto mantiene Precio de Venta fijo (absorber) y permite guardar solo Costo en BD o trasladar al precio',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final product = buildProduct(costPrice: 10000.0, sellingPrice: 14000.0);
        final cartItem = CartItem(product: product, quantity: 2);
        PosRenameCartItemResult? result;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () async {
                    result = await PosRenameCartItemDialog.show(ctx, item: cartItem);
                  },
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir'));
        await tester.pumpAndSettle();

        // Abrir panel "+ Flete Proveedor"
        await tester.tap(find.byKey(const Key('rename_supplier_freight_toggle_btn')));
        await tester.pumpAndSettle();

        // Cargar $1.500 por unidad -> Costo pasa a 11.500, pero Precio Venta queda fijo en 14.000!
        await tester.enterText(
          find.byKey(const Key('rename_supplier_freight_input')),
          '1500',
        );
        await tester.pumpAndSettle();

        expect(find.widgetWithText(TextFormField, '11.500'), findsOneWidget);
        expect(find.widgetWithText(TextFormField, '14.000'), findsOneWidget);

        // Cambiar a "Sumar +$ al Precio" -> Precio Venta sube a 15.500
        final passThroughBtn = find.byKey(const Key('freight_impact_passthrough'));
        await tester.ensureVisible(passThroughBtn);
        await tester.tap(passThroughBtn);
        await tester.pumpAndSettle();
        expect(find.widgetWithText(TextFormField, '15.500'), findsOneWidget);

        // Marcar guardar en Catálogo (BD), pero elegir "Guardar solo Costo" para no subir el precio del catálogo
        final saveToggle = find.byKey(const Key('freight_save_catalog_toggle'));
        await tester.ensureVisible(saveToggle);
        await tester.tap(saveToggle);
        await tester.pumpAndSettle();
        final costOnlyChip = find.byKey(const Key('freight_db_save_cost_only_chip'));
        await tester.ensureVisible(costOnlyChip);
        await tester.tap(costOnlyChip);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Aplicar y Guardar en BD (Enter)'));
        await tester.pumpAndSettle();

        expect(result, isNotNull);
        expect(result!.newCostPrice, 11500.0);
        expect(result!.newUnitPrice, 15500.0);
        expect(result!.updateCatalogInDb, isTrue);
        expect(result!.updateCatalogCostOnly, isTrue);
        expect(result!.costPriceChanged, isTrue);
        expect(result!.sellingPriceChanged, isTrue);
      },
    );

    testWidgets(
      'Flete Proveedor temporal con Precio fijo (por defecto) envía nuevo costo solo para esta venta sin tocar BD',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final product = buildProduct(costPrice: 10000.0, sellingPrice: 14000.0);
        final cartItem = CartItem(product: product, quantity: 4);
        PosRenameCartItemResult? result;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () async {
                    result = await PosRenameCartItemDialog.show(ctx, item: cartItem);
                  },
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('rename_supplier_freight_toggle_btn')));
        await tester.pumpAndSettle();

        // Elegir "$ Total Bulto" = $6.000 para 4 unidades -> +$1.500/u -> Costo = 11.500, Precio fijo = 14.000
        await tester.tap(find.byKey(const Key('freight_mode_total_batch')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('rename_supplier_freight_input')),
          '6000',
        );
        await tester.pumpAndSettle();

        expect(find.widgetWithText(TextFormField, '11.500'), findsOneWidget);
        expect(find.widgetWithText(TextFormField, '14.000'), findsOneWidget);

        await tester.tap(find.text('Aplicar en Comprobante (Enter)'));
        await tester.pumpAndSettle();

        expect(result, isNotNull);
        expect(result!.newCostPrice, 11500.0);
        expect(result!.sellingPriceChanged, isFalse);
        expect(result!.costPriceChanged, isTrue);
        expect(result!.updateCatalogInDb, isFalse);
        expect(result!.supplierFreightPerUnit, 1500.0);
        expect(result!.supplierFreightInputMode, SupplierFreightInputMode.totalBatch);
      },
    );

    testWidgets(
      'Botón Restaurar contextual distingue Costo vs Precio vs Originales y advierte cuando Costo base es \$0',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final product = buildProduct(costPrice: 10000.0, sellingPrice: 14000.0);
        final cartItem = CartItem(product: product, quantity: 4);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () =>
                      PosRenameCartItemDialog.show(ctx, item: cartItem),
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir'));
        await tester.pumpAndSettle();

        await tester.tap(
            find.byKey(const Key('rename_supplier_freight_toggle_btn')));
        await tester.pumpAndSettle();

        // Cantidad = 4 -> etiqueta dinámica "Total entre las 4 u."
        expect(find.text('Total entre las 4 u.'), findsOneWidget);

        // Solo cambia el costo (🔒 No subir el precio) -> botón muestra "Restaurar costo ($10.000)"
        await tester.enterText(
          find.byKey(const Key('rename_supplier_freight_input')),
          '1500',
        );
        await tester.pumpAndSettle();
        expect(find.text('Restaurar costo (\$10.000)'), findsOneWidget);

        // Si sube también el precio de venta -> botón muestra "Restaurar originales"
        final passCard = find.byKey(const Key('freight_impact_passthrough'));
        await tester.ensureVisible(passCard);
        await tester.tap(passCard);
        await tester.pumpAndSettle();
        expect(find.text('Restaurar originales'), findsOneWidget);

        // Restaurar -> si solo baja el precio con chip -10%, muestra "Restaurar precio ($14.000)"
        final restoreBtn = find.byKey(const Key('rename_restore_prices_btn'));
        await tester.ensureVisible(restoreBtn);
        await tester.tap(restoreBtn);
        await tester.pumpAndSettle();
        final discChip = find.text('-10%');
        await tester.ensureVisible(discChip);
        await tester.tap(discChip);
        await tester.pumpAndSettle();
        expect(find.text('Restaurar precio (\$14.000)'), findsOneWidget);
      },
    );

    testWidgets(
      'Producto con Costo = \$0 muestra alerta en Ctrl+E y keepMargin no colapsa el Precio de Venta',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final zeroCostProd = buildProduct(costPrice: 0.0, sellingPrice: 14000.0);
        final cartItem = CartItem(product: zeroCostProd, quantity: 1);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () =>
                      PosRenameCartItemDialog.show(ctx, item: cartItem),
                  child: const Text('Abrir0'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir0'));
        await tester.pumpAndSettle();
        await tester.tap(
            find.byKey(const Key('rename_supplier_freight_toggle_btn')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('rename_supplier_freight_input')),
          '1500',
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('freight_zero_base_cost_warning')),
          findsOneWidget,
        );

        final keepCard = find.byKey(const Key('freight_impact_keep_margin'));
        await tester.ensureVisible(keepCard);
        await tester.tap(keepCard);
        await tester.pumpAndSettle();
        // Con costo base $0 y cantidad 1, keepMargin cae al recargo exacto ($15.500 en Precio Unit. y Total Línea) sin colapsar a $1.500
        expect(find.widgetWithText(TextFormField, '15.500'), findsNWidgets(2));
      },
    );
  });

  group('Blindajes de aislamiento Cobrar <-> Ctrl+E / F7 / Redondeo y CatalogFreightHelperPanel', () {
    test('Editar línea en Ctrl+E, usar F7, sincronizar catálogo o redondear total con flete global activo NO duplica costos ni precios', () {
      final repo = _FakePosRepo();
      final provider = PosProvider(
        processSaleUseCase: ProcessSaleUseCase(repo),
        searchProductsUseCase: SearchProductsUseCase(repo),
        repository: repo,
      );

      final p1 = buildProduct(id: 1, costPrice: 10000.0, sellingPrice: 15000.0);
      provider.requestAddToCart(p1);

      // 1. Cajero carga flete global $2.000 en Cobrar ("Sumarlo al total a cobrar") y sale con Esc
      provider.applyCheckoutSupplierFreight(2000.0, passToCustomer: true);
      expect(provider.cartSubtotal, 17000.0);
      expect(provider.cart[0].effectiveCostPrice, 12000.0);
      expect(
        provider.cart[0].toSalePayload()['supplier_freight_per_unit'],
        2000.0,
      );

      // 2. Abre Ctrl+E usando itemSnapshotWithoutGlobalFreight y solo cambia la descripción
      final cleanSnap =
          provider.itemSnapshotWithoutGlobalFreight(provider.cart[0]);
      expect(cleanSnap.effectiveCostPrice, 10000.0);
      expect(cleanSnap.unitPrice, 15000.0);

      provider.updateCartItemCustomDescription(
        provider.cart[0],
        customDescription: 'Taladro Percutor c/ Maletín',
        newUnitPrice: 15000.0,
        clearManualUnitPrice: true,
        clearManualCostPrice: true,
        clearSupplierFreight: true,
      );

      // El flete global se reaplica 1 sola vez (NO sube a 14.000 ni 19.000)
      expect(provider.cart[0].effectiveCostPrice, 12000.0);
      expect(provider.cartSubtotal, 17000.0);

      // 3. Agregar ítem por Calculadora F7 re-prorratea el flete global sin perderlo
      final p2 = buildProduct(id: 2, costPrice: 10000.0, sellingPrice: 15000.0);
      provider.addCalculatedHardwareItem(
        p2,
        quantity: 1.0,
        customDetails: 'Corte 1.00m',
      );
      expect(provider.cartSubtotal, 32000.0); // 15.000 + 15.000 + 2.000 global
      expect(provider.cart[0].effectiveCostPrice, 11000.0);
      expect(provider.cart[1].effectiveCostPrice, 11000.0);

      // 4. Redondeo pactado en Cobrar a $31.000 preserva el total pactado exacto y el flete global
      provider.applyAgreedTotalRounding(31000.0);
      expect(provider.cartSubtotal, 31000.0);
      // Si luego limpia el flete global ($2.000), baja limpiamente a $29.000 sin borrar el redondeo
      provider.applyCheckoutSupplierFreight(0.0, passToCustomer: false);
      expect(provider.cartSubtotal, 29000.0);
    });

    testWidgets('CatalogFreightHelperPanel calcula + Sumar Flete en Catálogo/Grilla', (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final costCtrl = TextEditingController(text: '10.000');
      final priceCtrl = TextEditingController(text: '15.000');
      final marginCtrl = TextEditingController(text: '50');
      addTearDown(() {
        costCtrl.dispose();
        priceCtrl.dispose();
        marginCtrl.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: CatalogFreightHelperPanel(
                costController: costCtrl,
                priceController: priceCtrl,
                marginController: marginCtrl,
                onApplyValues: ({
                  required double cost,
                  required double? sellingPrice,
                  required double? marginPct,
                }) {
                  costCtrl.text = cost.toStringAsFixed(0);
                  if (sellingPrice != null) {
                    priceCtrl.text = sellingPrice.toStringAsFixed(0);
                  }
                  if (marginPct != null) {
                    marginCtrl.text = marginPct.toStringAsFixed(1);
                  }
                },
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('catalog_freight_helper_toggle_btn')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('catalog_freight_input')),
        '2000',
      );
      await tester.pumpAndSettle();

      // Por defecto "🔒 No subir el precio": Costo = 12000, Venta sigue = 15000
      expect(costCtrl.text, '12000');
      expect(priceCtrl.text, '15000');

      // Pasar a "📈 Mismo margen (50%)": Venta pasa a 18000
      await tester.tap(find.byKey(const Key('catalog_freight_impact_keep_margin')));
      await tester.pumpAndSettle();
      expect(priceCtrl.text, '18000');
    });

    testWidgets(
        'CatalogFreightHelperPanel precarga desglose persistido (Lista + Flete) sin duplicar y restaura Lista al quitar',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final costCtrl = TextEditingController(text: '70.000');
      final priceCtrl = TextEditingController(text: '93.901,64');
      final marginCtrl = TextEditingController(text: '34,1');
      double? trackedBase = 67000.0;
      double? trackedFreight = 3000.0;
      addTearDown(() {
        costCtrl.dispose();
        priceCtrl.dispose();
        marginCtrl.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: CatalogFreightHelperPanel(
                costController: costCtrl,
                priceController: priceCtrl,
                marginController: marginCtrl,
                initialBaseCost: 67000.0,
                initialFreightCost: 3000.0,
                initialFreightMode: 'per_unit',
                initialFreightRawValue: 3000.0,
                onFreightBreakdownChanged: ({
                  double? baseCostPrice,
                  double? supplierFreightCost,
                  String? supplierFreightMode,
                  double? supplierFreightRawValue,
                }) {
                  trackedBase = baseCostPrice;
                  trackedFreight = supplierFreightCost;
                },
                onApplyValues: ({
                  required double cost,
                  required double? sellingPrice,
                  required double? marginPct,
                }) {
                  costCtrl.text = cost.toStringAsFixed(0);
                },
              ),
            ),
          ),
        ),
      );

      // Muestra de entrada el chip con el desglose sin necesidad de abrir
      expect(find.textContaining('Incluye flete +\$3.000/u'), findsOneWidget);
      expect(find.textContaining('Costo lista: \$67.000'), findsOneWidget);

      // Abrir y editar el flete a $4.000 recalcula sobre $67.000 -> $71.000 (nunca $74.000)
      await tester.tap(find.byKey(const Key('catalog_freight_helper_toggle_btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('catalog_freight_input')),
        '4000',
      );
      await tester.pumpAndSettle();
      expect(costCtrl.text, '71000');
      expect(trackedBase, 67000.0);
      expect(trackedFreight, 4000.0);

      // Quitar flete restaura exactamente $67.000 y limpia metadatos
      await tester.tap(find.byKey(const Key('catalog_freight_clear_btn')));
      await tester.pumpAndSettle();
      expect(costCtrl.text, '67000');
      expect(trackedBase, isNull);
      expect(trackedFreight, isNull);
    });

    testWidgets(
        'PosRenameCartItemDialog recuerda desglose persistido del producto y devuelve metadatos de desglose al guardar en BD',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final product = Product(
        id: 77,
        name: 'Pintura Látex Exterior Lavable Alba 20L',
        internalCode: 'HW302',
        barcode: '2000000123457',
        costPrice: 70000.0,
        baseCostPrice: 67000.0,
        supplierFreightCost: 3000.0,
        supplierFreightMode: 'per_unit',
        supplierFreightRawValue: 3000.0,
        sellingPrice: 93901.64,
        stock: 14,
        active: true,
        isSoldByWeight: false,
      );
      final cartItem = CartItem(product: product, quantity: 1);
      PosRenameCartItemResult? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  result = await PosRenameCartItemDialog.show(ctx, item: cartItem);
                },
                child: const Text('AbrirPintura'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('AbrirPintura'));
      await tester.pumpAndSettle();

      // El botón superior ya avisa que los $70.000 incluyen +$3.000/u de flete
      expect(find.text('Flete +\$3.000/u'), findsOneWidget);

      // Al desplegar y subir el flete a $5.000, suma sobre $67.000 -> $72.000 (no $75.000)
      await tester.tap(find.byKey(const Key('rename_supplier_freight_toggle_btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('rename_supplier_freight_input')),
        '5000',
      );
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextFormField, '72.000'), findsOneWidget);

      final saveToggle = find.byKey(const Key('freight_save_catalog_toggle'));
      await tester.ensureVisible(saveToggle);
      await tester.tap(saveToggle);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Aplicar y Guardar en BD (Enter)'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.newCostPrice, 72000.0);
      expect(result!.updateCatalogInDb, isTrue);
      expect(result!.catalogBaseCostPrice, 67000.0);
      expect(result!.catalogFreightCost, 5000.0);
      expect(result!.catalogFreightMode, 'per_unit');
      expect(result!.clearCatalogFreightBreakdown, isFalse);
    });
  });
}
