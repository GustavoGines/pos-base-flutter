import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend_desktop/core/network/api_client.dart';
import 'package:frontend_desktop/core/providers/local_terminal_provider.dart';
import 'package:frontend_desktop/features/auth/presentation/providers/auth_provider.dart';
import 'package:frontend_desktop/features/catalog/domain/entities/brand.dart';
import 'package:frontend_desktop/features/catalog/domain/entities/product.dart';
import 'package:frontend_desktop/features/catalog/domain/entities/rubro.dart';
import 'package:frontend_desktop/features/catalog/presentation/providers/catalog_provider.dart';
import 'package:frontend_desktop/features/offers/data/models/offer_model.dart';
import 'package:frontend_desktop/features/offers/presentation/providers/offer_provider.dart';
import 'package:frontend_desktop/features/pos/data/datasources/pos_remote_datasource.dart';
import 'package:frontend_desktop/features/pos/data/repositories/pos_repository_impl.dart';
import 'package:frontend_desktop/features/pos/domain/entities/cart_item.dart';
import 'package:frontend_desktop/features/pos/domain/services/hardware_calculator_engine.dart';
import 'package:frontend_desktop/features/pos/domain/services/hardware_catalog_advisor.dart';
import 'package:frontend_desktop/features/pos/domain/usecases/process_sale_usecase.dart';
import 'package:frontend_desktop/features/pos/domain/usecases/search_products_usecase.dart';
import 'package:frontend_desktop/features/pos/presentation/providers/pos_provider.dart';
import 'package:frontend_desktop/features/pos/presentation/widgets/pos_hardware_calculator_dialog.dart';
import 'package:frontend_desktop/features/quotes/data/quote_repository.dart';
import 'package:frontend_desktop/features/quotes/presentation/providers/quote_provider.dart';
import 'package:frontend_desktop/features/settings/domain/entities/business_settings.dart';
import 'package:frontend_desktop/features/settings/presentation/providers/settings_provider.dart';

class _TestSettingsProvider extends ChangeNotifier implements SettingsProvider {
  final bool enableMultiPrice;

  _TestSettingsProvider({this.enableMultiPrice = false});

  @override
  BusinessSettings? get settings => BusinessSettings(
        companyName: 'Ferretería Caja4U',
        businessType: 'hardware_store',
        licenseStatus: 'active',
        licensePlanType: 'premium',
        enableAdvancedPriceTiers: enableMultiPrice,
        globalWholesalePercentage: -10.0,
        features: FeatureFlags(
          quotes: true,
          multiplePrices: enableMultiPrice,
          multiRubro: false,
        ),
      );

  @override
  FeatureFlags get features => FeatureFlags(
        quotes: true,
        multiplePrices: enableMultiPrice,
        multiRubro: false,
      );

  @override
  bool get isHardwareStore => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestCatalogProvider extends ChangeNotifier implements CatalogProvider {
  final List<Product> _items;
  int updateCalcConfigCalls = 0;

  _TestCatalogProvider(this._items);

  @override
  List<Product> get products => _items;

  @override
  List<Product> get pinnedExtraProducts => const [];

  @override
  List<Rubro> get rubros => const [];

  @override
  bool get hasNextPage => false;

  @override
  Future<List<Product>> searchProductsRemote(
    String query, {
    int perPage = 20,
    bool activeOnly = true,
  }) async =>
      const [];

  @override
  Future<Product?> updateProductCalcConfigFromPos(
    int productId,
    Map<String, dynamic>? calcConfig,
  ) async {
    updateCalcConfigCalls++;
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestOfferProvider extends ChangeNotifier implements OfferProvider {
  @override
  double? getDiscountedPrice(Product product) => null;

  @override
  OfferModel? getActiveOfferForProduct(int productId, {double? basePrice}) =>
      null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestAuthProvider extends ChangeNotifier implements AuthProvider {
  @override
  Map<String, dynamic>? get currentUser =>
      const {'id': 1, 'name': 'Admin', 'role': 'admin'};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestLocalTerminalProvider extends ChangeNotifier
    implements LocalTerminalProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final brandAlba = Brand(id: 1, name: 'Alba');

  List<Product> buildHardwareCatalog() => [
        Product(
          id: 101,
          name: 'Pintura Látex Interior Alba 1L',
          internalCode: 'ALB01',
          costPrice: 4500,
          sellingPrice: 7500,
          stock: 12,
          active: true,
          isSoldByWeight: false,
          brand: brandAlba,
        ),
        Product(
          id: 104,
          name: 'Pintura Látex Interior Alba 4L',
          internalCode: 'ALB04',
          costPrice: 14000,
          sellingPrice: 22900,
          stock: 8,
          active: true,
          isSoldByWeight: false,
          brand: brandAlba,
        ),
        Product(
          id: 110,
          name: 'Pintura Látex Interior Alba 10L',
          internalCode: 'ALB10',
          costPrice: 29000,
          sellingPrice: 48000,
          stock: 4,
          active: true,
          isSoldByWeight: false,
          brand: brandAlba,
        ),
        Product(
          id: 120,
          name: 'Pintura Látex Interior Alba 20L',
          internalCode: 'ALB20',
          costPrice: 55000,
          sellingPrice: 89500,
          stock: 3,
          active: true,
          isSoldByWeight: false,
          brand: brandAlba,
        ),
        Product(
          id: 199,
          name: 'Esmalte Sintético Brillante Alba 4L',
          internalCode: 'SIN04',
          costPrice: 20000,
          sellingPrice: 34000,
          stock: 5,
          active: true,
          isSoldByWeight: false,
          brand: brandAlba,
        ),
        Product(
          id: 201,
          name: 'Rodillo Lana Natural p/ Pintura 22cm',
          internalCode: 'ROD22',
          costPrice: 2000,
          sellingPrice: 3900,
          stock: 20,
          active: true,
          isSoldByWeight: false,
        ),
        Product(
          id: 202,
          name: 'Membrana Asfáltica c/ Aluminio 4mm x 10m',
          internalCode: 'MEMR1',
          costPrice: 25000,
          sellingPrice: 42000,
          stock: 10,
          active: true,
          isSoldByWeight: false,
        ),
        Product(
          id: 301,
          name: 'Chapa Acanalada C27 1.10 x 3.00m',
          internalCode: 'CH300',
          costPrice: 24000,
          sellingPrice: 36000,
          stock: 25,
          active: true,
          isSoldByWeight: false,
        ),
        Product(
          id: 302,
          name: 'Chapa Acanalada C27 1.10 x 4.50m',
          internalCode: 'CH450',
          costPrice: 35000,
          sellingPrice: 51000,
          stock: 25,
          active: true,
          isSoldByWeight: false,
        ),
        Product(
          id: 303,
          name: 'Tornillo Autoperforante p/ Chapa Techo 2"',
          internalCode: 'TORCH',
          costPrice: 50,
          sellingPrice: 120,
          stock: 1000,
          active: true,
          isSoldByWeight: false,
        ),
        Product(
          id: 401,
          name: 'Machimbre Pino 1/2 x 4" x 3.00m',
          internalCode: 'MAC300',
          costPrice: 2100,
          sellingPrice: 3500,
          stock: 120,
          active: true,
          isSoldByWeight: false,
        ),
        Product(
          id: 402,
          name: 'Tirante Pino 2" x 2" x 3.00m (Alfajía)',
          internalCode: 'TIR22',
          costPrice: 2800,
          sellingPrice: 4600,
          stock: 60,
          active: true,
          isSoldByWeight: false,
        ),
      ];

  group('Dominio — Pieza 4 Paredes, Techo 2 Aguas y HardwareCatalogAdvisor', () {
    test('Pieza 4x3x2.5m calcula 35 m² (7L), suma cielorraso (+12 m² = 47 m²), descuenta aberturas con tope seguro y emite nota WinAnsi', () {
      final room = HardwareCalculatorEngine.calculateRoomPaintSurface(
        roomWidthM: 4.0,
        roomLengthM: 3.0,
        wallHeightM: 2.5,
      );
      expect(room.isValid, isTrue);
      expect(room.perimeterM, closeTo(14.0, 0.001));
      expect(room.wallsAreaM2, closeTo(35.0, 0.001));
      expect(room.netAreaM2, closeTo(35.0, 0.001));

      final paint4Walls = HardwareCalculatorEngine.calculatePaint(
        surfaceAreaM2: room.netAreaM2,
        coats: 2,
        yieldM2PerLiter: 10.0,
        containerLiters: 4.0,
        surfaceContextNote: 'Pieza 4x3x2.5m',
      );
      expect(paint4Walls.totalLitersNeeded, closeTo(7.0, 0.001));
      expect(paint4Walls.containersNeeded, 2);
      expect(paint4Walls.customDetailsNote, contains('Pieza 4x3x2.5m'));
      for (final rune in paint4Walls.customDetailsNote.runes) {
        expect(rune, lessThanOrEqualTo(0xFF));
      }

      final withCeiling = HardwareCalculatorEngine.calculateRoomPaintSurface(
        roomWidthM: 4.0,
        roomLengthM: 3.0,
        wallHeightM: 2.5,
        includeCeiling: true,
        doorsCount: 1,
        windowsCount: 1,
      );
      // 35 + 12 = 47 m² brutos - (1.8 + 1.5 = 3.3 m²) = 43.7 m² netos
      expect(withCeiling.grossAreaM2, closeTo(47.0, 0.001));
      expect(withCeiling.openingsDeductedM2, closeTo(3.3, 0.001));
      expect(withCeiling.netAreaM2, closeTo(43.7, 0.001));

      // Tope de seguridad ante exceso de aberturas
      final clamped = HardwareCalculatorEngine.calculateRoomPaintSurface(
        roomWidthM: 2.0,
        roomLengthM: 2.0,
        wallHeightM: 2.0,
        doorsCount: 15,
      );
      expect(clamped.isValid, isTrue);
      expect(clamped.openingsClamped, isTrue);
      expect(clamped.netAreaM2, closeTo(4.0, 0.001)); // 25% de 16 m²
    });

    test('Techo 2 Aguas duplica faldones sin inventar solape de cumbrera y sugiere Cumbrera en complementos', () {
      final gable = HardwareCalculatorEngine.calculateRoof(
        roofWidthM: 6.0,
        roofSlopeLengthM: 4.0,
        sheetNominalWidthM: 1.10,
        sheetUsefulWidthM: 1.00,
        sheetLengthM: 4.50,
        slopesCount: 2,
      );
      expect(gable.isValid, isTrue);
      expect(gable.slopesCount, 2);
      expect(gable.rowsAlongSlope, 1);
      expect(gable.columnsAcrossWidth, 6);
      expect(gable.totalSheetsNeeded, 12);
      expect(gable.roofAreaM2, closeTo(48.0, 0.001));
      expect(
        gable.complements.any((c) => c.searchKeyword == 'Cumbrera'),
        isTrue,
      );
      for (final rune in gable.customDetailsNote.runes) {
        expect(rune, lessThanOrEqualTo(0xFF));
      }
    });

    test('HardwareCatalogAdvisor filtra accesorios/subfamilias, sugiere 4L cuando hay 20L cargado p/ 3L y detecta combo 1x4L + 1x1L p/ 5L', () {
      final catalog = buildHardwareCatalog();
      final bucket20L = catalog.firstWhere((p) => p.id == 120);

      // 1) Necesita 3L (15 m², 2 manos, 10 m²/L) teniendo cargado el balde de 20L ($89.500):
      //    Sugiere cambiar a 1 envase de 4L ($22.900), ahorrando $66.600
      final advice3L = HardwareCatalogAdvisor.evaluatePaint(
        candidates: catalog,
        priceResolver: (p, _) => p.sellingPrice,
        surfaceAreaM2: 15.0,
        coats: 2,
        formYieldM2PerLiter: 10.0,
        formContainerLiters: 20.0,
        formYieldMode: PaintYieldMode.perCoat,
        selectedProduct: bucket20L,
        selectedProductInitialTab: HardwareCalcTab.paint,
      );

      expect(advice3L.betterSingleAlternative, isNotNull);
      expect(advice3L.betterSingleAlternative!.product.id, 104); // Alba 4L
      expect(advice3L.betterSingleAlternative!.totalPrice, 22900);
      expect(advice3L.betterSingleAlternative!.savingsAmount, 66600);

      // 2) Necesita 5L (25 m², 2 manos, 10 m²/L):
      //    Combo 1x4L ($22.900) + 1x1L ($7.500) = $30.400 supera a 5x1L ($37.500) y 2x4L ($45.800)
      final advice5L = HardwareCatalogAdvisor.evaluatePaint(
        candidates: catalog,
        priceResolver: (p, _) => p.sellingPrice,
        surfaceAreaM2: 25.0,
        coats: 2,
        formYieldM2PerLiter: 10.0,
        formContainerLiters: 4.0,
        formYieldMode: PaintYieldMode.perCoat,
        selectedProduct: null,
      );

      expect(advice5L.topCatalogMatches, isNotEmpty);
      // Nunca sugiere Esmalte Sintético, Rodillo ni Membrana Asfáltica en rollo
      final suggestedIds =
          advice5L.topCatalogMatches.map((s) => s.product.id).toSet();
      expect(suggestedIds.contains(199), isFalse);
      expect(suggestedIds.contains(201), isFalse);
      expect(suggestedIds.contains(202), isFalse);

      expect(advice5L.betterPaintCombo, isNotNull);
      expect(advice5L.betterPaintCombo!.shortFormulaLabel, '1×4L + 1×1L');
      expect(advice5L.betterPaintCombo!.totalPrice, 30400);

      // 3) Chapas: caída 4.20m con chapa de 3.00m seleccionada (12 chapas = $432.000) -> sugiere 4.50m (6 chapas = $306.000 sin empalme)
      final sheet3m = catalog.firstWhere((p) => p.id == 301);
      final roofAdvice = HardwareCatalogAdvisor.evaluateRoof(
        candidates: catalog,
        priceResolver: (p, _) => p.sellingPrice,
        inputMode: RoofInputMode.singleSlope,
        roofWidthM: 6.0,
        roofSlopeLengthM: 4.20,
        directAreaM2: 25.2,
        wastePercent: 10.0,
        formNominalWidthM: 1.10,
        formUsefulWidthM: 1.00,
        formSheetLengthM: 3.00,
        longitudinalOverlapM: 0.20,
        formPricingMode: RoofPricingMode.perSheet,
        selectedProduct: sheet3m,
        selectedProductInitialTab: HardwareCalcTab.roof,
      );
      expect(roofAdvice.betterSingleAlternative, isNotNull);
      expect(roofAdvice.betterSingleAlternative!.product.id, 302);
      expect(roofAdvice.betterSingleAlternative!.avoidsJoints, isTrue);

      // 4) Maderas sin SKU seleccionado: sugiere Machimbre 4" e ignora Tirante 2"x2"
      final woodAdvice = HardwareCatalogAdvisor.evaluateWood(
        candidates: catalog,
        priceResolver: (p, _) => p.sellingPrice,
        targetAreaM2: 12.0,
        wastePercent: 10.0,
        formInchPreset: '4',
        formNominalWidthM: 0.1016,
        formUsefulWidthM: 0.088,
        formBoardLengthM: 3.00,
        formPricingMode: WoodPricingMode.perBoard,
        formM2Basis: M2BillingBasis.nominal,
        formBoardsPerPack: 10,
        formRoundToFullPack: false,
      );
      expect(woodAdvice.topCatalogMatches.length, 1);
      expect(woodAdvice.topCatalogMatches.first.product.id, 401);
    });

    test('F7-01: con product.brand != null preserva exterior/interior, línea y color/tono sin mezclar en sugerencias ni combos', () {
      final brandCetol = Brand(id: 2, name: 'Cetol');

      // 1) Alba Látex Exterior Blanco vs Interior Blanco (con Brand != null):
      //    RegExp no mutila la "x" de "exterior" ni cruza Exterior con Interior.
      final ext4L = Product(
        id: 501,
        name: 'Alba Látex Exterior Blanco 4L',
        internalCode: 'EXT04',
        costPrice: 16000,
        sellingPrice: 26000,
        stock: 10,
        active: true,
        isSoldByWeight: false,
        brand: brandAlba,
      );
      final ext20L = Product(
        id: 520,
        name: 'Alba Látex Exterior Blanco 20L',
        internalCode: 'EXT20',
        costPrice: 62000,
        sellingPrice: 98000,
        stock: 4,
        active: true,
        isSoldByWeight: false,
        brand: brandAlba,
      );
      final int1L = Product(
        id: 502,
        name: 'Alba Látex Interior Blanco 1L',
        internalCode: 'INT01',
        costPrice: 4200,
        sellingPrice: 7000,
        stock: 12,
        active: true,
        isSoldByWeight: false,
        brand: brandAlba,
      );

      // Si solo existen Exterior 4L + Exterior 20L + Interior 1L y necesita 5L (25 m², 2 manos):
      // NO debe armar combo 1×4L (Exterior) + 1×1L (Interior)
      final noCrossExtIntCombo = HardwareCatalogAdvisor.evaluatePaint(
        candidates: [ext4L, ext20L, int1L],
        priceResolver: (p, _) => p.sellingPrice,
        surfaceAreaM2: 25.0,
        coats: 2,
        formYieldM2PerLiter: 10.0,
        formContainerLiters: 4.0,
        formYieldMode: PaintYieldMode.perCoat,
        selectedProduct: null,
      );
      expect(noCrossExtIntCombo.betterPaintCombo, isNull);

      // En cambio, teniendo seleccionado Exterior 20L para 3L (15 m²), SÍ sugiere su hermano verdadero Exterior 4L
      final trueSiblingExt = HardwareCatalogAdvisor.evaluatePaint(
        candidates: [ext4L, ext20L, int1L],
        priceResolver: (p, _) => p.sellingPrice,
        surfaceAreaM2: 15.0,
        coats: 2,
        formYieldM2PerLiter: 10.0,
        formContainerLiters: 20.0,
        formYieldMode: PaintYieldMode.perCoat,
        selectedProduct: ext20L,
        selectedProductInitialTab: HardwareCalcTab.paint,
      );
      expect(trueSiblingExt.betterSingleAlternative?.product.id, 501);

      // 2) Alba Marfil 4L vs Alba Azul 1L (colores distintos con Brand != null): jamás se combinan;
      //    cuando existe Alba Marfil 1L hermano, el combo usa exclusivamente Marfil 4L + Marfil 1L.
      final marfil4L = Product(
        id: 604,
        name: 'Pintura Látex Interior Alba Marfil 4L',
        internalCode: 'MAR04',
        costPrice: 14500,
        sellingPrice: 23500,
        stock: 6,
        active: true,
        isSoldByWeight: false,
        brand: brandAlba,
      );
      final azul1L = Product(
        id: 601,
        name: 'Pintura Látex Interior Alba Azul 1L',
        internalCode: 'AZU01',
        costPrice: 4000,
        sellingPrice: 6800,
        stock: 10,
        active: true,
        isSoldByWeight: false,
        brand: brandAlba,
      );
      final marfil1L = Product(
        id: 602,
        name: 'Pintura Látex Interior Alba Marfil 1L',
        internalCode: 'MAR01',
        costPrice: 4500,
        sellingPrice: 7600,
        stock: 10,
        active: true,
        isSoldByWeight: false,
        brand: brandAlba,
      );

      final mismatchColorsAdvice = HardwareCatalogAdvisor.evaluatePaint(
        candidates: [marfil4L, azul1L],
        priceResolver: (p, _) => p.sellingPrice,
        surfaceAreaM2: 25.0,
        coats: 2,
        formYieldM2PerLiter: 10.0,
        formContainerLiters: 4.0,
        formYieldMode: PaintYieldMode.perCoat,
        selectedProduct: marfil4L,
        selectedProductInitialTab: HardwareCalcTab.paint,
      );
      expect(mismatchColorsAdvice.betterPaintCombo, isNull);
      expect(mismatchColorsAdvice.betterSingleAlternative, isNull);

      final matchingMarfilCombo = HardwareCatalogAdvisor.evaluatePaint(
        candidates: [marfil4L, azul1L, marfil1L],
        priceResolver: (p, _) => p.sellingPrice,
        surfaceAreaM2: 25.0,
        coats: 2,
        formYieldM2PerLiter: 10.0,
        formContainerLiters: 4.0,
        formYieldMode: PaintYieldMode.perCoat,
        selectedProduct: marfil4L,
        selectedProductInitialTab: HardwareCalcTab.paint,
      );
      expect(matchingMarfilCombo.betterPaintCombo, isNotNull);
      expect(matchingMarfilCombo.betterPaintCombo!.primaryLeg.product.id, 604);
      expect(matchingMarfilCombo.betterPaintCombo!.secondaryLeg.product.id, 602);

      // 3) Cetol Classic Caoba 4L vs Cetol Deck Roble 1L vs Cetol Classic Caoba 1L
      final cetolCaoba4L = Product(
        id: 704,
        name: 'Impregnante Cetol Classic Caoba 4L',
        internalCode: 'CET04',
        costPrice: 22000,
        sellingPrice: 36000,
        stock: 5,
        active: true,
        isSoldByWeight: false,
        brand: brandCetol,
      );
      final cetolDeckRoble1L = Product(
        id: 701,
        name: 'Impregnante Cetol Deck Roble 1L',
        internalCode: 'CDR01',
        costPrice: 6500,
        sellingPrice: 10500,
        stock: 8,
        active: true,
        isSoldByWeight: false,
        brand: brandCetol,
      );
      final cetolCaoba1L = Product(
        id: 702,
        name: 'Impregnante Cetol Classic Caoba 1L',
        internalCode: 'CET01',
        costPrice: 6800,
        sellingPrice: 11200,
        stock: 8,
        active: true,
        isSoldByWeight: false,
        brand: brandCetol,
      );

      final noCrossCetol = HardwareCatalogAdvisor.evaluatePaint(
        candidates: [cetolCaoba4L, cetolDeckRoble1L],
        priceResolver: (p, _) => p.sellingPrice,
        surfaceAreaM2: 25.0,
        coats: 2,
        formYieldM2PerLiter: 10.0,
        formContainerLiters: 4.0,
        formYieldMode: PaintYieldMode.perCoat,
        selectedProduct: null,
      );
      expect(noCrossCetol.betterPaintCombo, isNull);

      final siblingCetol = HardwareCatalogAdvisor.evaluatePaint(
        candidates: [cetolCaoba4L, cetolDeckRoble1L, cetolCaoba1L],
        priceResolver: (p, _) => p.sellingPrice,
        surfaceAreaM2: 25.0,
        coats: 2,
        formYieldM2PerLiter: 10.0,
        formContainerLiters: 4.0,
        formYieldMode: PaintYieldMode.perCoat,
        selectedProduct: cetolCaoba4L,
        selectedProductInitialTab: HardwareCalcTab.paint,
      );
      expect(siblingCetol.betterPaintCombo, isNotNull);
      expect(siblingCetol.betterPaintCombo!.primaryLeg.product.id, 704);
      expect(siblingCetol.betterPaintCombo!.secondaryLeg.product.id, 702);
    });
  });

  group('Widget & Resoluciones — PosHardwareCalculatorDialog F7 v2.2.1', () {
    PosProvider buildPosProvider() {
      final client =
          ApiClient(MockClient((_) async => http.Response('{}', 200)));
      final remote = PosRemoteDataSourceImpl(
        client: client,
        baseUrl: 'http://localhost:8000/api',
      );
      final repo = PosRepositoryImpl(remoteDataSource: remote);
      return PosProvider(
        repository: repo,
        searchProductsUseCase: SearchProductsUseCase(repo),
        processSaleUseCase: ProcessSaleUseCase(repo),
      );
    }

    QuoteProvider buildQuoteProvider() {
      final client =
          ApiClient(MockClient((_) async => http.Response('{}', 200)));
      return QuoteProvider(
        repository: QuoteRepository(
          baseUrl: 'http://localhost:8000/api',
          client: client,
        ),
      );
    }

    testWidgets('Pieza 4x3x2.5m, optimizador 20L->4L, blindaje Solo Consulta, combo 1x4L+1x1L y 0 overflow en 1440x900, 1366x768, 1280x800 y 800x600', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final catalogItems = buildHardwareCatalog();
      final bucket20L = catalogItems.firstWhere((p) => p.id == 120);

      for (final viewport in const [
        Size(1440, 900),
        Size(1366, 768),
        Size(1280, 800),
        Size(800, 600),
      ]) {
        tester.view.physicalSize = viewport;

        final catalogProv = _TestCatalogProvider(catalogItems);
        final posProv = buildPosProvider();
        final quoteProv = buildQuoteProvider();

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SettingsProvider>.value(
                  value: _TestSettingsProvider()),
              ChangeNotifierProvider<CatalogProvider>.value(value: catalogProv),
              ChangeNotifierProvider<OfferProvider>.value(
                  value: _TestOfferProvider()),
              ChangeNotifierProvider<AuthProvider>.value(
                  value: _TestAuthProvider()),
              ChangeNotifierProvider<LocalTerminalProvider>.value(
                  value: _TestLocalTerminalProvider()),
              ChangeNotifierProvider<PosProvider>.value(value: posProv),
              ChangeNotifierProvider<QuoteProvider>.value(value: quoteProv),
            ],
            child: const MaterialApp(
              home: Scaffold(
                body: PosHardwareCalculatorDialog(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. En Machimbre sin producto seleccionado: sugiere Machimbre 4" debajo de Complementos sin desborde
        expect(find.byKey(const ValueKey('f7_advisor_catalog_suggestions')),
            findsOneWidget);
        expect(tester.takeException(), isNull);

        if (viewport.width >= 1400 && viewport.height >= 850) {
          final tabBottom = tester.getRect(find.byType(TabBarView)).bottom;
          final compBottom =
              tester.getRect(find.text('Complementos sugeridos:')).bottom;
          expect(compBottom, lessThanOrEqualTo(tabBottom));
        }

        // 2. Ir a Pintura -> activar Pieza (4 Paredes) (4 x 3 x 2.50 = 35 m² -> 7 L -> 2 Envases de 4 L/Kg)
        await tester.tap(find.text('🎨 Pintura / Membrana'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Pieza (4 Paredes)'));
        await tester.pumpAndSettle();

        expect(find.textContaining('35 m²'), findsWidgets);
        expect(find.text('2 Envases de 4 L/Kg'), findsOneWidget);
        expect(tester.takeException(), isNull);

        if (viewport.height >= 800) {
          final paintTabBottom = tester.getRect(find.byType(TabBarView)).bottom;
          final paintCompBottom =
              tester.getRect(find.text('Complementos sugeridos:')).bottom;
          expect(paintCompBottom, lessThanOrEqualTo(paintTabBottom));
        }

        // Activar + Cielorraso (12 m²) -> 47 m² -> 9.4 L
        final ceilingChip = find.byKey(const ValueKey('paint_room_ceiling_chip'));
        await tester.ensureVisible(ceilingChip);
        await tester.pumpAndSettle();
        await tester.tap(ceilingChip);
        await tester.pumpAndSettle();
        expect(find.textContaining('47 m²'), findsWidgets);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }

      // 3. Flujo interactivo completo en 1366x768: 20L -> sugiere 4L, blindaje Solo Consulta y carga de Combo 1x4L + 1x1L
      tester.view.physicalSize = const Size(1366, 768);

      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();

      final catalogProv = _TestCatalogProvider(catalogItems);
      final posProv = buildPosProvider();
      final quoteProv = buildQuoteProvider();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(
                value: _TestSettingsProvider()),
            ChangeNotifierProvider<CatalogProvider>.value(value: catalogProv),
            ChangeNotifierProvider<OfferProvider>.value(
                value: _TestOfferProvider()),
            ChangeNotifierProvider<AuthProvider>.value(
                value: _TestAuthProvider()),
            ChangeNotifierProvider<LocalTerminalProvider>.value(
                value: _TestLocalTerminalProvider()),
            ChangeNotifierProvider<PosProvider>.value(value: posProv),
            ChangeNotifierProvider<QuoteProvider>.value(value: quoteProv),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () => PosHardwareCalculatorDialog.show(
                      ctx,
                      initialProduct: bucket20L,
                    ),
                    child: const Text('Abrir F7'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir F7'));
      await tester.pumpAndSettle();

      // Por defecto 5 x 2.60 = 13 m², 2 manos = 2.6 L con balde de 20L ($89.500) -> sugiere Alba 4L ($22.900)
      expect(
          find.byKey(const ValueKey('f7_advisor_optimizer_bar')), findsOneWidget);
      expect(
          find.textContaining('Pintura Látex Interior Alba 4L'), findsOneWidget);

      // Si toca el chip rápido "4 L/Kg" teniendo cargado 20L, alerta conflicto y al cerrar con Solo Consulta NO pisa caché de 20L
      await tester.tap(find.text('4 L/Kg'));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('f7_advisor_sku_conflict')), findsOneWidget);

      await tester.tap(find.text('Solo Consulta · Cerrar (Esc)'));
      await tester.pumpAndSettle();
      expect(catalogProv.updateCalcConfigCalls, 0);
      expect(prefs.getString('hw_calc_config_v1_120'), isNull);

      // Reabrir, cambiar a m² Totales = 25 m² (5 L en 2 manos) y cargar el Combo 1×4L + 1×1L en 1 clic
      await tester.tap(find.text('Abrir F7'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('m² Totales'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('paint_direct_m2_field')),
        '25',
      );
      await tester.pumpAndSettle();

      final comboBtn = find.byKey(const ValueKey('f7_optimizer_apply_combo_btn'));
      expect(comboBtn, findsOneWidget);
      await tester.ensureVisible(comboBtn);
      await tester.pumpAndSettle();
      await tester.tap(comboBtn);
      await tester.pumpAndSettle();

      // El carrito recibió exactamente los 2 productos del combo (1×4L + 1×1L = $30.400)
      expect(posProv.cart.length, 2);
      expect(posProv.cart[0].product.id, 104);
      expect(posProv.cart[0].quantity, 1.0);
      expect(posProv.cart[1].product.id, 101);
      expect(posProv.cart[1].quantity, 1.0);
      expect(posProv.cartSubtotal, closeTo(30400.0, 0.01));
    });

    testWidgets(
        'F7-02: aplicar combo en Presupuesto con ítems previos y cambio de lista muestra modal de confirmación y preserva ítems existentes',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final catalogItems = buildHardwareCatalog();
      final existingBoard = catalogItems.firstWhere((p) => p.id == 401);
      final bucket20L = catalogItems.firstWhere((p) => p.id == 120);

      final catalogProv = _TestCatalogProvider(catalogItems);
      final posProv = buildPosProvider();
      final quoteProv = buildQuoteProvider()
        ..setGlobalFactors(
          wholesale: 0.90,
          card: 1.15,
          ignoreFixedPrices: true,
        );

      // Presupuesto previo ya tiene 1 ítem cargado en Lista Base
      quoteProv.addToCart(existingBoard, quantity: 2.0);
      expect(quoteProv.cart.length, 1);
      expect(quoteProv.activeTier, PriceTier.base);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(
              value: _TestSettingsProvider(enableMultiPrice: true),
            ),
            ChangeNotifierProvider<CatalogProvider>.value(value: catalogProv),
            ChangeNotifierProvider<OfferProvider>.value(
              value: _TestOfferProvider(),
            ),
            ChangeNotifierProvider<AuthProvider>.value(
              value: _TestAuthProvider(),
            ),
            ChangeNotifierProvider<LocalTerminalProvider>.value(
              value: _TestLocalTerminalProvider(),
            ),
            ChangeNotifierProvider<PosProvider>.value(value: posProv),
            ChangeNotifierProvider<QuoteProvider>.value(value: quoteProv),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () => PosHardwareCalculatorDialog.show(
                      ctx,
                      initialProduct: bucket20L,
                      target: HardwareCalculatorTarget.quote,
                    ),
                    child: const Text('Abrir F7 Presupuesto'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir F7 Presupuesto'));
      await tester.pumpAndSettle();

      // Cambiar selector de lista dentro de F7 de Lista Base a Mayorista (-10%)
      await tester.tap(find.text('🏪 Lista Base'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('🏭 Mayorista').last);
      await tester.pumpAndSettle();

      // Configurar 25 m² (5L -> Combo 1×4L + 1×1L)
      await tester.tap(find.text('m² Totales'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('paint_direct_m2_field')),
        '25',
      );
      await tester.pumpAndSettle();

      final comboBtn = find.byKey(const ValueKey('f7_optimizer_apply_combo_btn'));
      expect(comboBtn, findsOneWidget);
      await tester.ensureVisible(comboBtn);
      await tester.pumpAndSettle();
      await tester.tap(comboBtn);
      await tester.pumpAndSettle();

      // Debe aparecer el modal de confirmación de cambio de lista de precios
      expect(find.text('Lista de precios diferente'), findsOneWidget);
      expect(find.text('Cambiar todo el presupuesto'), findsOneWidget);

      await tester.tap(find.text('Cambiar todo el presupuesto'));
      await tester.pumpAndSettle();

      // Conserva el ítem previo + los 2 envases del combo, todos en Mayorista (-10%)
      expect(quoteProv.activeTier, PriceTier.wholesale);
      expect(quoteProv.cart.length, 3);
      expect(quoteProv.cart[0].product.id, 401);
      expect(quoteProv.cart[1].product.id, 104);
      expect(quoteProv.cart[2].product.id, 101);
      // Total esperado en Mayorista (-10%): 2*3150 + 1*20610 + 1*6750 = 33660
      expect(quoteProv.cartTotal, closeTo(33660.0, 0.01));
    });
  });
}
