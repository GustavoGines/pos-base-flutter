import 'dart:math' as math;
import 'package:frontend_desktop/features/catalog/domain/entities/product.dart';
import 'package:frontend_desktop/features/pos/domain/services/hardware_calculator_engine.dart';
import 'package:frontend_desktop/features/pos/domain/services/product_pricing_calculator.dart';

enum PaintSubfamily {
  latex,
  synthetic,
  woodFinish,
  membrane,
}

enum WoodSubfamily {
  claddingDeck,
  boardPlank,
  structuralBeam,
}

enum RoofSubfamily {
  corrugated,
  trapezoidal,
  translucent,
}

typedef CandidateUnitPriceResolver = double? Function(
  Product product,
  double billingQuantity,
);

/// Sugerencia evaluada sobre un único SKU real del catálogo.
class CatalogSingleSuggestion {
  final Product product;
  final HardwareCalcTab tab;
  final double billingQuantity;
  final String billingUnitLabel;
  final double unitPrice;
  final double totalPrice;
  final double savingsAmount;
  final double primaryMeasureValue; // litros, largo tabla (m) o largo chapa (m)
  final String measureChipLabel;    // ej. "4 L", "4.50m"
  final String quantitySummaryLabel; // ej. "2 env. de 4L", "10 chapas de 4.50m"
  final String customDetailsNote;
  final bool hasEnoughStock;
  final bool isBestPrice;
  final bool avoidsJoints;

  const CatalogSingleSuggestion({
    required this.product,
    required this.tab,
    required this.billingQuantity,
    required this.billingUnitLabel,
    required this.unitPrice,
    required this.totalPrice,
    this.savingsAmount = 0,
    required this.primaryMeasureValue,
    required this.measureChipLabel,
    required this.quantitySummaryLabel,
    required this.customDetailsNote,
    required this.hasEnoughStock,
    this.isBestPrice = false,
    this.avoidsJoints = false,
  });

  CatalogSingleSuggestion copyWith({
    bool? isBestPrice,
    double? savingsAmount,
  }) {
    return CatalogSingleSuggestion(
      product: product,
      tab: tab,
      billingQuantity: billingQuantity,
      billingUnitLabel: billingUnitLabel,
      unitPrice: unitPrice,
      totalPrice: totalPrice,
      savingsAmount: savingsAmount ?? this.savingsAmount,
      primaryMeasureValue: primaryMeasureValue,
      measureChipLabel: measureChipLabel,
      quantitySummaryLabel: quantitySummaryLabel,
      customDetailsNote: customDetailsNote,
      hasEnoughStock: hasEnoughStock,
      isBestPrice: isBestPrice ?? this.isBestPrice,
      avoidsJoints: avoidsJoints,
    );
  }
}

/// Renglón individual dentro de una combinación óptima de 2 envases de pintura.
class PaintComboLeg {
  final Product product;
  final int containersCount;
  final double containerLiters;
  final double unitPrice;
  final double subtotal;
  final String customDetailsNote;

  const PaintComboLeg({
    required this.product,
    required this.containersCount,
    required this.containerLiters,
    required this.unitPrice,
    required this.subtotal,
    required this.customDetailsNote,
  });
}

/// Combinación sugerida de 2 envases distintos de la misma línea/marca (ej. 1×4L + 1×1L).
class PaintComboSuggestion {
  final PaintComboLeg primaryLeg;
  final PaintComboLeg secondaryLeg;
  final double totalLitersNeeded;
  final double totalLitersDelivered;
  final double totalPrice;
  final double savingsAmount;
  final String shortFormulaLabel; // ej. "1×4L + 1×1L"

  const PaintComboSuggestion({
    required this.primaryLeg,
    required this.secondaryLeg,
    required this.totalLitersNeeded,
    required this.totalLitersDelivered,
    required this.totalPrice,
    required this.savingsAmount,
    required this.shortFormulaLabel,
  });

  bool get hasEnoughStock =>
      primaryLeg.product.stock + 1e-6 >= primaryLeg.containersCount &&
      secondaryLeg.product.stock + 1e-6 >= secondaryLeg.containersCount;
}

/// Conflicto físico entre el SKU seleccionado arriba y la medida/pestaña activa en pantalla.
class SkuDimensionConflict {
  final bool isTabMismatch;
  final String skuOriginalLabel;
  final String formCurrentLabel;
  final String warningMessage;
  final CatalogSingleSuggestion? matchingCatalogSku;

  const SkuDimensionConflict({
    required this.isTabMismatch,
    required this.skuOriginalLabel,
    required this.formCurrentLabel,
    required this.warningMessage,
    this.matchingCatalogSku,
  });
}

/// Resultado integral del asesor inteligente de catálogo F7.
class HardwareCatalogAdvice {
  final SkuDimensionConflict? skuConflict;
  final CatalogSingleSuggestion? betterSingleAlternative;
  final PaintComboSuggestion? betterPaintCombo;
  final List<CatalogSingleSuggestion> topCatalogMatches;
  final String? excessiveSurplusHint;

  const HardwareCatalogAdvice({
    this.skuConflict,
    this.betterSingleAlternative,
    this.betterPaintCombo,
    this.topCatalogMatches = const [],
    this.excessiveSurplusHint,
  });

  static const empty = HardwareCatalogAdvice();
}

class _ParsedCandidate {
  final Product product;
  final HardwareCalcTab tab;
  final Map<String, dynamic> config;
  final bool hasExplicitMeasure;
  final PaintSubfamily? paintSubfamily;
  final WoodSubfamily? woodSubfamily;
  final RoofSubfamily? roofSubfamily;
  final String brandGroupKey;

  const _ParsedCandidate({
    required this.product,
    required this.tab,
    required this.config,
    required this.hasExplicitMeasure,
    this.paintSubfamily,
    this.woodSubfamily,
    this.roofSubfamily,
    required this.brandGroupKey,
  });
}

/// Motor puro de asesoramiento comercial sobre el catálogo real para la Calculadora F7.
class HardwareCatalogAdvisor {
  // ── 1. CLASIFICACIÓN ESTRICTA DE PRODUCTOS Y SUBFAMILIAS ───────────────────

  static PaintSubfamily inferPaintSubfamily(
    String rawText, {
    PaintYieldMode? yieldMode,
    double? yieldM2PerLiter,
  }) {
    final t = rawText.toLowerCase();
    if (t.contains('membrana') ||
        t.contains('impermeabilizante') ||
        t.contains('fibrado') ||
        yieldMode == PaintYieldMode.finalTotal) {
      return PaintSubfamily.membrane;
    }
    if (t.contains('barniz') ||
        t.contains('impregnante') ||
        t.contains('lasur') ||
        t.contains('cetol') ||
        t.contains('protector madera')) {
      return PaintSubfamily.woodFinish;
    }
    if (t.contains('sintetico') ||
        t.contains('sintético') ||
        t.contains('esmalte') ||
        t.contains('convertidor') ||
        t.contains('antioxido') ||
        t.contains('antióxido')) {
      return PaintSubfamily.synthetic;
    }
    if (yieldM2PerLiter != null && (yieldM2PerLiter - 12.0).abs() < 0.6) {
      // Si el usuario tocó el preset "Sintético (12 m²/L x mano)" sin texto
      if (rawText.trim().isEmpty) {
        return PaintSubfamily.synthetic;
      }
    }
    return PaintSubfamily.latex;
  }

  static WoodSubfamily inferWoodSubfamily(String rawText) {
    final t = rawText.toLowerCase();
    if (t.contains('tirante') ||
        t.contains('alfajia') ||
        t.contains('alfajía') ||
        t.contains('viga') ||
        t.contains('liston') ||
        t.contains('listón')) {
      return WoodSubfamily.structuralBeam;
    }
    if (t.contains('machimbre') ||
        t.contains('deck') ||
        t.contains('revestimiento')) {
      return WoodSubfamily.claddingDeck;
    }
    return WoodSubfamily.boardPlank;
  }

  static RoofSubfamily inferRoofSubfamily(String rawText) {
    final t = rawText.toLowerCase();
    if (t.contains('policarbonato') ||
        t.contains('traslucid') ||
        t.contains('traslúcid') ||
        t.contains('fibra de vidrio')) {
      return RoofSubfamily.translucent;
    }
    if (t.contains('trapezoidal') ||
        t.contains('t101') ||
        t.contains('t-101')) {
      return RoofSubfamily.trapezoidal;
    }
    return RoofSubfamily.corrugated;
  }

  static _ParsedCandidate? _parseCandidate(Product product) {
    if (!product.active || product.sellingPrice <= 0) return null;
    final combined = [
      product.name.trim(),
      if (product.technicalSpec != null &&
          product.technicalSpec!.trim().isNotEmpty)
        product.technicalSpec!.trim(),
    ].join(' ').trim();

    Map<String, dynamic>? config;
    bool hasExplicitMeasure = false;

    if (product.calcConfig != null && product.calcConfig!.isNotEmpty) {
      config = Map<String, dynamic>.from(product.calcConfig!);
      hasExplicitMeasure = true;
    } else {
      if (HardwareCalculatorEngine.isHardwareAccessoryOrTool(combined)) {
        return null;
      }
      final inferred = HardwareCalculatorEngine.tryInferExplicitConfig(
        name: product.name,
        technicalSpec: product.technicalSpec,
      );
      if (inferred == null) return null;
      final autoRes = HardwareCalculatorEngine.analyzeProductText(
        name: product.name,
        technicalSpec: product.technicalSpec,
      );
      config = inferred;
      hasExplicitMeasure = autoRes.detectedLength;
    }

    final rawType = config['type']?.toString() ?? 'wood';
    final tab = rawType == 'roof'
        ? HardwareCalcTab.roof
        : (rawType == 'paint' ? HardwareCalcTab.paint : HardwareCalcTab.wood);

    final brandKey = _resolveBrandGroupKey(product, tab);

    switch (tab) {
      case HardwareCalcTab.paint:
        final ym = config['yield_mode']?.toString() == 'final_total'
            ? PaintYieldMode.finalTotal
            : PaintYieldMode.perCoat;
        return _ParsedCandidate(
          product: product,
          tab: tab,
          config: config,
          hasExplicitMeasure: hasExplicitMeasure &&
              (_toDouble(config['container_liters'], 0) > 0),
          paintSubfamily: inferPaintSubfamily(combined, yieldMode: ym),
          brandGroupKey: brandKey,
        );
      case HardwareCalcTab.wood:
        return _ParsedCandidate(
          product: product,
          tab: tab,
          config: config,
          hasExplicitMeasure: hasExplicitMeasure,
          woodSubfamily: inferWoodSubfamily(combined),
          brandGroupKey: brandKey,
        );
      case HardwareCalcTab.roof:
        return _ParsedCandidate(
          product: product,
          tab: tab,
          config: config,
          hasExplicitMeasure: hasExplicitMeasure,
          roofSubfamily: inferRoofSubfamily(combined),
          brandGroupKey: brandKey,
        );
    }
  }

  static String _foldSpanishAccents(String input) {
    return input
        .replaceAll('á', 'a')
        .replaceAll('é', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ü', 'u');
  }

  /// Agrupa envases hermanos de la misma línea comercial y color/tono exacto
  /// (ej. "Pintura Látex Interior Alba 4L" y "... 20L") removiendo únicamente
  /// la capacidad/envase y el nombre repetido de marca.
  static String _resolveBrandGroupKey(Product product, HardwareCalcTab tab) {
    final explicitBrand = _foldSpanishAccents(
      product.brand?.name.trim().toLowerCase() ?? '',
    )
        .replaceAll(RegExp(r'[()×\-/.,]+|\bx\b'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    final normalizedName = _foldSpanishAccents(product.name.toLowerCase())
        .replaceAll(
          RegExp(
            r'\b\d+(?:[.,]\d+)?\s*(?:lt?s?|litros?|kg|kilos?|cc|ml|grs?|m|mts|metros?)\b',
          ),
          ' ',
        )
        .replaceAll(
          RegExp(r'\b(?:envase|env|lata|balde|bidon|tambor)\b'),
          ' ',
        )
        .replaceAll(RegExp(r'[()×\-/.,]+|\bx\b'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (explicitBrand.isNotEmpty) {
      final withoutRepeatedBrand = normalizedName
          .replaceAll(
            RegExp(
              r'(?<![a-z0-9ñ])' +
                  RegExp.escape(explicitBrand) +
                  r'(?![a-z0-9ñ])',
            ),
            ' ',
          )
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final effectiveLine = withoutRepeatedBrand.isNotEmpty
          ? withoutRepeatedBrand
          : normalizedName;
      return '$explicitBrand|$effectiveLine';
    }
    return normalizedName;
  }

  // ── 2. EVALUACIÓN PRINCIPAL EN LAS 3 PESTAÑAS ──────────────────────────────

  static HardwareCatalogAdvice evaluatePaint({
    required Iterable<Product> candidates,
    required CandidateUnitPriceResolver priceResolver,
    required double surfaceAreaM2,
    required int coats,
    required double formYieldM2PerLiter,
    required double formContainerLiters,
    required PaintYieldMode formYieldMode,
    String? surfaceContextNote,
    Product? selectedProduct,
    HardwareCalcTab? selectedProductInitialTab,
    bool allowMultiSizeCombo = true,
  }) {
    if (!surfaceAreaM2.isFinite ||
        surfaceAreaM2 <= 0 ||
        formYieldM2PerLiter <= 0 ||
        formContainerLiters <= 0 ||
        coats <= 0) {
      return HardwareCatalogAdvice.empty;
    }

    final currentCalc = HardwareCalculatorEngine.calculatePaint(
      surfaceAreaM2: surfaceAreaM2,
      coats: coats,
      yieldM2PerLiter: formYieldM2PerLiter,
      containerLiters: formContainerLiters,
      yieldMode: formYieldMode,
      surfaceContextNote: surfaceContextNote,
    );
    if (!currentCalc.isValid) return HardwareCatalogAdvice.empty;

    final parsedPaint = <_ParsedCandidate>[];
    for (final p in candidates) {
      final parsed = _parseCandidate(p);
      if (parsed != null && parsed.tab == HardwareCalcTab.paint) {
        parsedPaint.add(parsed);
      }
    }

    final parsedSelected =
        selectedProduct != null ? _parseCandidate(selectedProduct) : null;

    final targetSubfamily = parsedSelected?.paintSubfamily ??
        inferPaintSubfamily(
          selectedProduct?.name ?? '',
          yieldMode: formYieldMode,
          yieldM2PerLiter: formYieldM2PerLiter,
        );

    CatalogSingleSuggestion? evaluateSingle(_ParsedCandidate cand) {
      final cap = _toDouble(cand.config['container_liters'], 0);
      if (cap <= 0) return null;
      final candYield = _toDouble(
        cand.config['yield_m2_per_liter'],
        formYieldM2PerLiter,
      );
      final candMode = cand.config['yield_mode']?.toString() == 'final_total'
          ? PaintYieldMode.finalTotal
          : PaintYieldMode.perCoat;

      // Usar el rendimiento actual de pantalla si coincide el modo, para comparar manzanas con manzanas
      final effectiveYield =
          candMode == formYieldMode ? formYieldM2PerLiter : candYield;
      final sim = HardwareCalculatorEngine.calculatePaint(
        surfaceAreaM2: surfaceAreaM2,
        coats: coats,
        yieldM2PerLiter: effectiveYield,
        containerLiters: cap,
        yieldMode: formYieldMode,
        surfaceContextNote: surfaceContextNote,
      );
      if (!sim.isValid || sim.billingQuantity <= 0) return null;

      final uPrice = priceResolver(cand.product, sim.billingQuantity) ??
          cand.product.sellingPrice;
      if (uPrice <= 0) return null;
      final total =
          ProductPricingCalculator.roundMoney(uPrice * sim.billingQuantity);
      final capFmt = _fmtNum(cap);

      return CatalogSingleSuggestion(
        product: cand.product,
        tab: HardwareCalcTab.paint,
        billingQuantity: sim.billingQuantity,
        billingUnitLabel: sim.billingUnitLabel,
        unitPrice: uPrice,
        totalPrice: total,
        primaryMeasureValue: cap,
        measureChipLabel: '$capFmt L/Kg',
        quantitySummaryLabel:
            '${sim.containersNeeded} env. de ${capFmt}L',
        customDetailsNote: sim.customDetailsNote,
        hasEnoughStock: cand.product.stock + 1e-6 >= sim.billingQuantity,
      );
    }

    final compatibleParsed = parsedPaint
        .where((c) => c.paintSubfamily == targetSubfamily)
        .toList();
    if (parsedSelected != null &&
        parsedSelected.tab == HardwareCalcTab.paint &&
        parsedSelected.paintSubfamily == targetSubfamily &&
        !compatibleParsed.any((c) => c.product.id == parsedSelected.product.id)) {
      compatibleParsed.add(parsedSelected);
    }

    final evaluatedList = <CatalogSingleSuggestion>[];
    for (final c in compatibleParsed) {
      final s = evaluateSingle(c);
      if (s != null) evaluatedList.add(s);
    }

    // Ordenar candidatos por mejor costo total, priorizando misma marca si hay SKU elegido y stock disponible
    final selectedBrandKey = parsedSelected != null
        ? _resolveBrandGroupKey(selectedProduct!, HardwareCalcTab.paint)
        : null;

    evaluatedList.sort((a, b) {
      if (selectedBrandKey != null) {
        final aSameBrand = _resolveBrandGroupKey(a.product, HardwareCalcTab.paint) ==
            selectedBrandKey;
        final bSameBrand = _resolveBrandGroupKey(b.product, HardwareCalcTab.paint) ==
            selectedBrandKey;
        if (aSameBrand != bSameBrand &&
            (a.totalPrice - b.totalPrice).abs() < 1.0) {
          return aSameBrand ? -1 : 1;
        }
      }
      // Criterio mostrador pinturero: si dos opciones cuestan prácticamente lo mismo (<= 4% dif.),
      // priorizar llevar menos envases sueltos (ej. 1 env. de 4L sobre 3 latas de 1L).
      final minPrice = math.min(a.totalPrice, b.totalPrice);
      if (minPrice > 0 &&
          ((a.totalPrice - b.totalPrice).abs() / minPrice) <= 0.04 &&
          a.billingQuantity != b.billingQuantity &&
          math.max(a.billingQuantity, b.billingQuantity) >= 3) {
        return a.billingQuantity.compareTo(b.billingQuantity);
      }
      final priceCmp = a.totalPrice.compareTo(b.totalPrice);
      if (priceCmp != 0) return priceCmp;
      if (a.hasEnoughStock != b.hasEnoughStock) {
        return a.hasEnoughStock ? -1 : 1;
      }
      return b.product.salesCount.compareTo(a.product.salesCount);
    });

    // Escenario B: Sin producto seleccionado -> Top 3 del catálogo + mejor combo opcional
    if (selectedProduct == null) {
      final dedupByMeasureAndBrand = <CatalogSingleSuggestion>[];
      for (final item in evaluatedList) {
        if (dedupByMeasureAndBrand.length >= 3) break;
        dedupByMeasureAndBrand.add(item);
      }
      if (dedupByMeasureAndBrand.isNotEmpty) {
        final minPrice = dedupByMeasureAndBrand
            .map((e) => e.totalPrice)
            .reduce(math.min);
        for (var i = 0; i < dedupByMeasureAndBrand.length; i++) {
          if ((dedupByMeasureAndBrand[i].totalPrice - minPrice).abs() < 0.01) {
            dedupByMeasureAndBrand[i] =
                dedupByMeasureAndBrand[i].copyWith(isBestPrice: true);
            break;
          }
        }
      }

      final bestSingleTotal = dedupByMeasureAndBrand.isNotEmpty
          ? dedupByMeasureAndBrand.first.totalPrice
          : null;
      final combo = allowMultiSizeCombo
          ? _findBestPaintCombo(
              compatibleCandidates: compatibleParsed,
              priceResolver: priceResolver,
              totalLitersNeeded: currentCalc.totalLitersNeeded,
              surfaceAreaM2: surfaceAreaM2,
              coats: coats,
              yieldM2PerLiter: formYieldM2PerLiter,
              yieldMode: formYieldMode,
              surfaceContextNote: surfaceContextNote,
              referenceTotalToBeat: bestSingleTotal,
              preferredBrandKey: null,
            )
          : null;

      return HardwareCatalogAdvice(
        topCatalogMatches: dedupByMeasureAndBrand,
        betterPaintCombo: combo,
      );
    }

    // Escenario A: Hay un producto seleccionado -> detectar conflicto físico y/o mejor envase/combo
    SkuDimensionConflict? conflict;
    if (selectedProductInitialTab != null &&
        selectedProductInitialTab != HardwareCalcTab.paint) {
      conflict = SkuDimensionConflict(
        isTabMismatch: true,
        skuOriginalLabel: selectedProduct.name,
        formCurrentLabel: 'Pintura / Membrana',
        warningMessage:
            'El producto "${selectedProduct.name}" no pertenece a Pintura. Elegí una pintura del catálogo para cotizar litros reales.',
        matchingCatalogSku:
            evaluatedList.isNotEmpty ? evaluatedList.first : null,
      );
    } else if (parsedSelected != null && parsedSelected.hasExplicitMeasure) {
      final skuCap = _toDouble(parsedSelected.config['container_liters'], 0);
      if (skuCap > 0 && (skuCap - formContainerLiters).abs() > 0.05) {
        final matchingSize = evaluatedList.where((s) {
          final sameLine = selectedBrandKey == null ||
              _resolveBrandGroupKey(s.product, HardwareCalcTab.paint) ==
                  selectedBrandKey;
          return sameLine &&
              s.product.id != selectedProduct.id &&
              (s.primaryMeasureValue - formContainerLiters).abs() <= 0.05;
        }).toList();
        matchingSize.sort((a, b) => a.totalPrice.compareTo(b.totalPrice));
        conflict = SkuDimensionConflict(
          isTabMismatch: false,
          skuOriginalLabel: '${_fmtNum(skuCap)} L/Kg',
          formCurrentLabel: '${_fmtNum(formContainerLiters)} L/Kg',
          warningMessage:
              'Simulando envase de ${_fmtNum(formContainerLiters)} L/Kg, pero el SKU elegido es de ${_fmtNum(skuCap)} L/Kg.',
          matchingCatalogSku:
              matchingSize.isNotEmpty ? matchingSize.first : null,
        );
      }
    }

    // Evaluar el costo real usando la capacidad verdadera del SKU seleccionado
    final trueSkuCap = (parsedSelected != null && parsedSelected.hasExplicitMeasure)
        ? _toDouble(
            parsedSelected.config['container_liters'],
            formContainerLiters,
          )
        : formContainerLiters;
    final selectedTrueCalc = HardwareCalculatorEngine.calculatePaint(
      surfaceAreaM2: surfaceAreaM2,
      coats: coats,
      yieldM2PerLiter: formYieldM2PerLiter,
      containerLiters: trueSkuCap,
      yieldMode: formYieldMode,
      surfaceContextNote: surfaceContextNote,
    );
    final selectedUnitPrice =
        priceResolver(selectedProduct, selectedTrueCalc.billingQuantity) ??
            selectedProduct.sellingPrice;
    final selectedTrueTotal = ProductPricingCalculator.roundMoney(
      selectedUnitPrice * selectedTrueCalc.billingQuantity,
    );

    CatalogSingleSuggestion? betterSingle;
    // Con SKU de pintura elegido: exigir estrictamente misma marca, línea y color/tono
    // para jamás sugerir cambiar a otro color o acabado distinto.
    final otherCandidates = evaluatedList
        .where((s) => s.product.id != selectedProduct.id)
        .toList();

    final sameBrandBetter = otherCandidates.where((s) {
      final sameLine = selectedBrandKey != null &&
          _resolveBrandGroupKey(s.product, HardwareCalcTab.paint) ==
              selectedBrandKey;
      return sameLine && s.totalPrice < selectedTrueTotal - 1.0;
    }).toList();

    final isCrossTabSelection = selectedProductInitialTab != null &&
        selectedProductInitialTab != HardwareCalcTab.paint;
    final bestPool = isCrossTabSelection
        ? otherCandidates
            .where((s) => s.totalPrice < selectedTrueTotal - 1.0)
            .toList()
        : sameBrandBetter;

    if (bestPool.isNotEmpty) {
      final winner = bestPool.first;
      betterSingle = winner.copyWith(
        savingsAmount:
            ProductPricingCalculator.roundMoney(selectedTrueTotal - winner.totalPrice),
        isBestPrice: true,
      );
    }

    final referenceForCombo = betterSingle != null
        ? math.min(selectedTrueTotal, betterSingle.totalPrice)
        : selectedTrueTotal;

    final combo = allowMultiSizeCombo
        ? _findBestPaintCombo(
            compatibleCandidates: compatibleParsed,
            priceResolver: priceResolver,
            totalLitersNeeded: currentCalc.totalLitersNeeded,
            surfaceAreaM2: surfaceAreaM2,
            coats: coats,
            yieldM2PerLiter: formYieldM2PerLiter,
            yieldMode: formYieldMode,
            surfaceContextNote: surfaceContextNote,
            referenceTotalToBeat: referenceForCombo,
            preferredBrandKey: selectedBrandKey,
          )
        : null;

    String? surplusHint;
    final surplusLiters =
        selectedTrueCalc.totalLitersDelivered - selectedTrueCalc.totalLitersNeeded;
    if (betterSingle == null &&
        combo == null &&
        trueSkuCap >= 10 &&
        surplusLiters >= trueSkuCap * 0.55) {
      surplusHint =
          'Necesita ${_fmtNum(selectedTrueCalc.totalLitersNeeded)} L y este envase entrega ${_fmtNum(selectedTrueCalc.totalLitersDelivered)} L (sobran ${_fmtNum(surplusLiters)} L).';
    }

    return HardwareCatalogAdvice(
      skuConflict: conflict,
      betterSingleAlternative: betterSingle,
      betterPaintCombo: combo,
      excessiveSurplusHint: surplusHint,
    );
  }

  static PaintComboSuggestion? _findBestPaintCombo({
    required List<_ParsedCandidate> compatibleCandidates,
    required CandidateUnitPriceResolver priceResolver,
    required double totalLitersNeeded,
    required double surfaceAreaM2,
    required int coats,
    required double yieldM2PerLiter,
    required PaintYieldMode yieldMode,
    required String? surfaceContextNote,
    required double? referenceTotalToBeat,
    required String? preferredBrandKey,
  }) {
    if (totalLitersNeeded <= 1.05 || compatibleCandidates.length < 2) {
      return null;
    }

    // Agrupar por línea/marca para jamás mezclar marcas o colores distintos en un combo
    final byBrand = <String, List<_ParsedCandidate>>{};
    for (final c in compatibleCandidates) {
      byBrand.putIfAbsent(c.brandGroupKey, () => []).add(c);
    }

    PaintComboSuggestion? bestCombo;

    for (final entry in byBrand.entries) {
      if (preferredBrandKey != null && entry.key != preferredBrandKey) {
        continue;
      }

      // Elegir el SKU más económico por cada capacidad distinta dentro de la misma línea
      final bestByCap = <String, _ParsedCandidate>{};
      for (final c in entry.value) {
        final cap = _toDouble(c.config['container_liters'], 0);
        if (cap <= 0) continue;
        final capKey = cap.toStringAsFixed(2);
        final prev = bestByCap[capKey];
        if (prev == null || c.product.sellingPrice < prev.product.sellingPrice) {
          bestByCap[capKey] = c;
        }
      }

      final sizes = bestByCap.values.toList()
        ..sort((a, b) => _toDouble(b.config['container_liters'], 0)
            .compareTo(_toDouble(a.config['container_liters'], 0)));

      if (sizes.length < 2) continue;

      for (var i = 0; i < sizes.length; i++) {
        for (var j = i + 1; j < sizes.length; j++) {
          final big = sizes[i];
          final small = sizes[j];
          final capBig = _toDouble(big.config['container_liters'], 0);
          final capSmall = _toDouble(small.config['container_liters'], 0);
          if (capBig <= capSmall + 0.1 || capSmall <= 0) continue;

          final maxBigCount = (totalLitersNeeded / capBig).floor();
          if (maxBigCount < 1 || maxBigCount > 25) continue;

          for (var qtyBig = 1; qtyBig <= maxBigCount; qtyBig++) {
            final remaining = totalLitersNeeded - (qtyBig * capBig);
            if (remaining <= 1e-6) continue;
            final qtySmall = ((remaining - 1e-9) / capSmall).ceil();
            if (qtySmall < 1 || qtySmall > 10) continue;

            final delivered = (qtyBig * capBig) + (qtySmall * capSmall);
            final unitBig = priceResolver(big.product, qtyBig.toDouble()) ??
                big.product.sellingPrice;
            final unitSmall =
                priceResolver(small.product, qtySmall.toDouble()) ??
                    small.product.sellingPrice;
            if (unitBig <= 0 || unitSmall <= 0) continue;

            final subBig =
                ProductPricingCalculator.roundMoney(unitBig * qtyBig);
            final subSmall =
                ProductPricingCalculator.roundMoney(unitSmall * qtySmall);
            final comboTotal =
                ProductPricingCalculator.roundMoney(subBig + subSmall);

            if (referenceTotalToBeat != null) {
              final minSaving = math.max(300.0, referenceTotalToBeat * 0.04);
              if (comboTotal > referenceTotalToBeat - minSaving) {
                continue;
              }
            }

            if (bestCombo == null ||
                comboTotal < bestCombo.totalPrice - 0.01 ||
                ((comboTotal - bestCombo.totalPrice).abs() <= 0.01 &&
                    delivered < bestCombo.totalLitersDelivered)) {
              final areaStr = _fmtNum(surfaceAreaM2);
              final needStr = _fmtNum(totalLitersNeeded);
              final capBigStr = _fmtNum(capBig);
              final capSmallStr = _fmtNum(capSmall);
              final ctxPart = (surfaceContextNote != null &&
                      surfaceContextNote.trim().isNotEmpty)
                  ? ' (${surfaceContextNote.trim()})'
                  : '';
              final modePart = yieldMode == PaintYieldMode.finalTotal
                  ? 'rend. final ${_fmtNum(yieldM2PerLiter)} m2/L'
                  : '$coats ${coats == 1 ? "mano" : "manos"}';
              final formulaAscii =
                  '${qtyBig}x${capBigStr}L + ${qtySmall}x${capSmallStr}L';

              bestCombo = PaintComboSuggestion(
                primaryLeg: PaintComboLeg(
                  product: big.product,
                  containersCount: qtyBig,
                  containerLiters: capBig,
                  unitPrice: unitBig,
                  subtotal: subBig,
                  customDetailsNote:
                      'Cálculo Pintura$ctxPart [Combo $formulaAscii]: $qtyBig env. de ${capBigStr}L/Kg (p/ $areaStr m2 - necesita ${needStr}L - $modePart)',
                ),
                secondaryLeg: PaintComboLeg(
                  product: small.product,
                  containersCount: qtySmall,
                  containerLiters: capSmall,
                  unitPrice: unitSmall,
                  subtotal: subSmall,
                  customDetailsNote:
                      'Cálculo Pintura$ctxPart [Combo $formulaAscii]: $qtySmall env. de ${capSmallStr}L/Kg (complemento p/ $areaStr m2 - necesita ${needStr}L)',
                ),
                totalLitersNeeded: totalLitersNeeded,
                totalLitersDelivered: delivered,
                totalPrice: comboTotal,
                savingsAmount: referenceTotalToBeat != null
                    ? ProductPricingCalculator.roundMoney(
                        referenceTotalToBeat - comboTotal,
                      )
                    : 0,
                shortFormulaLabel:
                    '$qtyBig×${capBigStr}L + $qtySmall×${capSmallStr}L',
              );
            }
          }
        }
      }
    }

    return bestCombo;
  }

  static HardwareCatalogAdvice evaluateRoof({
    required Iterable<Product> candidates,
    required CandidateUnitPriceResolver priceResolver,
    required RoofInputMode inputMode,
    required double roofWidthM,
    required double roofSlopeLengthM,
    required double directAreaM2,
    required double wastePercent,
    required double formNominalWidthM,
    required double formUsefulWidthM,
    required double formSheetLengthM,
    required double longitudinalOverlapM,
    required RoofPricingMode formPricingMode,
    Product? selectedProduct,
    HardwareCalcTab? selectedProductInitialTab,
  }) {
    final parsedRoof = <_ParsedCandidate>[];
    for (final p in candidates) {
      final parsed = _parseCandidate(p);
      if (parsed != null && parsed.tab == HardwareCalcTab.roof) {
        parsedRoof.add(parsed);
      }
    }

    final parsedSelected =
        selectedProduct != null ? _parseCandidate(selectedProduct) : null;
    final targetSubfamily = parsedSelected?.roofSubfamily ??
        inferRoofSubfamily(selectedProduct?.name ?? '');

    final slopes = inputMode == RoofInputMode.gableTwoSlopes ? 2 : 1;

    RoofCalculationResult runSim({
      required double nomW,
      required double useW,
      required double lenM,
      required RoofPricingMode mode,
    }) {
      if (inputMode == RoofInputMode.directM2) {
        return HardwareCalculatorEngine.calculateRoofByArea(
          targetAreaM2: directAreaM2,
          sheetNominalWidthM: nomW,
          sheetUsefulWidthM: useW,
          sheetLengthM: lenM,
          wastePercent: wastePercent,
          pricingMode: mode,
        );
      }
      return HardwareCalculatorEngine.calculateRoof(
        roofWidthM: roofWidthM,
        roofSlopeLengthM: roofSlopeLengthM,
        sheetNominalWidthM: nomW,
        sheetUsefulWidthM: useW,
        sheetLengthM: lenM,
        longitudinalOverlapM: longitudinalOverlapM,
        pricingMode: mode,
        slopesCount: slopes,
      );
    }

    final currentFormSim = runSim(
      nomW: formNominalWidthM,
      useW: formUsefulWidthM,
      lenM: formSheetLengthM,
      mode: formPricingMode,
    );
    if (!currentFormSim.isValid) return HardwareCatalogAdvice.empty;

    final evaluated = <CatalogSingleSuggestion>[];
    for (final cand in parsedRoof) {
      if (selectedProduct != null && cand.roofSubfamily != targetSubfamily) {
        continue;
      }
      final lenM = _toDouble(cand.config['length_m'], 0);
      if (lenM <= 0) continue;
      final nomW = _toDouble(cand.config['nominal_width_m'], formNominalWidthM);
      final useW = _toDouble(cand.config['useful_width_m'], formUsefulWidthM);
      final pmRaw = cand.config['pricing_mode']?.toString() ?? 'per_sheet';
      final mode = pmRaw == 'per_linear_meter'
          ? RoofPricingMode.perLinearMeter
          : (pmRaw == 'per_m2' ? RoofPricingMode.perM2 : RoofPricingMode.perSheet);

      final sim = runSim(nomW: nomW, useW: useW, lenM: lenM, mode: mode);
      if (!sim.isValid || sim.billingQuantity <= 0) continue;
      final uPrice = priceResolver(cand.product, sim.billingQuantity) ??
          cand.product.sellingPrice;
      if (uPrice <= 0) continue;
      final total =
          ProductPricingCalculator.roundMoney(uPrice * sim.billingQuantity);
      final lenFmt = _fmtNum(lenM);

      evaluated.add(
        CatalogSingleSuggestion(
          product: cand.product,
          tab: HardwareCalcTab.roof,
          billingQuantity: sim.billingQuantity,
          billingUnitLabel: sim.billingUnitLabel,
          unitPrice: uPrice,
          totalPrice: total,
          primaryMeasureValue: lenM,
          measureChipLabel: '${lenFmt}m',
          quantitySummaryLabel:
              '${sim.totalSheetsNeeded} ${sim.totalSheetsNeeded == 1 ? "chapa" : "chapas"} de ${lenFmt}m',
          customDetailsNote: sim.customDetailsNote,
          hasEnoughStock: cand.product.stock + 1e-6 >= sim.billingQuantity,
          avoidsJoints:
              inputMode != RoofInputMode.directM2 && sim.rowsAlongSlope == 1,
        ),
      );
    }

    evaluated.sort((a, b) {
      final priceCmp = a.totalPrice.compareTo(b.totalPrice);
      if (priceCmp != 0) return priceCmp;
      if (a.avoidsJoints != b.avoidsJoints) return a.avoidsJoints ? -1 : 1;
      if (a.hasEnoughStock != b.hasEnoughStock) {
        return a.hasEnoughStock ? -1 : 1;
      }
      return b.product.salesCount.compareTo(a.product.salesCount);
    });

    if (selectedProduct == null) {
      final top = evaluated.take(3).toList();
      if (top.isNotEmpty) {
        top[0] = top[0].copyWith(isBestPrice: true);
      }
      return HardwareCatalogAdvice(topCatalogMatches: top);
    }

    SkuDimensionConflict? conflict;
    if (selectedProductInitialTab != null &&
        selectedProductInitialTab != HardwareCalcTab.roof) {
      conflict = SkuDimensionConflict(
        isTabMismatch: true,
        skuOriginalLabel: selectedProduct.name,
        formCurrentLabel: 'Chapas / Techos',
        warningMessage:
            'El producto "${selectedProduct.name}" no pertenece a Chapas / Techos.',
        matchingCatalogSku: evaluated.isNotEmpty ? evaluated.first : null,
      );
    } else if (parsedSelected != null && parsedSelected.hasExplicitMeasure) {
      final skuMode = parsedSelected.config['pricing_mode']?.toString() ?? 'per_sheet';
      final skuLen = _toDouble(parsedSelected.config['length_m'], 0);
      if (skuMode == 'per_sheet' &&
          skuLen > 0 &&
          (skuLen - formSheetLengthM).abs() > 0.05) {
        final matching = evaluated.where((s) {
          return s.product.id != selectedProduct.id &&
              (s.primaryMeasureValue - formSheetLengthM).abs() <= 0.05;
        }).toList();
        conflict = SkuDimensionConflict(
          isTabMismatch: false,
          skuOriginalLabel: '${_fmtNum(skuLen)}m',
          formCurrentLabel: '${_fmtNum(formSheetLengthM)}m',
          warningMessage:
              'Simulando chapas de ${_fmtNum(formSheetLengthM)}m, pero el SKU elegido es de ${_fmtNum(skuLen)}m.',
          matchingCatalogSku: matching.isNotEmpty ? matching.first : null,
        );
      }
    }

    final trueSkuLen = (parsedSelected != null && parsedSelected.hasExplicitMeasure)
        ? _toDouble(parsedSelected.config['length_m'], formSheetLengthM)
        : formSheetLengthM;
    final selectedTrueSim = runSim(
      nomW: formNominalWidthM,
      useW: formUsefulWidthM,
      lenM: trueSkuLen,
      mode: formPricingMode,
    );
    final selUnitPrice =
        priceResolver(selectedProduct, selectedTrueSim.billingQuantity) ??
            selectedProduct.sellingPrice;
    final selectedTrueTotal = ProductPricingCalculator.roundMoney(
      selUnitPrice * selectedTrueSim.billingQuantity,
    );

    CatalogSingleSuggestion? better;
    for (final s in evaluated) {
      if (s.product.id == selectedProduct.id) continue;
      final savesMoney = s.totalPrice < selectedTrueTotal - 1.0;
      final eliminatesJointsAtSameCost =
          inputMode != RoofInputMode.directM2 &&
              selectedTrueSim.rowsAlongSlope > 1 &&
              s.avoidsJoints &&
              s.totalPrice <= selectedTrueTotal + 1.0;
      if (savesMoney || eliminatesJointsAtSameCost) {
        better = s.copyWith(
          savingsAmount: math.max(
            0,
            ProductPricingCalculator.roundMoney(selectedTrueTotal - s.totalPrice),
          ),
          isBestPrice: true,
        );
        break;
      }
    }

    return HardwareCatalogAdvice(
      skuConflict: conflict,
      betterSingleAlternative: better,
    );
  }

  static HardwareCatalogAdvice evaluateWood({
    required Iterable<Product> candidates,
    required CandidateUnitPriceResolver priceResolver,
    required double targetAreaM2,
    required double wastePercent,
    required String formInchPreset,
    required double formNominalWidthM,
    required double formUsefulWidthM,
    required double formBoardLengthM,
    required WoodPricingMode formPricingMode,
    required M2BillingBasis formM2Basis,
    required int formBoardsPerPack,
    required bool formRoundToFullPack,
    Product? selectedProduct,
    HardwareCalcTab? selectedProductInitialTab,
  }) {
    if (!targetAreaM2.isFinite || targetAreaM2 <= 0) {
      return HardwareCatalogAdvice.empty;
    }

    final parsedWood = <_ParsedCandidate>[];
    for (final p in candidates) {
      final parsed = _parseCandidate(p);
      if (parsed != null && parsed.tab == HardwareCalcTab.wood) {
        parsedWood.add(parsed);
      }
    }

    final parsedSelected =
        selectedProduct != null ? _parseCandidate(selectedProduct) : null;
    final targetSubfamily = parsedSelected?.woodSubfamily ??
        WoodSubfamily.claddingDeck;

    final evaluated = <CatalogSingleSuggestion>[];
    for (final cand in parsedWood) {
      if (selectedProduct != null) {
        if (cand.woodSubfamily != targetSubfamily) continue;
      } else {
        // Sin SKU elegido, no sugerir tirantes/alfajías estructurales para cubrir m² de machimbre
        if (cand.woodSubfamily == WoodSubfamily.structuralBeam) continue;
      }

      final candPreset = cand.config['inch_preset']?.toString() ?? '4';
      if (formInchPreset != 'custom' && candPreset != formInchPreset) {
        continue;
      }

      final nomW = _toDouble(cand.config['nominal_width_m'], formNominalWidthM);
      final useW = _toDouble(cand.config['useful_width_m'], formUsefulWidthM);
      final lenM = _toDouble(cand.config['length_m'], formBoardLengthM);
      final packSize =
          (cand.config['boards_per_pack'] as num?)?.toInt() ?? formBoardsPerPack;
      final pmRaw = cand.config['pricing_mode']?.toString() ?? 'per_board';
      final mode = pmRaw == 'per_m2'
          ? WoodPricingMode.perM2
          : (pmRaw == 'per_linear_meter'
              ? WoodPricingMode.perLinearMeter
              : (pmRaw == 'per_pack'
                  ? WoodPricingMode.perPack
                  : WoodPricingMode.perBoard));

      final sim = HardwareCalculatorEngine.calculateWood(
        targetAreaM2: targetAreaM2,
        nominalWidthM: nomW,
        usefulWidthM: useW,
        boardLengthM: lenM,
        wastePercent: wastePercent,
        pricingMode: mode,
        m2BillingBasis: formM2Basis,
        boardsPerPack: packSize,
        roundToFullPack: formRoundToFullPack,
        inchLabel: candPreset != 'custom' ? candPreset : null,
      );
      if (!sim.isValid || sim.billingQuantity <= 0) continue;

      final uPrice = priceResolver(cand.product, sim.billingQuantity) ??
          cand.product.sellingPrice;
      if (uPrice <= 0) continue;
      final total =
          ProductPricingCalculator.roundMoney(uPrice * sim.billingQuantity);
      final lenFmt = _fmtNum(lenM);

      evaluated.add(
        CatalogSingleSuggestion(
          product: cand.product,
          tab: HardwareCalcTab.wood,
          billingQuantity: sim.billingQuantity,
          billingUnitLabel: sim.billingUnitLabel,
          unitPrice: uPrice,
          totalPrice: total,
          primaryMeasureValue: lenM,
          measureChipLabel: '${lenFmt}m',
          quantitySummaryLabel:
              '${sim.totalBoardsDelivered} tablas de ${lenFmt}m',
          customDetailsNote: sim.customDetailsNote,
          hasEnoughStock: cand.product.stock + 1e-6 >= sim.billingQuantity,
        ),
      );
    }

    evaluated.sort((a, b) {
      final priceCmp = a.totalPrice.compareTo(b.totalPrice);
      if (priceCmp != 0) return priceCmp;
      if (a.hasEnoughStock != b.hasEnoughStock) {
        return a.hasEnoughStock ? -1 : 1;
      }
      return b.product.salesCount.compareTo(a.product.salesCount);
    });

    if (selectedProduct == null) {
      final top = evaluated.take(3).toList();
      if (top.isNotEmpty) {
        top[0] = top[0].copyWith(isBestPrice: true);
      }
      return HardwareCatalogAdvice(topCatalogMatches: top);
    }

    SkuDimensionConflict? conflict;
    if (selectedProductInitialTab != null &&
        selectedProductInitialTab != HardwareCalcTab.wood) {
      conflict = SkuDimensionConflict(
        isTabMismatch: true,
        skuOriginalLabel: selectedProduct.name,
        formCurrentLabel: 'Machimbre / Maderas',
        warningMessage:
            'El producto "${selectedProduct.name}" no pertenece a Maderas.',
        matchingCatalogSku: evaluated.isNotEmpty ? evaluated.first : null,
      );
    } else if (parsedSelected != null && parsedSelected.hasExplicitMeasure) {
      final skuMode = parsedSelected.config['pricing_mode']?.toString() ?? 'per_board';
      final skuLen = _toDouble(parsedSelected.config['length_m'], 0);
      final skuPreset = parsedSelected.config['inch_preset']?.toString() ?? '';
      final lengthChanged = (skuMode == 'per_board' || skuMode == 'per_pack') &&
          skuLen > 0 &&
          (skuLen - formBoardLengthM).abs() > 0.05;
      final inchChanged = skuPreset.isNotEmpty &&
          skuPreset != 'custom' &&
          formInchPreset != 'custom' &&
          skuPreset != formInchPreset;

      if (lengthChanged || inchChanged) {
        final matching = evaluated.where((s) {
          return s.product.id != selectedProduct.id &&
              (s.primaryMeasureValue - formBoardLengthM).abs() <= 0.05;
        }).toList();
        final skuDesc = '${skuPreset.isNotEmpty ? '$skuPreset" × ' : ''}${_fmtNum(skuLen)}m';
        final formDesc = '${formInchPreset != 'custom' ? '$formInchPreset" × ' : ''}${_fmtNum(formBoardLengthM)}m';
        conflict = SkuDimensionConflict(
          isTabMismatch: false,
          skuOriginalLabel: skuDesc,
          formCurrentLabel: formDesc,
          warningMessage:
              'Simulando medida $formDesc, pero el SKU elegido es $skuDesc.',
          matchingCatalogSku: matching.isNotEmpty ? matching.first : null,
        );
      }
    }

    final trueLen = (parsedSelected != null && parsedSelected.hasExplicitMeasure)
        ? _toDouble(parsedSelected.config['length_m'], formBoardLengthM)
        : formBoardLengthM;
    final trueNomW = (parsedSelected != null && parsedSelected.hasExplicitMeasure)
        ? _toDouble(parsedSelected.config['nominal_width_m'], formNominalWidthM)
        : formNominalWidthM;
    final trueUseW = (parsedSelected != null && parsedSelected.hasExplicitMeasure)
        ? _toDouble(parsedSelected.config['useful_width_m'], formUsefulWidthM)
        : formUsefulWidthM;

    final selectedTrueSim = HardwareCalculatorEngine.calculateWood(
      targetAreaM2: targetAreaM2,
      nominalWidthM: trueNomW,
      usefulWidthM: trueUseW,
      boardLengthM: trueLen,
      wastePercent: wastePercent,
      pricingMode: formPricingMode,
      m2BillingBasis: formM2Basis,
      boardsPerPack: formBoardsPerPack,
      roundToFullPack: formRoundToFullPack,
      inchLabel: formInchPreset != 'custom' ? formInchPreset : null,
    );
    final selUnitPrice =
        priceResolver(selectedProduct, selectedTrueSim.billingQuantity) ??
            selectedProduct.sellingPrice;
    final selectedTrueTotal = ProductPricingCalculator.roundMoney(
      selUnitPrice * selectedTrueSim.billingQuantity,
    );

    CatalogSingleSuggestion? better;
    for (final s in evaluated) {
      if (s.product.id == selectedProduct.id) continue;
      if (s.totalPrice < selectedTrueTotal - 1.0) {
        better = s.copyWith(
          savingsAmount:
              ProductPricingCalculator.roundMoney(selectedTrueTotal - s.totalPrice),
          isBestPrice: true,
        );
        break;
      }
    }

    return HardwareCatalogAdvice(
      skuConflict: conflict,
      betterSingleAlternative: better,
    );
  }

  static double _toDouble(dynamic val, double fallback) {
    if (val is num) return val.toDouble();
    if (val != null) return double.tryParse(val.toString()) ?? fallback;
    return fallback;
  }

  static String _fmtNum(double val, {int decimals = 2}) {
    if ((val - val.roundToDouble()).abs() < 0.005) {
      return val.round().toString();
    }
    return val
        .toStringAsFixed(decimals)
        .replaceAll(RegExp(r'0+$'), '')
        .replaceAll(RegExp(r'\.$'), '');
  }
}
