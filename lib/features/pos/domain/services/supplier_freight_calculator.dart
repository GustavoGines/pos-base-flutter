import 'product_pricing_calculator.dart';

/// Modo de carga del costo de flete / envío cobrado por el proveedor.
enum SupplierFreightInputMode {
  /// Monto fijo por cada unidad vendida (`$ / u`).
  perUnit,

  /// Monto total del envío / bulto dividido entre la cantidad de la línea (`$ Total ÷ Cant.`).
  totalBatch,

  /// Porcentaje adicional sobre el costo base de lista (`+% Costo`).
  percentOfCost,
}

/// Cómo impacta la suba de costo (o flete de proveedor) sobre el Precio de Venta al cliente.
enum SupplierFreightPriceImpact {
  /// Mantiene intacto el Precio de Venta al público (absorbe el flete en el margen).
  absorb,

  /// Traslada exactamente el mismo monto `$` unitario al Precio de Venta (`Precio + Flete/u`).
  passThroughExact,

  /// Recalcula el Precio de Venta conservando el porcentaje de margen sobre `Costo + Flete`.
  keepMargin,
}

class SupplierLineFreightResult {
  final double unitFreight;
  final double totalLineFreight;
  final double effectiveUnitCost;
  final double effectiveUnitPrice;
  final double effectiveLineSubtotal;
  final double? exactManualSubtotal;
  final double resultingMarginPct;

  const SupplierLineFreightResult({
    required this.unitFreight,
    required this.totalLineFreight,
    required this.effectiveUnitCost,
    required this.effectiveUnitPrice,
    required this.effectiveLineSubtotal,
    required this.exactManualSubtotal,
    required this.resultingMarginPct,
  });
}

class SupplierGlobalFreightItemInput {
  final int index;
  final double quantity;
  final double baseUnitCost;
  final double baseLineSubtotal;
  final bool isService;

  const SupplierGlobalFreightItemInput({
    required this.index,
    required this.quantity,
    required this.baseUnitCost,
    required this.baseLineSubtotal,
    this.isService = false,
  });
}

class SupplierGlobalFreightAllocation {
  final int index;
  final double allocatedTotalFreight;
  final double newUnitCost;
  final double newUnitPrice;
  final double newLineSubtotal;
  final double? exactManualSubtotal;

  const SupplierGlobalFreightAllocation({
    required this.index,
    required this.allocatedTotalFreight,
    required this.newUnitCost,
    required this.newUnitPrice,
    required this.newLineSubtotal,
    required this.exactManualSubtotal,
  });
}

class SupplierFreightCalculator {
  const SupplierFreightCalculator._();

  static double roundMoney(double value) =>
      ProductPricingCalculator.roundMoney(value);

  /// Calcula el flete unitario, nuevo costo efectivo, nuevo precio de venta y margen resultante
  /// para una línea individual del carrito.
  static SupplierLineFreightResult calculateLineFreight({
    required double baseUnitCost,
    required double anchorSellingPrice,
    required double quantity,
    required SupplierFreightInputMode inputMode,
    required double rawInputValue,
    required SupplierFreightPriceImpact priceImpact,
    double? referenceMarginPct,
  }) {
    final safeBaseCost = baseUnitCost < 0 ? 0.0 : baseUnitCost;
    final safeAnchorPrice = anchorSellingPrice < 0 ? 0.0 : anchorSellingPrice;
    final safeQty = quantity > 0 ? quantity : 1.0;
    final safeInput = rawInputValue < 0 ? 0.0 : rawInputValue;

    double unitFreight = 0.0;
    double totalLineFreight = 0.0;

    if (safeInput > 0) {
      switch (inputMode) {
        case SupplierFreightInputMode.perUnit:
          unitFreight = roundMoney(safeInput);
          totalLineFreight = roundMoney(unitFreight * safeQty);
          break;
        case SupplierFreightInputMode.totalBatch:
          totalLineFreight = roundMoney(safeInput);
          unitFreight = roundMoney(safeInput / safeQty);
          break;
        case SupplierFreightInputMode.percentOfCost:
          unitFreight = safeBaseCost > 0
              ? roundMoney(safeBaseCost * (safeInput / 100.0))
              : 0.0;
          totalLineFreight = roundMoney(unitFreight * safeQty);
          break;
      }
    }

    final effectiveUnitCost = roundMoney(safeBaseCost + unitFreight);

    double effectiveUnitPrice = roundMoney(safeAnchorPrice);
    double effectiveLineSubtotal = roundMoney(effectiveUnitPrice * safeQty);
    double? exactManualSubtotal;

    if (totalLineFreight > 0.004 || unitFreight > 0.004) {
      switch (priceImpact) {
        case SupplierFreightPriceImpact.absorb:
          effectiveUnitPrice = roundMoney(safeAnchorPrice);
          effectiveLineSubtotal = roundMoney(effectiveUnitPrice * safeQty);
          break;

        case SupplierFreightPriceImpact.passThroughExact:
          if (inputMode == SupplierFreightInputMode.totalBatch) {
            final targetSub =
                roundMoney((safeAnchorPrice * safeQty) + totalLineFreight);
            effectiveUnitPrice = roundMoney(targetSub / safeQty);
            final recomputed = roundMoney(effectiveUnitPrice * safeQty);
            final maxTol =
                (0.02 * safeQty.abs()) > 0.05 ? (0.02 * safeQty.abs()) : 0.05;
            if ((targetSub - recomputed).abs() >= 0.005 &&
                (targetSub - recomputed).abs() <= maxTol + 0.001) {
              effectiveLineSubtotal = targetSub;
              exactManualSubtotal = targetSub;
            } else {
              effectiveLineSubtotal = recomputed;
            }
          } else {
            effectiveUnitPrice = roundMoney(safeAnchorPrice + unitFreight);
            effectiveLineSubtotal = roundMoney(effectiveUnitPrice * safeQty);
          }
          break;

        case SupplierFreightPriceImpact.keepMargin:
          final canComputeBaseMargin =
              referenceMarginPct != null || (safeBaseCost > 0.004 && safeAnchorPrice > 0);
          final baseMargin = referenceMarginPct ??
              ((safeBaseCost > 0.004 && safeAnchorPrice > 0)
                  ? (((safeAnchorPrice - safeBaseCost) / safeBaseCost) * 100.0)
                  : 0.0);
          if (canComputeBaseMargin && effectiveUnitCost > 0 && baseMargin > -100.0) {
            effectiveUnitPrice =
                roundMoney(effectiveUnitCost * (1.0 + (baseMargin / 100.0)));
          } else {
            effectiveUnitPrice = roundMoney(safeAnchorPrice + unitFreight);
          }
          effectiveLineSubtotal = roundMoney(effectiveUnitPrice * safeQty);
          break;
      }
    }

    final effectiveComparePrice = exactManualSubtotal != null
        ? (exactManualSubtotal / safeQty)
        : effectiveUnitPrice;
    final resultingMarginPct =
        (effectiveUnitCost > 0 && effectiveComparePrice > 0)
            ? (((effectiveComparePrice - effectiveUnitCost) /
                    effectiveUnitCost) *
                100.0)
            : 0.0;

    return SupplierLineFreightResult(
      unitFreight: unitFreight,
      totalLineFreight: totalLineFreight,
      effectiveUnitCost: effectiveUnitCost,
      effectiveUnitPrice: effectiveUnitPrice,
      effectiveLineSubtotal: effectiveLineSubtotal,
      exactManualSubtotal: exactManualSubtotal,
      resultingMarginPct: resultingMarginPct,
    );
  }

  /// Prorratea un costo global de flete de proveedor entre los ítems elegibles del carrito
  /// cerrando al centavo exacto en la última línea elegible.
  ///
  /// - Prioriza prorratear sobre productos físicos (`!isService`); si el carrito solo tiene
  ///   servicios, reparte entre todas las líneas con cantidad > 0.
  /// - Pondera por costo total de línea (`baseUnitCost * qty`) cuando todas las líneas elegibles
  ///   tienen costo > 0; de lo contrario pondera por `baseLineSubtotal` (o partes iguales).
  static List<SupplierGlobalFreightAllocation> prorateGlobalFreight({
    required List<SupplierGlobalFreightItemInput> items,
    required double totalFreightAmount,
    required bool passToCustomer,
  }) {
    final cleanTotal = roundMoney(totalFreightAmount);
    if (cleanTotal <= 0.004 || items.isEmpty) {
      return const [];
    }

    final nonService =
        items.where((it) => !it.isService && it.quantity > 0).toList();
    final eligible = nonService.isNotEmpty
        ? nonService
        : items.where((it) => it.quantity > 0).toList();
    if (eligible.isEmpty) {
      return const [];
    }

    final allHaveCost = eligible.every((it) => it.baseUnitCost > 0.004);
    final totalCostWeight = eligible.fold<double>(
      0.0,
      (sum, it) => sum + (it.baseUnitCost * it.quantity),
    );
    final totalRevenueWeight = eligible.fold<double>(
      0.0,
      (sum, it) => sum + (it.baseLineSubtotal > 0 ? it.baseLineSubtotal : 0.0),
    );

    final totalCents = (cleanTotal * 100).round();
    int distributedCents = 0;
    final allocations = <SupplierGlobalFreightAllocation>[];

    for (int i = 0; i < eligible.length; i++) {
      final item = eligible[i];
      int shareCents;
      if (i == eligible.length - 1) {
        shareCents = totalCents - distributedCents;
      } else {
        double ratio;
        if (allHaveCost && totalCostWeight > 0.009) {
          ratio = (item.baseUnitCost * item.quantity) / totalCostWeight;
        } else if (totalRevenueWeight > 0.009) {
          ratio = (item.baseLineSubtotal > 0 ? item.baseLineSubtotal : 0.0) /
              totalRevenueWeight;
        } else {
          ratio = 1.0 / eligible.length;
        }
        shareCents = (totalCents * ratio).round();
        if (shareCents < 0) shareCents = 0;
        if (distributedCents + shareCents > totalCents) {
          shareCents = totalCents - distributedCents;
        }
        distributedCents += shareCents;
      }

      final lineFreight = shareCents / 100.0;
      final qty = item.quantity;
      final unitFreightAdd = roundMoney(lineFreight / qty);
      final newUnitCost = roundMoney(item.baseUnitCost + unitFreightAdd);

      final baseUnitPrice = roundMoney(item.baseLineSubtotal / qty);
      double newUnitPrice = baseUnitPrice;
      double newLineSubtotal = roundMoney(item.baseLineSubtotal);
      double? exactManualSubtotal;

      if (passToCustomer && lineFreight > 0.004) {
        final targetSubtotal = roundMoney(item.baseLineSubtotal + lineFreight);
        newUnitPrice = roundMoney(targetSubtotal / qty);
        final recomputedSub = roundMoney(newUnitPrice * qty);
        final maxTol = (0.02 * qty.abs()) > 0.05 ? (0.02 * qty.abs()) : 0.05;
        if ((targetSubtotal - recomputedSub).abs() >= 0.005 &&
            (targetSubtotal - recomputedSub).abs() <= maxTol + 0.001) {
          newLineSubtotal = targetSubtotal;
          exactManualSubtotal = targetSubtotal;
        } else {
          newLineSubtotal = recomputedSub;
        }
      }

      allocations.add(
        SupplierGlobalFreightAllocation(
          index: item.index,
          allocatedTotalFreight: lineFreight,
          newUnitCost: newUnitCost,
          newUnitPrice: newUnitPrice,
          newLineSubtotal: newLineSubtotal,
          exactManualSubtotal: exactManualSubtotal,
        ),
      );
    }

    return allocations;
  }
}
