import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend_desktop/core/utils/currency_formatter.dart';
import 'package:frontend_desktop/features/pos/domain/entities/cart_item.dart';
import 'package:frontend_desktop/features/pos/domain/services/supplier_freight_calculator.dart';

/// Panel colapsable reutilizable "+ Sumar Flete" para Catálogo (`ProductFormDialog`
/// y `_QuickPriceEditDialog`), con memoria de desglose persistido (`Costo Lista + Flete`).
class CatalogFreightHelperPanel extends StatefulWidget {
  final TextEditingController costController;
  final TextEditingController priceController;
  final TextEditingController marginController;
  final double initialPackageQty;
  final double? initialBaseCost;
  final double? initialFreightCost;
  final String? initialFreightMode;
  final double? initialFreightRawValue;
  final int resetSignal;
  final bool compact;
  final void Function({
    required double cost,
    required double? sellingPrice,
    required double? marginPct,
  }) onApplyValues;
  final void Function({
    double? baseCostPrice,
    double? supplierFreightCost,
    String? supplierFreightMode,
    double? supplierFreightRawValue,
  })? onFreightBreakdownChanged;

  const CatalogFreightHelperPanel({
    super.key,
    required this.costController,
    required this.priceController,
    required this.marginController,
    required this.onApplyValues,
    this.onFreightBreakdownChanged,
    this.initialPackageQty = 1.0,
    this.initialBaseCost,
    this.initialFreightCost,
    this.initialFreightMode,
    this.initialFreightRawValue,
    this.resetSignal = 0,
    this.compact = false,
  });

  @override
  State<CatalogFreightHelperPanel> createState() =>
      _CatalogFreightHelperPanelState();
}

class _CatalogFreightHelperPanelState extends State<CatalogFreightHelperPanel> {
  final TextEditingController _freightCtrl = TextEditingController();
  final TextEditingController _batchQtyCtrl = TextEditingController(text: '1');
  final FocusNode _freightFocus = FocusNode();

  bool _expanded = false;
  bool _isApplyingValues = false;
  SupplierFreightInputMode _inputMode = SupplierFreightInputMode.perUnit;
  SupplierFreightPriceImpact _priceImpact = SupplierFreightPriceImpact.absorb;
  double _baseCostBeforeFreight = 0.0;
  double _anchorSellingBeforeFreight = 0.0;

  @override
  void initState() {
    super.initState();
    _syncBatchQtyFromProp();
    _hydrateFromInitialBreakdown();
    widget.costController.addListener(_onExternalCostChanged);
  }

  @override
  void didUpdateWidget(covariant CatalogFreightHelperPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.costController != widget.costController) {
      oldWidget.costController.removeListener(_onExternalCostChanged);
      widget.costController.addListener(_onExternalCostChanged);
    }
    if (widget.resetSignal != oldWidget.resetSignal) {
      _freightCtrl.clear();
      _expanded = false;
      _inputMode = SupplierFreightInputMode.perUnit;
      _priceImpact = SupplierFreightPriceImpact.absorb;
      _baseCostBeforeFreight = 0.0;
      _anchorSellingBeforeFreight = 0.0;
      _syncBatchQtyFromProp();
      widget.onFreightBreakdownChanged?.call(
        baseCostPrice: null,
        supplierFreightCost: null,
        supplierFreightMode: null,
        supplierFreightRawValue: null,
      );
    } else if ((widget.initialPackageQty - oldWidget.initialPackageQty).abs() >
            0.001 &&
        widget.initialPackageQty > 0) {
      _syncBatchQtyFromProp();
    }
  }

  void _hydrateFromInitialBreakdown() {
    final initFreight = widget.initialFreightCost ?? 0.0;
    if (initFreight <= 0.004) {
      _baseCostBeforeFreight =
          ArsThousandsInputFormatter.parse(widget.costController.text);
      _anchorSellingBeforeFreight =
          ArsThousandsInputFormatter.parse(widget.priceController.text);
      return;
    }

    final currentTotalCost =
        ArsThousandsInputFormatter.parse(widget.costController.text);
    _baseCostBeforeFreight = widget.initialBaseCost ??
        (currentTotalCost - initFreight).clamp(0.0, double.infinity);
    _anchorSellingBeforeFreight =
        ArsThousandsInputFormatter.parse(widget.priceController.text);
    _priceImpact = SupplierFreightPriceImpact.absorb;

    final modeStr = (widget.initialFreightMode ?? '').trim().toLowerCase();
    final rawVal = widget.initialFreightRawValue ?? 0.0;

    if (modeStr == 'percent_of_cost' && rawVal > 0.004) {
      _inputMode = SupplierFreightInputMode.percentOfCost;
      _freightCtrl.text = rawVal.toCleanMargin();
    } else if (modeStr == 'total_batch' && rawVal > 0.004) {
      _inputMode = SupplierFreightInputMode.totalBatch;
      _freightCtrl.text = rawVal.toArsInput();
      final inferredQty = rawVal / initFreight;
      if (inferredQty > 0.01) {
        _batchQtyCtrl.text = (inferredQty - inferredQty.roundToDouble()).abs() <
                0.001
            ? inferredQty.round().toString()
            : inferredQty
                .toStringAsFixed(2)
                .replaceAll(RegExp(r'0+$'), '')
                .replaceAll(RegExp(r'\.$'), '');
      }
    } else {
      _inputMode = SupplierFreightInputMode.perUnit;
      _freightCtrl.text = initFreight.toArsInput();
    }
  }

  void _onExternalCostChanged() {
    if (_isApplyingValues) return;
    final parsedCost =
        ArsThousandsInputFormatter.parse(widget.costController.text);
    final raw = _rawFreightInput;
    if (raw <= 0.004) {
      if ((_baseCostBeforeFreight - parsedCost).abs() >= 0.005) {
        _baseCostBeforeFreight = parsedCost;
        if (mounted) setState(() {});
      }
      return;
    }

    final qty =
        _inputMode == SupplierFreightInputMode.totalBatch ? _batchQty : 1.0;
    final expectedCalc = SupplierFreightCalculator.calculateLineFreight(
      baseUnitCost: _baseCostBeforeFreight,
      anchorSellingPrice: _anchorSellingBeforeFreight,
      quantity: qty,
      inputMode: _inputMode,
      rawInputValue: raw,
      priceImpact: _priceImpact,
    );
    if ((parsedCost - expectedCalc.effectiveUnitCost).abs() >= 0.02) {
      // El usuario editó manualmente Precio Costo (o convirtió por bulto):
      // actualizamos el costo base a este nuevo valor y limpiamos el flete obsoleto.
      _baseCostBeforeFreight = parsedCost;
      _freightCtrl.clear();
      widget.onFreightBreakdownChanged?.call(
        baseCostPrice: null,
        supplierFreightCost: null,
        supplierFreightMode: null,
        supplierFreightRawValue: null,
      );
      if (mounted) setState(() {});
    }
  }

  void _syncBatchQtyFromProp() {
    final q = widget.initialPackageQty > 0 ? widget.initialPackageQty : 1.0;
    _batchQtyCtrl.text = (q - q.roundToDouble()).abs() < 0.001
        ? q.round().toString()
        : q
            .toStringAsFixed(2)
            .replaceAll(RegExp(r'0+$'), '')
            .replaceAll(RegExp(r'\.$'), '');
  }

  @override
  void dispose() {
    widget.costController.removeListener(_onExternalCostChanged);
    _freightCtrl.dispose();
    _batchQtyCtrl.dispose();
    _freightFocus.dispose();
    super.dispose();
  }

  double _parseDouble(String text) =>
      double.tryParse(text.trim().replaceAll(',', '.')) ?? 0.0;

  double get _rawFreightInput {
    final t = _freightCtrl.text.trim();
    if (t.isEmpty) return 0.0;
    return _inputMode == SupplierFreightInputMode.percentOfCost
        ? _parseDouble(t)
        : ArsThousandsInputFormatter.parse(t);
  }

  double get _batchQty {
    final parsed = _parseDouble(_batchQtyCtrl.text);
    return parsed > 0 ? parsed : 1.0;
  }

  String _modeCode(SupplierFreightInputMode mode) {
    switch (mode) {
      case SupplierFreightInputMode.totalBatch:
        return 'total_batch';
      case SupplierFreightInputMode.percentOfCost:
        return 'percent_of_cost';
      case SupplierFreightInputMode.perUnit:
        return 'per_unit';
    }
  }

  void _captureAnchorsFromControllers() {
    _baseCostBeforeFreight =
        ArsThousandsInputFormatter.parse(widget.costController.text);
    _anchorSellingBeforeFreight =
        ArsThousandsInputFormatter.parse(widget.priceController.text);
  }

  void _togglePanel() {
    setState(() {
      if (!_expanded && _rawFreightInput <= 0.004) {
        _captureAnchorsFromControllers();
      } else if (!_expanded) {
        final currentSelling =
            ArsThousandsInputFormatter.parse(widget.priceController.text);
        if (currentSelling > 0 && _anchorSellingBeforeFreight <= 0) {
          _anchorSellingBeforeFreight = currentSelling;
        }
      }
      _expanded = !_expanded;
    });
    if (_expanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _freightFocus.requestFocus();
      });
    }
  }

  void _recalculate() {
    final raw = _rawFreightInput;
    _isApplyingValues = true;
    try {
      if (raw <= 0.004) {
        final restoredMargin =
            (_baseCostBeforeFreight > 0 && _anchorSellingBeforeFreight > 0)
                ? ((_anchorSellingBeforeFreight - _baseCostBeforeFreight) /
                        _baseCostBeforeFreight) *
                    100.0
                : null;
        widget.onFreightBreakdownChanged?.call(
          baseCostPrice: null,
          supplierFreightCost: null,
          supplierFreightMode: null,
          supplierFreightRawValue: null,
        );
        widget.onApplyValues(
          cost: _baseCostBeforeFreight,
          sellingPrice: _anchorSellingBeforeFreight > 0
              ? _anchorSellingBeforeFreight
              : null,
          marginPct: restoredMargin,
        );
      } else {
        final qty =
            _inputMode == SupplierFreightInputMode.totalBatch ? _batchQty : 1.0;
        final calc = SupplierFreightCalculator.calculateLineFreight(
          baseUnitCost: _baseCostBeforeFreight,
          anchorSellingPrice: _anchorSellingBeforeFreight,
          quantity: qty,
          inputMode: _inputMode,
          rawInputValue: raw,
          priceImpact: _priceImpact,
        );

        widget.onFreightBreakdownChanged?.call(
          baseCostPrice: _baseCostBeforeFreight,
          supplierFreightCost: calc.unitFreight,
          supplierFreightMode: _modeCode(_inputMode),
          supplierFreightRawValue: raw,
        );
        widget.onApplyValues(
          cost: calc.effectiveUnitCost,
          sellingPrice:
              calc.effectiveUnitPrice > 0 ? calc.effectiveUnitPrice : null,
          marginPct: (calc.effectiveUnitCost > 0 && calc.effectiveUnitPrice > 0)
              ? calc.resultingMarginPct
              : null,
        );
      }
    } finally {
      _isApplyingValues = false;
    }
    if (mounted) setState(() {});
  }

  void _setMode(SupplierFreightInputMode mode) {
    if (_inputMode == mode) return;
    if (_rawFreightInput <= 0.004) {
      _captureAnchorsFromControllers();
    }
    _inputMode = mode;
    _freightCtrl.clear();
    _recalculate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _freightFocus.requestFocus();
    });
  }

  void _setImpact(SupplierFreightPriceImpact impact) {
    if (_priceImpact == impact) return;
    if (_rawFreightInput <= 0.004) {
      _captureAnchorsFromControllers();
    }
    _priceImpact = impact;
    _recalculate();
  }

  void _applyPctChip(double pct) {
    if (_rawFreightInput <= 0.004) {
      _captureAnchorsFromControllers();
    }
    _inputMode = SupplierFreightInputMode.percentOfCost;
    final current = _parseDouble(_freightCtrl.text);
    if ((current - pct).abs() < 0.05) {
      _freightCtrl.clear();
    } else {
      _freightCtrl.text = pct.toCleanMargin();
    }
    _recalculate();
  }

  void _clearFreight() {
    _freightCtrl.clear();
    _recalculate();
  }

  @override
  Widget build(BuildContext context) {
    final raw = _rawFreightInput;
    final qty =
        _inputMode == SupplierFreightInputMode.totalBatch ? _batchQty : 1.0;
    final activeCalc = raw > 0.004
        ? SupplierFreightCalculator.calculateLineFreight(
            baseUnitCost: _baseCostBeforeFreight,
            anchorSellingPrice: _anchorSellingBeforeFreight,
            quantity: qty,
            inputMode: _inputMode,
            rawInputValue: raw,
            priceImpact: _priceImpact,
          )
        : null;
    final hasFreight = activeCalc != null && activeCalc.unitFreight > 0.004;

    final absorbPreview = raw > 0.004
        ? SupplierFreightCalculator.calculateLineFreight(
            baseUnitCost: _baseCostBeforeFreight,
            anchorSellingPrice: _anchorSellingBeforeFreight,
            quantity: qty,
            inputMode: _inputMode,
            rawInputValue: raw,
            priceImpact: SupplierFreightPriceImpact.absorb,
          )
        : null;
    final passPreview = raw > 0.004
        ? SupplierFreightCalculator.calculateLineFreight(
            baseUnitCost: _baseCostBeforeFreight,
            anchorSellingPrice: _anchorSellingBeforeFreight,
            quantity: qty,
            inputMode: _inputMode,
            rawInputValue: raw,
            priceImpact: SupplierFreightPriceImpact.passThroughExact,
          )
        : null;
    final keepPreview = raw > 0.004
        ? SupplierFreightCalculator.calculateLineFreight(
            baseUnitCost: _baseCostBeforeFreight,
            anchorSellingPrice: _anchorSellingBeforeFreight,
            quantity: qty,
            inputMode: _inputMode,
            rawInputValue: raw,
            priceImpact: SupplierFreightPriceImpact.keepMargin,
          )
        : null;

    final baseMarginPct =
        (_baseCostBeforeFreight > 0 && _anchorSellingBeforeFreight > 0)
            ? (((_anchorSellingBeforeFreight - _baseCostBeforeFreight) /
                    _baseCostBeforeFreight) *
                100.0)
            : 0.0;
    final currentPct = _inputMode == SupplierFreightInputMode.percentOfCost
        ? _parseDouble(_freightCtrl.text)
        : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Material(
              color: hasFreight
                  ? const Color(0xFFFEF3C7)
                  : (_expanded ? const Color(0xFFFFFBEB) : Colors.white),
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                key: const Key('catalog_freight_helper_toggle_btn'),
                borderRadius: BorderRadius.circular(8),
                onTap: _togglePanel,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: hasFreight
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFFCBD5E1),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.local_shipping_outlined,
                        size: 14.5,
                        color: hasFreight
                            ? const Color(0xFFB45309)
                            : const Color(0xFF475569),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          hasFreight
                              ? 'Incluye flete +\$${activeCalc.unitFreight.toCurrency()}/u '
                                  '(Costo lista: \$${_baseCostBeforeFreight.toCurrency()}) · Editar'
                              : '+ Sumar Flete',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: hasFreight
                                ? const Color(0xFF92400E)
                                : const Color(0xFF334155),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: const Color(0xFF64748B),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (hasFreight && !_expanded)
              Tooltip(
                message:
                    'Quitar flete y restaurar Costo Lista (\$${_baseCostBeforeFreight.toCurrency()})',
                child: Material(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(7),
                  child: InkWell(
                    key: const Key('catalog_freight_badge_clear_btn'),
                    borderRadius: BorderRadius.circular(7),
                    onTap: _clearFreight,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 5),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: const Color(0xFFFCD34D)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.close_rounded,
                            size: 13.5,
                            color: Color(0xFFB45309),
                          ),
                          SizedBox(width: 3),
                          Text(
                            'Quitar',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF92400E),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (_expanded) ...[
          const SizedBox(height: 8),
          Container(
            key: const Key('catalog_freight_helper_panel'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFFFFBEB),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFFCD34D)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: widget.compact ? 145 : 160,
                      child: TextFormField(
                        key: const Key('catalog_freight_input'),
                        controller: _freightCtrl,
                        focusNode: _freightFocus,
                        keyboardType: _inputMode ==
                                SupplierFreightInputMode.percentOfCost
                            ? const TextInputType.numberWithOptions(
                                decimal: true)
                            : TextInputType.number,
                        inputFormatters: _inputMode ==
                                SupplierFreightInputMode.percentOfCost
                            ? [
                                FilteringTextInputFormatter.allow(
                                  RegExp(r'[0-9.,]'),
                                ),
                              ]
                            : const [ArsThousandsInputFormatter()],
                        onChanged: (_) {
                          if (_baseCostBeforeFreight <= 0 &&
                              _anchorSellingBeforeFreight <= 0) {
                            _captureAnchorsFromControllers();
                          }
                          _recalculate();
                        },
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF78350F),
                        ),
                        decoration: InputDecoration(
                          labelText: 'Costo de envío (\$ / %)',
                          labelStyle: const TextStyle(fontSize: 11),
                          prefixText: _inputMode ==
                                  SupplierFreightInputMode.percentOfCost
                              ? null
                              : '\$ ',
                          suffixText: _inputMode ==
                                  SupplierFreightInputMode.percentOfCost
                              ? '%'
                              : null,
                          suffixIcon: _freightCtrl.text.trim().isNotEmpty
                              ? IconButton(
                                  key: const Key('catalog_freight_clear_btn'),
                                  tooltip: 'Quitar flete',
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 26,
                                    minHeight: 26,
                                  ),
                                  icon:
                                      const Icon(Icons.close_rounded, size: 15),
                                  onPressed: _clearFreight,
                                )
                              : null,
                          filled: true,
                          fillColor: Colors.white,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 7,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          isDense: true,
                        ),
                      ),
                    ),
                    _buildModeChip(
                      key: const Key('catalog_freight_mode_per_unit'),
                      mode: SupplierFreightInputMode.perUnit,
                      label: 'Por unidad',
                    ),
                    _buildModeChip(
                      key: const Key('catalog_freight_mode_total_batch'),
                      mode: SupplierFreightInputMode.totalBatch,
                      label: 'Total bulto',
                    ),
                    _buildModeChip(
                      key: const Key('catalog_freight_mode_pct_cost'),
                      mode: SupplierFreightInputMode.percentOfCost,
                      label: '% del costo',
                    ),
                    if (_inputMode == SupplierFreightInputMode.totalBatch)
                      SizedBox(
                        width: 92,
                        child: TextFormField(
                          key: const Key('catalog_freight_batch_qty_input'),
                          controller: _batchQtyCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                              RegExp(r'[0-9.,]'),
                            ),
                          ],
                          onChanged: (_) => _recalculate(),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Unid. bulto',
                            labelStyle: const TextStyle(fontSize: 10.5),
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 7,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            isDense: true,
                          ),
                        ),
                      ),
                    if (_inputMode == SupplierFreightInputMode.percentOfCost)
                      for (final pct in const [5.0, 8.0, 10.0, 15.0])
                        InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => _applyPctChip(pct),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: (currentPct - pct).abs() < 0.05
                                  ? const Color(0xFFD97706)
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(6),
                              border:
                                  Border.all(color: const Color(0xFFF59E0B)),
                            ),
                            child: Text(
                              '+${pct.toInt()}%',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: (currentPct - pct).abs() < 0.05
                                    ? Colors.white
                                    : const Color(0xFF92400E),
                              ),
                            ),
                          ),
                        ),
                  ],
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (ctx, constraints) {
                    final cards = [
                      _buildImpactCard(
                        key: const Key('catalog_freight_impact_absorb'),
                        impact: SupplierFreightPriceImpact.absorb,
                        title: '🔒 No subir el precio',
                        subtitle: absorbPreview != null &&
                                absorbPreview.effectiveUnitPrice > 0
                            ? 'Venta queda en \$${absorbPreview.effectiveUnitPrice.toCurrency()} · Ganás ${absorbPreview.resultingMarginPct.toCleanMargin()}%'
                            : 'Mantiene el Precio Venta actual',
                      ),
                      _buildImpactCard(
                        key: const Key('catalog_freight_impact_passthrough'),
                        impact: SupplierFreightPriceImpact.passThroughExact,
                        title: '➕ Recargar solo el flete',
                        subtitle: passPreview != null &&
                                passPreview.effectiveUnitPrice > 0
                            ? 'Venta pasa a \$${passPreview.effectiveUnitPrice.toCurrency()} (+\$${passPreview.unitFreight.toCurrency()}/u)'
                            : 'Suma el flete exacto al Precio Venta',
                      ),
                      _buildImpactCard(
                        key: const Key('catalog_freight_impact_keep_margin'),
                        impact: SupplierFreightPriceImpact.keepMargin,
                        title: baseMarginPct > 0
                            ? '📈 Mismo margen (${baseMarginPct.toCleanMargin()}%)'
                            : '📈 Mismo margen',
                        subtitle: keepPreview != null &&
                                keepPreview.effectiveUnitPrice > 0
                            ? 'Venta pasa a \$${keepPreview.effectiveUnitPrice.toCurrency()} (flete + margen)'
                            : 'Aplica el margen sobre costo + flete',
                      ),
                    ];
                    if (constraints.maxWidth < 460) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          cards[0],
                          const SizedBox(height: 6),
                          cards[1],
                          const SizedBox(height: 6),
                          cards[2],
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: cards[0]),
                        const SizedBox(width: 6),
                        Expanded(child: cards[1]),
                        const SizedBox(width: 6),
                        Expanded(child: cards[2]),
                      ],
                    );
                  },
                ),
                if (hasFreight) ...[
                  const SizedBox(height: 7),
                  Text(
                    'Costo Lista: \$${_baseCostBeforeFreight.toCurrency()} + Flete: \$${activeCalc.unitFreight.toCurrency()}/u '
                    '→ Costo Real en Catálogo: \$${activeCalc.effectiveUnitCost.toCurrency()}',
                    style: const TextStyle(
                      fontSize: 11.2,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF78350F),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildModeChip({
    required Key key,
    required SupplierFreightInputMode mode,
    required String label,
  }) {
    final selected = _inputMode == mode;
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(7),
      onTap: () => _setMode(mode),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFD97706) : Colors.white,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color:
                selected ? const Color(0xFFD97706) : const Color(0xFFCBD5E1),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: selected ? Colors.white : const Color(0xFF334155),
          ),
        ),
      ),
    );
  }

  Widget _buildImpactCard({
    required Key key,
    required SupplierFreightPriceImpact impact,
    required String title,
    required String subtitle,
  }) {
    final selected = _priceImpact == impact;
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(8),
      onTap: () => _setImpact(impact),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFEFF6FF) : Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color:
                selected ? const Color(0xFF1D4ED8) : const Color(0xFFCBD5E1),
            width: selected ? 1.4 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.2,
                fontWeight: FontWeight.w800,
                color: selected
                    ? const Color(0xFF1E3A8A)
                    : const Color(0xFF1E293B),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: selected
                    ? const Color(0xFF1D4ED8)
                    : const Color(0xFF64748B),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
