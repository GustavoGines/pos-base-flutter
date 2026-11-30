import 'dart:typed_data';
import 'package:printing/printing.dart';
import 'package:flutter/material.dart';
import '../../domain/entities/cart_item.dart';
import '../../domain/entities/payment_method.dart';
import '../../domain/services/supplier_freight_calculator.dart';
import '../../domain/usecases/process_sale_usecase.dart';
import '../../domain/usecases/search_products_usecase.dart';
import '../../domain/repositories/pos_repository.dart';
import '../../data/datasources/pos_remote_datasource.dart';
import '../../data/repositories/pos_repository_impl.dart';
import 'package:frontend_desktop/core/network/api_client.dart'
    show SessionExpiredException;
import 'package:frontend_desktop/features/catalog/data/models/product_model.dart';
import 'package:frontend_desktop/features/catalog/domain/entities/product.dart';
import 'package:frontend_desktop/features/settings/domain/entities/business_settings.dart';
import 'package:frontend_desktop/core/utils/receipt_printer_service.dart';
import 'package:frontend_desktop/core/providers/local_terminal_provider.dart';
import 'package:frontend_desktop/features/quotes/data/quote_repository.dart';
import 'package:frontend_desktop/core/config/app_config.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend_desktop/core/utils/a4_split_pdf_service.dart';
import 'package:frontend_desktop/core/utils/afip_fiscal_pdf_service.dart';
import 'package:frontend_desktop/core/presentation/widgets/app_modal_shell.dart';
import 'package:frontend_desktop/core/presentation/widgets/app_pdf_preview.dart';
import 'package:frontend_desktop/core/theme/app_theme.dart';
import 'package:frontend_desktop/core/presentation/widgets/ticket_preview_dialog.dart';
import 'package:frontend_desktop/core/presentation/widgets/thermal_receipt_widget.dart';
import 'package:frontend_desktop/core/utils/snack_bar_service.dart';
import 'package:frontend_desktop/core/utils/currency_formatter.dart';
import 'package:frontend_desktop/core/utils/iibb_fiscal_calculator.dart';
import 'package:frontend_desktop/features/customers/models/customer_model.dart';
import 'package:frontend_desktop/features/auth/presentation/widgets/admin_pin_dialog.dart';
import 'package:frontend_desktop/core/constants/app_permissions.dart';

class CheckoutDraftLine {
  final int? methodId;
  final String? methodCode;
  final double amount;
  final String percentageText;
  final bool isAutoCalculated;
  final bool mpPaid;
  final String? mpPaymentId;
  final String? mpOrderId;
  final String? mpExternalReference;
  final String checkBank;
  final String checkNumber;
  final String checkIssuerCuit;
  final String checkIssuerName;
  final String checkIssueDate;
  final String checkPaymentDate;
  final String? transferAccountAlias;
  final String transferSenderName;

  const CheckoutDraftLine({
    this.methodId,
    this.methodCode,
    required this.amount,
    required this.percentageText,
    this.isAutoCalculated = false,
    this.mpPaid = false,
    this.mpPaymentId,
    this.mpOrderId,
    this.mpExternalReference,
    this.checkBank = '',
    this.checkNumber = '',
    this.checkIssuerCuit = '',
    this.checkIssuerName = '',
    this.checkIssueDate = '',
    this.checkPaymentDate = '',
    this.transferAccountAlias,
    this.transferSenderName = '',
  });
}

class CheckoutDraftState {
  final List<CheckoutDraftLine> lines;
  final String cashTenderedText;
  final double lastTargetTotal;
  final bool isFiscalMode;
  final int voucherType;
  final int fiscalDocType;
  final String fiscalDocNumber;
  final String fiscalReceiverName;
  final String fiscalReceiverAddress;
  final String fiscalTaxCondition;
  final bool requiresDispatch;
  final String fulfillmentStatus;
  final String shippingCostText;
  final String deliveryAddress;
  final Customer? selectedCustomer;
  final String supplierFreightCostText;
  final bool supplierFreightPassToCustomer;

  const CheckoutDraftState({
    required this.lines,
    required this.cashTenderedText,
    required this.lastTargetTotal,
    required this.isFiscalMode,
    required this.voucherType,
    required this.fiscalDocType,
    required this.fiscalDocNumber,
    required this.fiscalReceiverName,
    required this.fiscalReceiverAddress,
    required this.fiscalTaxCondition,
    required this.requiresDispatch,
    required this.fulfillmentStatus,
    required this.shippingCostText,
    required this.deliveryAddress,
    this.selectedCustomer,
    this.supplierFreightCostText = '',
    this.supplierFreightPassToCustomer = false,
  });
}

class _CartItemPreGlobalFreightSnapshot {
  final double? manualCostPrice;
  final double? manualUnitPrice;
  final double? manualSubtotal;
  final double tempProductCost;
  final double tempProductSelling;

  const _CartItemPreGlobalFreightSnapshot({
    required this.manualCostPrice,
    required this.manualUnitPrice,
    required this.manualSubtotal,
    required this.tempProductCost,
    required this.tempProductSelling,
  });
}

class PosProvider with ChangeNotifier {
  final ProcessSaleUseCase processSaleUseCase;
  final SearchProductsUseCase searchProductsUseCase;
  final PosRepository repository;
  final ReceiptPrinterService? printerService;
  final PosRemoteDataSource? remoteDataSource;

  PosRemoteDataSource? get effectiveRemoteDataSource {
    if (remoteDataSource != null) return remoteDataSource;
    if (repository is PosRepositoryImpl) {
      return (repository as PosRepositoryImpl).remoteDataSource;
    }
    return null;
  }

  Map<String, dynamic>? _lastElectronicInvoice;
  Map<String, dynamic>? get lastElectronicInvoice => _lastElectronicInvoice;

  final List<CartItem> _cart = [];
  List<CartItem> get cart => _cart;

  // Caché de ofertas activas en PosProvider para garantizar aplicación consistente
  // al agregar ítems o cambiar listas de precios sin depender de tiempos de red.
  List<dynamic> _cachedActiveOffers = [];
  List<dynamic> get cachedActiveOffers => _cachedActiveOffers;

  // Borrador del modal de Desglose de Pago durante la misma venta
  CheckoutDraftState? _checkoutDraft;
  CheckoutDraftState? get checkoutDraft => _checkoutDraft;

  // Costo global de flete de proveedor prorrateado sobre el carrito actual en Cobrar
  final Map<CartItem, _CartItemPreGlobalFreightSnapshot>
      _preGlobalFreightSnapshots = {};
  double _checkoutSupplierFreightAmount = 0.0;
  bool _checkoutSupplierFreightPassToCustomer = false;
  bool _isRunningGlobalFreightGuard = false;

  double get checkoutSupplierFreightAmount => _checkoutSupplierFreightAmount;
  bool get checkoutSupplierFreightPassToCustomer =>
      _checkoutSupplierFreightPassToCustomer;
  bool get hasCheckoutSupplierFreight =>
      _checkoutSupplierFreightAmount > 0.009;

  /// Devuelve una copia aislada de [item] sin el prorrateo temporal de flete global
  /// de `Cobrar`, para que `Ctrl+E` opere sobre los valores puros de la línea sin duplicar fletes.
  CartItem itemSnapshotWithoutGlobalFreight(CartItem item) {
    final snap = _preGlobalFreightSnapshots[item];
    if (snap == null) return item;
    final isTempOrNew =
        item.isTemporary || item.saveToCatalog || item.product.id <= 0;
    final restoredProduct = isTempOrNew
        ? item.product.copyWith(
            costPrice: snap.tempProductCost,
            sellingPrice: snap.tempProductSelling,
          )
        : item.product;
    return CartItem(
      product: restoredProduct,
      quantity: item.quantity,
      activeTier: item.activeTier,
      wholesaleFactor: item.wholesaleFactor,
      cardFactor: item.cardFactor,
      customFactor: item.customFactor,
      customTierLabel: item.customTierLabel,
      promotionalPrice: item.promotionalPrice,
      promotionalLabel: item.promotionalLabel,
      promotionalPeriodType: item.promotionalPeriodType,
      agreedUnitPrice: item.agreedUnitPrice,
      cardSurchargeOnOffersMode: item.cardSurchargeOnOffersMode,
      discountTierOnOffersMode: item.discountTierOnOffersMode,
      ignoreFixedPrices: item.ignoreFixedPrices,
      isTemporary: item.isTemporary,
      saveToCatalog: item.saveToCatalog,
      customDescription: item.customDescription,
      customDetails: item.customDetails,
      manualUnitPrice: snap.manualUnitPrice,
      manualCostPrice: snap.manualCostPrice,
      manualSubtotal: snap.manualSubtotal,
      hasManualIvaOverride: item.hasManualIvaOverride,
      batchId: item.batchId,
      batchCode: item.batchCode,
      batchExpirationDate: item.batchExpirationDate,
      supplierFreightPerUnit: item.supplierFreightPerUnit,
      supplierFreightInputMode: item.supplierFreightInputMode,
      supplierFreightInputValue: item.supplierFreightInputValue,
      supplierFreightPriceImpact: item.supplierFreightPriceImpact,
      globalSupplierFreightPerUnit: null,
    );
  }

  void _restorePreGlobalFreightSnapshots() {
    for (final cartIt in _cart) {
      cartIt.globalSupplierFreightPerUnit = null;
    }
    if (_preGlobalFreightSnapshots.isEmpty) return;
    for (final entry in _preGlobalFreightSnapshots.entries) {
      final item = entry.key;
      final snap = entry.value;
      final isTempOrNew =
          item.isTemporary || item.saveToCatalog || item.product.id <= 0;
      if (isTempOrNew) {
        item.product = item.product.copyWith(
          costPrice: snap.tempProductCost,
          sellingPrice: snap.tempProductSelling,
        );
      }
      item.manualCostPrice = snap.manualCostPrice;
      item.manualUnitPrice = snap.manualUnitPrice;
      item.manualSubtotal = snap.manualSubtotal;
      item.globalSupplierFreightPerUnit = null;
    }
    _preGlobalFreightSnapshots.clear();
  }

  /// Aplica (o revierte si [amount] <= 0) un costo global de flete de proveedor
  /// prorrateándolo de forma idempotente entre los productos del carrito.
  /// - Si [passToCustomer] es `false` (por defecto), solo incrementa el costo de venta
  ///   de este ticket sin tocar el precio ni el total que paga el cliente.
  /// - Si [passToCustomer] es `true`, traslada también ese importe al subtotal de los ítems
  ///   cerrando al centavo exacto.
  void applyCheckoutSupplierFreight(
    double amount, {
    required bool passToCustomer,
    bool notify = true,
  }) {
    _restorePreGlobalFreightSnapshots();

    final cleanAmount =
        amount > 0.009 ? SupplierFreightCalculator.roundMoney(amount) : 0.0;
    _checkoutSupplierFreightAmount = cleanAmount;
    _checkoutSupplierFreightPassToCustomer = passToCustomer;

    if (cleanAmount > 0.009 && _cart.isNotEmpty) {
      final inputs = <SupplierGlobalFreightItemInput>[];
      for (int i = 0; i < _cart.length; i++) {
        final item = _cart[i];
        _preGlobalFreightSnapshots[item] = _CartItemPreGlobalFreightSnapshot(
          manualCostPrice: item.manualCostPrice,
          manualUnitPrice: item.manualUnitPrice,
          manualSubtotal: item.manualSubtotal,
          tempProductCost: item.product.costPrice,
          tempProductSelling: item.product.sellingPrice,
        );
        inputs.add(
          SupplierGlobalFreightItemInput(
            index: i,
            quantity: item.quantity,
            baseUnitCost: item.effectiveCostPrice,
            baseLineSubtotal: item.subtotal,
            isService: item.product.isService,
          ),
        );
      }

      final allocations = SupplierFreightCalculator.prorateGlobalFreight(
        items: inputs,
        totalFreightAmount: cleanAmount,
        passToCustomer: passToCustomer,
      );

      for (final alloc in allocations) {
        final item = _cart[alloc.index];
        final unitGlobalFreight = item.quantity > 0
            ? SupplierFreightCalculator.roundMoney(
                alloc.allocatedTotalFreight / item.quantity)
            : 0.0;
        item.globalSupplierFreightPerUnit =
            unitGlobalFreight > 0.004 ? unitGlobalFreight : null;
        final isTempOrNew =
            item.isTemporary || item.saveToCatalog || item.product.id <= 0;
        if (isTempOrNew) {
          item.product = item.product.copyWith(
            costPrice: alloc.newUnitCost,
            sellingPrice:
                passToCustomer ? alloc.newUnitPrice : item.product.sellingPrice,
          );
          if (passToCustomer) {
            item.manualSubtotal = alloc.exactManualSubtotal;
          }
        } else {
          item.manualCostPrice =
              (alloc.newUnitCost - item.product.costPrice).abs() < 0.005
                  ? null
                  : alloc.newUnitCost;
          if (passToCustomer) {
            item.manualUnitPrice =
                (alloc.newUnitPrice - item.defaultCalculatedUnitPrice).abs() <
                        0.005
                    ? null
                    : alloc.newUnitPrice;
            item.manualSubtotal = alloc.exactManualSubtotal;
          }
        }
      }
    }

    if (notify) {
      notifyListeners();
    }
  }

  /// Ejecuta una mutación sobre `_cart` preservando y recalculando de forma limpia
  /// el flete global de proveedor de `CheckoutDialog` si estaba activo.
  void _runPreservingGlobalSupplierFreight(void Function() action) {
    if (_isRunningGlobalFreightGuard) {
      action();
      return;
    }
    _isRunningGlobalFreightGuard = true;
    try {
      final activeGlobalFreight = _checkoutSupplierFreightAmount;
      final activeGlobalPass = _checkoutSupplierFreightPassToCustomer;
      if (_preGlobalFreightSnapshots.isNotEmpty) {
        _restorePreGlobalFreightSnapshots();
      }
      action();
      if (_cart.isEmpty) {
        _checkoutSupplierFreightAmount = 0.0;
        _checkoutSupplierFreightPassToCustomer = false;
      } else if (activeGlobalFreight > 0.009) {
        applyCheckoutSupplierFreight(
          activeGlobalFreight,
          passToCustomer: activeGlobalPass,
          notify: false,
        );
      }
    } finally {
      _isRunningGlobalFreightGuard = false;
    }
  }

  /// Recalcula el costo/precio de una línea con flete de proveedor individual (`Ctrl+E`)
  /// cuando cambia su cantidad (`+`/`-` o re-escaneo) o cambia la Lista de Precios activa.
  void _recomputeItemSupplierFreight(CartItem item, {bool tierChanged = false}) {
    final rawVal = item.supplierFreightInputValue ?? 0.0;
    if (!item.hasSupplierFreight || rawVal <= 0.004) return;
    final isTemp =
        item.isTemporary || item.saveToCatalog || item.product.id <= 0;
    if (isTemp) return;

    final mode = item.supplierFreightInputMode ?? SupplierFreightInputMode.perUnit;
    final impact =
        item.supplierFreightPriceImpact ?? SupplierFreightPriceImpact.absorb;
    final anchorPrice = tierChanged
        ? item.defaultCalculatedUnitPrice
        : ((impact == SupplierFreightPriceImpact.absorb &&
                item.manualUnitPrice != null)
            ? item.manualUnitPrice!
            : item.defaultCalculatedUnitPrice);

    final calc = SupplierFreightCalculator.calculateLineFreight(
      baseUnitCost: item.product.costPrice,
      anchorSellingPrice: anchorPrice,
      quantity: item.quantity,
      inputMode: mode,
      rawInputValue: rawVal,
      priceImpact: impact,
    );

    item.supplierFreightPerUnit = calc.unitFreight;
    item.manualCostPrice =
        (calc.effectiveUnitCost - item.product.costPrice).abs() < 0.005
            ? null
            : calc.effectiveUnitCost;
    if (impact == SupplierFreightPriceImpact.absorb) {
      if (tierChanged) {
        item.manualUnitPrice = null;
      }
      item.manualSubtotal = null;
    } else {
      item.manualUnitPrice =
          (calc.effectiveUnitPrice - item.defaultCalculatedUnitPrice).abs() <
                  0.005
              ? null
              : calc.effectiveUnitPrice;
      item.manualSubtotal = calc.exactManualSubtotal;
    }
  }

  void saveCheckoutDraft(CheckoutDraftState draft) {
    _checkoutDraft = draft;
  }

  void clearCheckoutDraft() {
    _checkoutDraft = null;
  }

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  String? _checkoutStageLabel;
  String? get checkoutStageLabel => _checkoutStageLabel;

  void _setCheckoutStage(String? stage) {
    if (_checkoutStageLabel == stage) return;
    _checkoutStageLabel = stage;
    notifyListeners();
  }

  // Guard: evita que un doble-click genere dos API calls antes de que el Consumer reconstruya el botón
  bool _isHoldingOrder = false;
  bool get isHoldingOrder => _isHoldingOrder;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  String? _printerWarning;
  String? get printerWarning => _printerWarning;

  // ── Seguridad: Turno Cerrado Remotamente ─────────────────────────
  // Se activa cuando el backend rechaza una venta porque el turno ya
  // fue cerrado desde otra terminal. La UI observa este flag para
  // mostrar el diálogo crítico y forzar la recarga del estado.
  bool _isShiftClosed = false;
  bool get isShiftClosed => _isShiftClosed;

  void resetShiftClosedFlag() {
    _isShiftClosed = false;
    notifyListeners();
  }

  // ── Órdenes Pendientes ──────────────────────────────────────────
  List<Map<String, dynamic>> _pendingSales = [];
  List<Map<String, dynamic>> get pendingSales => _pendingSales;

  // Seguimiento de ID de venta (útil para Corralón/Remitos post-checkout)
  int? _lastSaleId;
  double? _lastSaleTotal;
  double? _lastSaleShippingCost;
  double? _lastTenderedAmount;
  double? _lastChangeAmount;
  double? _lastSurchargeAmount;
  List<Map<String, dynamic>> _lastSalePayments = [];

  int get lastSaleId => _lastSaleId ?? 0;
  double get lastSaleTotal => _lastSaleTotal ?? 0.0;
  double get lastSaleShippingCost => _lastSaleShippingCost ?? 0.0;
  double get lastTenderedAmount => _lastTenderedAmount ?? 0.0;
  double get lastChangeAmount => _lastChangeAmount ?? 0.0;
  double get lastSurchargeAmount => _lastSurchargeAmount ?? 0.0;
  List<Map<String, dynamic>> get lastSalePayments => _lastSalePayments;

  // Rastrea si la última venta disparó un remito automático desde el checkout
  // (true = cajero activó el toggle "Enviar a Logística" y el remito ya fue creado)
  bool _wasLastSaleDispatched = false;
  bool get wasLastSaleDispatched => _wasLastSaleDispatched;

  bool _lastSalePrinted = false;
  bool get lastSalePrinted => _lastSalePrinted;

  bool _previewHandledInProvider = false;
  bool get previewHandledInProvider => _previewHandledInProvider;

  Map<String, dynamic>? _lastDeliveryNote;
  Map<String, dynamic>? get lastDeliveryNote => _lastDeliveryNote;

  // Snapshot del carrito de la última venta (disponible incluso después de clearCart)
  List<CartItem> _lastSaleCart = [];
  List<CartItem> get lastSaleCart => _lastSaleCart;

  bool _isPendingLoading = false;
  bool get isPendingLoading => _isPendingLoading;

  // [multiple-prices] Gestión del Nivel de Precio Activo
  PriceTier _activeTier = PriceTier.base;
  PriceTier get activeTier => _activeTier;

  String? _customTierLabel;
  String? get customTierLabel => _customTierLabel;

  double _currentWholesaleFactor = 1.0;
  double _currentCardFactor = 1.0;
  double _currentCustomFactor = 1.0;
  bool? _lastMultiPriceEnabled;
  bool _ignoreProductFixedPrices = false;
  bool get ignoreProductFixedPrices => _ignoreProductFixedPrices;

  void setIgnoreProductFixedPrices(bool value) {
    if (_ignoreProductFixedPrices == value) return;
    _runPreservingGlobalSupplierFreight(() {
      _ignoreProductFixedPrices = value;
      for (final item in _cart) {
        item.ignoreFixedPrices = value;
      }
    });
    notifyListeners();
  }

  CardSurchargeOnOffersMode _cardSurchargeOnOffersMode =
      CardSurchargeOnOffersMode.surchargeOnOffer;

  DiscountTierOnOffersMode _discountTierOnOffersMode =
      DiscountTierOnOffersMode.bestPriceWins;
  DiscountTierOnOffersMode get discountTierOnOffersMode =>
      _discountTierOnOffersMode;

  void setDiscountTierOnOffersMode(DiscountTierOnOffersMode mode) {
    if (_discountTierOnOffersMode == mode) return;
    _runPreservingGlobalSupplierFreight(() {
      _discountTierOnOffersMode = mode;
      for (final item in _cart) {
        item.discountTierOnOffersMode = mode;
      }
    });
    notifyListeners();
  }
  double get currentCustomFactor => _currentCustomFactor;
  double get wholesaleFactor => _currentWholesaleFactor;
  double get cardFactor => _currentCardFactor;
  CardSurchargeOnOffersMode get cardSurchargeOnOffersMode =>
      _cardSurchargeOnOffersMode;

  void setCardSurchargeOnOffersMode(CardSurchargeOnOffersMode mode) {
    if (_cardSurchargeOnOffersMode == mode) return;
    _runPreservingGlobalSupplierFreight(() {
      _cardSurchargeOnOffersMode = mode;
      for (final item in _cart) {
        item.cardSurchargeOnOffersMode = mode;
      }
    });
    notifyListeners();
  }

  void setPriceTier(
    PriceTier tier, {
    double? wholesaleFactor,
    double? cardFactor,
    double? customFactor,
    String? customLabel,
  }) {
    if (wholesaleFactor != null) _currentWholesaleFactor = wholesaleFactor;
    if (cardFactor != null) _currentCardFactor = cardFactor;
    if (customFactor != null) _currentCustomFactor = customFactor;
    if (customLabel != null) _customTierLabel = customLabel;
    if (tier != PriceTier.custom) {
      _customTierLabel = null;
      _currentCustomFactor = 1.0;
    }
    _activeTier = tier;

    _runPreservingGlobalSupplierFreight(() {
      // Propagar a todos los ítems del carrito
      for (var item in _cart) {
        item.activeTier = _activeTier;
        item.wholesaleFactor = _currentWholesaleFactor;
        item.cardFactor = _currentCardFactor;
        item.customFactor = _currentCustomFactor;
        item.customTierLabel = _customTierLabel;
        item.cardSurchargeOnOffersMode = _cardSurchargeOnOffersMode;
        item.discountTierOnOffersMode = _discountTierOnOffersMode;
        item.ignoreFixedPrices = _ignoreProductFixedPrices;
        // Limpiar precios pactados/congelados al cambiar de lista para recalcular con la nueva lista
        item.agreedUnitPrice = null;
        if (item.promotionalLabel == null && item.promotionalPeriodType == null) {
          item.promotionalPrice = null;
        }
        if (item.hasSupplierFreight) {
          _recomputeItemSupplierFreight(item, tierChanged: true);
        }
      }
      if (_cachedActiveOffers.isNotEmpty) {
        syncActiveOffers(_cachedActiveOffers);
      }
    });
    notifyListeners();
  }

  void resetPriceTier() => setPriceTier(PriceTier.base);

  int get pendingCount => _pendingSales.length;

  int? _activePendingSaleId;
  int? get activePendingSaleId => _activePendingSaleId;

  // Si el carrito actual proviene de recuperar un presupuesto
  int? _activeQuoteId;
  int? get activeQuoteId => _activeQuoteId;

  String? _recalledUserName;
  String? get recalledUserName => _recalledUserName;

  List<PaymentMethod> _paymentMethods = [];
  List<PaymentMethod> get paymentMethods => _paymentMethods;

  // ── Persistencia de Estado de Logística (UI) ──
  // Estos campos mantienen el estado del CheckoutDialog durante la misma venta
  bool _currentRequiresDispatch = false;
  bool get currentRequiresDispatch => _currentRequiresDispatch;

  String _currentFulfillmentStatus = 'pending';
  String get currentFulfillmentStatus => _currentFulfillmentStatus;

  void setCurrentLogistics(bool requires, String status) {
    _currentRequiresDispatch = requires;
    _currentFulfillmentStatus = status;
    notifyListeners();
  }

  // Recordar el último cliente seleccionado en Cuenta Corriente para mayor agilidad
  Customer? _lastSelectedCustomer;
  Customer? get lastSelectedCustomer => _lastSelectedCustomer;

  void setLastSelectedCustomer(Customer? customer) {
    _lastSelectedCustomer = customer;
  }

  // Cliente activo en el carrito del POS
  Customer? _selectedCustomer;
  Customer? get selectedCustomer => _selectedCustomer;

  bool _isIibbPerceptionAgent = false;
  bool _isIssuerEligibleForIibb = true;
  bool get isIibbPerceptionAgent =>
      _isIibbPerceptionAgent && _isIssuerEligibleForIibb;

  double? _overrideIibbPerceptionRate;
  double? get overrideIibbPerceptionRate => _overrideIibbPerceptionRate;
  void setOverrideIibbPerceptionRate(double? rate) {
    _overrideIibbPerceptionRate = rate;
    notifyListeners();
  }

  double _defaultIibbPerceptionRate = 0.0;
  double get defaultIibbPerceptionRate => _defaultIibbPerceptionRate;
  void setDefaultIibbPerceptionRate(double value) {
    if (_defaultIibbPerceptionRate != value) {
      _defaultIibbPerceptionRate = value;
      notifyListeners();
    }
  }

  String _iibbCalculationBase = IibbFiscalCalculator.baseNetWithoutVat;
  String get iibbCalculationBase => _iibbCalculationBase;
  void setIibbCalculationBase(String value) {
    final normalized = IibbFiscalCalculator.normalizeCalculationBase(value);
    if (_iibbCalculationBase != normalized) {
      _iibbCalculationBase = normalized;
      notifyListeners();
    }
  }

  List<String> _iibbSubjectTaxConditions =
      List<String>.from(IibbFiscalCalculator.defaultSubjectConditions);
  List<String> get iibbSubjectTaxConditions => _iibbSubjectTaxConditions;
  void setIibbSubjectTaxConditions(List<String> conditions) {
    final normalized =
        IibbFiscalCalculator.normalizeSubjectConditions(conditions);
    final changed = normalized.length != _iibbSubjectTaxConditions.length ||
        !normalized.every((c) => _iibbSubjectTaxConditions.contains(c));
    if (changed) {
      _iibbSubjectTaxConditions = normalized;
      notifyListeners();
    }
  }

  /// El override de caja pertenece exclusivamente al cliente del carrito activo.
  double? _activeCartOverrideFor(Customer? target) {
    if (_overrideIibbPerceptionRate == null) return null;
    if (target == null || _selectedCustomer == null) return null;
    return target.id == _selectedCustomer!.id ? _overrideIibbPerceptionRate : null;
  }

  void setIsIibbPerceptionAgent(bool value) {
    if (_isIibbPerceptionAgent != value) {
      _isIibbPerceptionAgent = value;
      notifyListeners();
    }
  }

  void updateSettings(BusinessSettings? settings) {
    if (settings == null) return;
    final wasMultiPrice = _lastMultiPriceEnabled;
    final isMultiPrice = settings.hasMultiPriceEnabled;
    _lastMultiPriceEnabled = isMultiPrice;

    final prevWholesale = _currentWholesaleFactor;
    final prevCard = _currentCardFactor;
    final prevCustom = _currentCustomFactor;

    if (isMultiPrice) {
      _currentWholesaleFactor = settings.wholesalePriceFactor;
      _currentCardFactor = settings.cardPriceFactor;
      if (_activeTier == PriceTier.custom &&
          _customTierLabel != null &&
          _customTierLabel!.trim().isNotEmpty) {
        final match = settings.customPriceTiers.firstWhere(
          (t) =>
              (t['name'] ?? '').toString().trim() == _customTierLabel!.trim(),
          orElse: () => const {},
        );
        if (match.isNotEmpty) {
          final mod =
              double.tryParse(match['modifier']?.toString() ?? '0') ?? 0.0;
          _currentCustomFactor = 1.0 + (mod / 100.0);
        }
      }
      for (final item in _cart) {
        item.wholesaleFactor = _currentWholesaleFactor;
        item.cardFactor = _currentCardFactor;
        if (_activeTier == PriceTier.custom) {
          item.customFactor = _currentCustomFactor;
        }
      }
    }

    setIgnoreProductFixedPrices(settings.ignoreProductFixedPrices);
    _isIssuerEligibleForIibb =
        IibbFiscalCalculator.isIssuerEligibleForIibb(settings.taxCondition);
    setIsIibbPerceptionAgent(settings.isEffectiveIibbPerceptionAgent);
    setDefaultIibbPerceptionRate(settings.defaultIibbPerceptionRate);
    setIibbCalculationBase(settings.iibbCalculationBase);
    setIibbSubjectTaxConditions(settings.iibbSubjectTaxConditions);
    setCardSurchargeOnOffersMode(
      CardSurchargeOnOffersMode.fromApiString(
        settings.cardSurchargeOnOffersMode,
      ),
    );
    setDiscountTierOnOffersMode(
      DiscountTierOnOffersMode.fromApiString(
        settings.discountTierOnOffersMode,
      ),
    );

    // Si Multi-Listas se desactiva desde Configuración, o la lista actual/fijada
    // quedó en 0% o fue eliminada, limpiar lista fijada/activa hacia Base.
    final currentActiveKey = _activeTier == PriceTier.custom
        ? (_customTierLabel != null ? 'custom_${_customTierLabel!}' : 'base')
        : _activeTier.name;
    final defaultInvalidated = _defaultTierStr != 'base' &&
        !settings.isPriceTierKeyAvailable(_defaultTierStr);
    if (defaultInvalidated) {
      _defaultTierStr = 'base';
      _defaultTierLabel = null;
    }

    if ((wasMultiPrice == true && !isMultiPrice) ||
        (isMultiPrice &&
            _activeTier != PriceTier.base &&
            !settings.isPriceTierKeyAvailable(currentActiveKey))) {
      _defaultTierStr = 'base';
      _defaultTierLabel = null;
      if (_activeTier != PriceTier.base) {
        resetPriceTier();
      }
    } else if ((prevWholesale - _currentWholesaleFactor).abs() > 0.0001 ||
        (prevCard - _currentCardFactor).abs() > 0.0001 ||
        (prevCustom - _currentCustomFactor).abs() > 0.0001) {
      notifyListeners();
    }
  }

  void selectCustomer(Customer? customer, {bool? isPerceptionAgent}) {
    _selectedCustomer = customer;
    _lastSelectedCustomer = customer;
    _overrideIibbPerceptionRate = null;
    if (isPerceptionAgent != null) {
      _isIibbPerceptionAgent = isPerceptionAgent;
    }
    notifyListeners();
  }

  Map<String, dynamic>? _pendingFiscalInvoiceData;
  Map<String, dynamic>? get pendingFiscalInvoiceData => _pendingFiscalInvoiceData;
  void setPendingFiscalInvoiceData(Map<String, dynamic>? data) {
    _pendingFiscalInvoiceData = data;
  }

  String? _authorizedDiscountPin;
  String? get authorizedDiscountPin => _authorizedDiscountPin;
  void setAuthorizedDiscountPin(String? pin) {
    _authorizedDiscountPin = pin;
  }

  String? _authorizedExpiredBatchPin;
  String? get authorizedExpiredBatchPin => _authorizedExpiredBatchPin;
  void setAuthorizedExpiredBatchPin(String? pin) {
    _authorizedExpiredBatchPin = pin;
  }

  Future<Map<String, dynamic>> scanBatch(String code) async {
    return await repository.scanBatch(code);
  }

  PosProvider({
    required this.processSaleUseCase,
    required this.searchProductsUseCase,
    required this.repository,
    this.printerService,
    this.remoteDataSource,
  }) {
    loadPaymentMethods();
    _loadLastShippingCost();
  }

  /// Emite y solicita CAE a ARCA / AFIP para una venta
  Future<Map<String, dynamic>?> issueFiscalInvoice(int saleId, Map<String, dynamic> invoiceData) async {
    final ds = effectiveRemoteDataSource;
    if (ds == null) {
      debugPrint('No PosRemoteDataSource available to issue fiscal invoice');
      return null;
    }
    try {
      final result = await ds.issueFiscalInvoice(saleId, invoiceData);
      if (result['success'] == true && result['invoice'] != null) {
        _lastElectronicInvoice = result['invoice'] as Map<String, dynamic>;
      } else if (result['contingency'] == true || result['invoice_status'] == 'pending') {
        _lastElectronicInvoice = null;
        _printerWarning = 'Factura en contingencia: ${result['message'] ?? 'ARCA fuera de servicio'}';
      }
      notifyListeners();
      return result;
    } catch (e) {
      debugPrint('Error en issueFiscalInvoice: $e');
      final errorStr = e.toString().toLowerCase();
      // Si es un error de validación de AFIP o de negocio, rethrow para rollback
      if (errorStr.contains('solicitud fiscal no pudo ser autorizada') || 
          errorStr.contains('inválido') || 
          errorStr.contains('422')) {
        rethrow;
      }
      
      _lastElectronicInvoice = null;
      _printerWarning = 'Error al autorizar con ARCA ($e). Venta en contingencia.';
      notifyListeners();
      return {
        'success': false,
        'contingency': true,
        'message': e.toString(),
        'invoice_status': 'pending',
      };
    }
  }

  /// Consulta la factura electrónica autorizada previamente
  Future<Map<String, dynamic>?> fetchElectronicInvoice(int saleId) async {
    final ds = effectiveRemoteDataSource;
    if (ds == null) return null;
    try {
      final invoice = await ds.fetchElectronicInvoice(saleId);
      if (invoice != null) {
        _lastElectronicInvoice = invoice;
        notifyListeners();
      }
      return invoice;
    } catch (e) {
      debugPrint('Error al obtener factura electrónica: $e');
      return null;
    }
  }

  Future<void> _loadLastShippingCost() async {
    final prefs = await SharedPreferences.getInstance();
    _shippingCost = 0.0; // Empieza en 0 cada sesión
    _lastUsedShippingCost = prefs.getDouble('last_shipping_cost') ?? 0.0;
    notifyListeners();
  }

  double _shippingCost = 0.0;
  double get shippingCost => _shippingCost;
  
  // Memoria del último flete para sugerirlo en la siguiente venta
  double _lastUsedShippingCost = 0.0;
  double get lastUsedShippingCost => _lastUsedShippingCost;

  void setShippingCost(double cost) async {
    _shippingCost = cost;
    if (cost > 0) {
      _lastUsedShippingCost = cost;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('last_shipping_cost', cost);
    }
    notifyListeners();
  }

  double get cartSubtotal {
    return _cart.fold(0.0, (total, item) => total + item.subtotal);
  }

  /// Subtotal bruto a precio de lista regular sin descuentos aplicados
  double get cartGrossSubtotal {
    return _cart.fold(0.0, (total, item) => total + item.regularSubtotal);
  }

  /// Total de ahorro / descuentos aplicados al carrito (por ofertas, listas o tramos)
  /// Calculado por ítem individual para evitar compensación opaca con recargos
  double get cartTotalSavings {
    return _cart.fold(0.0, (total, item) => total + item.discountSavings);
  }

  /// Indica si el carrito actual goza de descuentos respecto a su precio de lista
  bool get hasCartDiscounts => cartTotalSavings > 0.01;

  /// Total de recargo aplicado al carrito (por Lista de Precios Tarjeta / Custom con incremento)
  /// Calculado por ítem individual para evitar compensación opaca con descuentos
  double get cartTotalSurcharge {
    return _cart.fold(0.0, (total, item) => total + item.surchargeAmount);
  }

  /// Indica si el carrito actual tiene un recargo activo respecto al precio de lista regular
  bool get hasCartSurcharges => cartTotalSurcharge > 0.01;

  /// Etiqueta descriptiva del recargo de lista de precios activo para el Resumen del Ticket
  String get activeTierSurchargeLabel {
    switch (_activeTier) {
      case PriceTier.card:
        return '💳 Recargo Lista Tarjeta:';
      case PriceTier.wholesale:
        return '🏭 Recargo Lista Mayorista:';
      case PriceTier.custom:
        return '🏷️ Recargo Lista (${_customTierLabel ?? "Especial"}):';
      case PriceTier.base:
        return '📈 Recargo Lista de Precios:';
    }
  }

  /// Etiqueta descriptiva del descuento / ahorro activo para el Resumen del Ticket
  String get activeTierDiscountLabel {
    final hasOfferItems = _cart.any((item) => item.hasActiveOffer);
    if (_activeTier != PriceTier.base && !hasOfferItems) {
      switch (_activeTier) {
        case PriceTier.wholesale:
          return '🏭 Descuento Lista Mayorista:';
        case PriceTier.card:
          return '💳 Descuento Lista Tarjeta:';
        case PriceTier.custom:
          return '🏷️ Descuento Lista (${_customTierLabel ?? "Especial"}):';
        case PriceTier.base:
          break;
      }
    }
    return '🏷️ Ahorro / Descuentos:';
  }

  /// Cantidad total de unidades de productos sumadas en el carrito
  double get cartTotalUnits {
    return _cart.fold(0.0, (total, item) => total + item.quantity);
  }

  /// Base imponible neta gravada calculada agrupando por alícuota de IVA (espejada con `AfipWsfeService.php`)
  double get netSubtotal {
    if (_cart.isEmpty) return 0.0;
    final breakdown = IibbFiscalCalculator.calculateBreakdown(
      lines: _cart
          .map((item) => IibbTaxableLine(
                subtotal: item.subtotal,
                ivaRate: item.product.ivaRate,
              ))
          .toList(),
    );
    return breakdown.netAmount;
  }
  double get cartNetSubtotal => netSubtotal;

  /// Monto de IVA discriminado
  double get ivaAmount {
    return ((cartSubtotal - netSubtotal) * 100).roundToDouble() / 100.0;
  }
  double get cartIvaAmount => ivaAmount;

  /// Indica si corresponde aplicar Percepción IIBB al cliente seleccionado
  bool get appliesIibbPerception {
    if (!isIibbPerceptionAgent) return false;
    if (_overrideIibbPerceptionRate != null) {
      if (_overrideIibbPerceptionRate! <= 0) return false;
      return _selectedCustomer != null &&
          _selectedCustomer!.documentType == 80 &&
          IibbFiscalCalculator.normalizeTaxConditionKey(
                  _selectedCustomer!.taxCondition) !=
              'consumidor_final';
    }
    final custRate = (_selectedCustomer?.iibbPerceptionRate ?? 0.0) > 0
        ? _selectedCustomer!.iibbPerceptionRate!
        : _defaultIibbPerceptionRate;
    return (_selectedCustomer?.appliesIibbPerception == true) &&
        (custRate > 0);
  }

  /// Alícuota de percepción IIBB activa para el cliente
  double get iibbPerceptionRate {
    if (!isIibbPerceptionAgent) return 0.0;
    if (_overrideIibbPerceptionRate != null) {
      return appliesIibbPerception ? _overrideIibbPerceptionRate! : 0.0;
    }
    if (_selectedCustomer?.appliesIibbPerception != true) return 0.0;
    final custRate = _selectedCustomer?.iibbPerceptionRate ?? 0.0;
    return custRate > 0 ? custRate : _defaultIibbPerceptionRate;
  }

  /// Monto monetario de la Percepción IIBB usando la base configurada (`net_without_vat` o `gross_with_vat`)
  double get iibbPerceptionAmount {
    return calculateIibbPerceptionAmount();
  }
  double get cartIibbPerceptionAmount => iibbPerceptionAmount;

  /// Total general del carrito: Subtotal + Percepción IIBB (+ Flete logístico pendiente)
  double get cartTotal {
    final bool applyShipping =
        _currentRequiresDispatch && _currentFulfillmentStatus == 'pending';
    return cartSubtotal +
        iibbPerceptionAmount +
        (applyShipping ? _shippingCost : 0.0);
  }

  /// Helper que permite validar percepción pasando BusinessSettings opcionales y overrideRate
  bool checkAppliesIibbPerception({
    BusinessSettings? settings,
    Customer? customer,
    double? overrideRate,
  }) {
    final isAgent = settings != null
        ? settings.isEffectiveIibbPerceptionAgent
        : isIibbPerceptionAgent;
    if (!isAgent) return false;
    final defaultRate = settings?.defaultIibbPerceptionRate ?? _defaultIibbPerceptionRate;
    final targetCustomer = customer ?? _selectedCustomer;
    final effectiveOverride = overrideRate ?? _activeCartOverrideFor(targetCustomer);

    if (effectiveOverride != null) {
      if (effectiveOverride <= 0) return false;
      // Si overrideRate fue pasado explícitamente (ej. desde CheckoutDialog en Factura A/B/C
      // o al tocar un chip de percepción), el diálogo ya validó que el comprobante/receptor califica,
      // incluso si el registro viejo del cliente en BD tenía tax_condition = 'consumidor_final'.
      if (overrideRate != null || targetCustomer == null) {
        return isAgent;
      }
      return isAgent &&
          targetCustomer.documentType == 80 &&
          IibbFiscalCalculator.normalizeTaxConditionKey(
                  targetCustomer.taxCondition) !=
              'consumidor_final';
    }

    final custRate = (targetCustomer?.iibbPerceptionRate ?? 0.0) > 0
        ? targetCustomer!.iibbPerceptionRate!
        : defaultRate;
    return isAgent &&
        (targetCustomer?.appliesIibbPerception == true) &&
        (custRate > 0);
  }

  /// Helper que calcula el monto de percepción espejado al centavo con `AfipWsfeService.php`,
  /// soportando `net_without_vat` y `gross_with_vat` y alícuotas mixtas (21%, 10.5%, 0%, 27%).
  double calculateIibbPerceptionAmount({
    BusinessSettings? settings,
    Customer? customer,
    double extraAmount = 0.0,
    double? overrideTotal,
    double? overrideRate,
  }) {
    if (!checkAppliesIibbPerception(
      settings: settings,
      customer: customer,
      overrideRate: overrideRate,
    )) {
      return 0.0;
    }
    final defaultRate = settings?.defaultIibbPerceptionRate ?? _defaultIibbPerceptionRate;
    final calcBase = settings?.iibbCalculationBase ?? _iibbCalculationBase;
    final targetCustomer = customer ?? _selectedCustomer;
    final effectiveOverride = overrideRate ?? _activeCartOverrideFor(targetCustomer);
    final custRate = (targetCustomer?.iibbPerceptionRate ?? 0.0) > 0
        ? targetCustomer!.iibbPerceptionRate!
        : defaultRate;
    final rate = effectiveOverride ?? custRate;

    final List<IibbTaxableLine> lines = overrideTotal != null
        ? [IibbTaxableLine(subtotal: overrideTotal, ivaRate: 21.0)]
        : _cart
            .map((item) => IibbTaxableLine(
                  subtotal: item.subtotal,
                  ivaRate: item.product.ivaRate,
                ))
            .toList();

    final breakdown = IibbFiscalCalculator.calculateBreakdown(
      lines: lines,
      extraAmount: extraAmount,
      iibbRate: rate,
      calculationBase: calcBase,
    );
    return breakdown.iibbAmount;
  }

  // Garantiza que siempre tengamos un printerService, incluso si no se inyecta
  ReceiptPrinterService get _activePrinter =>
      printerService ?? ReceiptPrinterService.instance;

  /// Determina si una lista de pagos incluye efectivo físico
  bool _hasCashInPayments(List<Map<String, dynamic>> rawPayments) {
    for (final p in rawPayments) {
      if (p['_isCash'] == true) return true;
      final id = (p['payment_method_id'] as num?)?.toInt();
      if (id != null) {
        final match = _paymentMethods.where((m) => m.id == id);
        if (match.isNotEmpty && match.first.isCash) return true;
      }
      final name =
          (p['name'] ?? p['method_name'] ?? '').toString().toUpperCase();
      if (name.contains('EFECTIVO') || name == 'CASH') return true;
    }
    return false;
  }

  bool requestAddToCart(Product product) {
    return requestAddToCartWithPromo(product);
  }

  void submitWeighedProduct(Product product, double weightInKg) {
    submitWeighedProductWithPromo(product, weightInKg);
  }

  bool requestAddToCartWithPromo(
    Product product, {
    double? promotionalPrice,
    String? promotionalLabel,
    String? promotionalPeriodType,
    int? batchId,
    String? batchCode,
    String? batchExpirationDate,
  }) {
    if (!product.active) {
      return false;
    }
    if (product.isSoldByWeight) {
      return false;
    }
    if (validateUnitStockConstraint(product, 1.0) != null) {
      return false;
    }
    _addToCartDirectly(
      product,
      1.0,
      promotionalPrice: promotionalPrice,
      promotionalLabel: promotionalLabel,
      promotionalPeriodType: promotionalPeriodType,
      batchId: batchId,
      batchCode: batchCode,
      batchExpirationDate: batchExpirationDate,
    );
    return true;
  }

  /// Consumo total acumulado de [productId] en el carrito actual
  /// (incluyendo combos que consumen dicho producto como ingrediente).
  double _getOtherCartUsageForProduct(
    int productId, {
    CartItem? excludingItem,
    List<Product>? catalogProducts,
  }) {
    double total = 0.0;
    for (final ci in _cart) {
      if (identical(ci, excludingItem)) continue;
      final prod = (catalogProducts != null && ci.product.id > 0)
          ? (catalogProducts.where((p) => p.id == ci.product.id).firstOrNull ??
              ci.product)
          : ci.product;
      if (prod.isCombo &&
          prod.comboIngredients != null &&
          prod.comboIngredients!.isNotEmpty) {
        for (final ing in prod.comboIngredients!) {
          final ingId = (ing['id'] as num?)?.toInt();
          final reqQty = (ing['quantity'] as num?)?.toDouble() ?? 0.0;
          if (ingId == productId && reqQty > 0) {
            total += ci.quantity * reqQty;
          }
        }
      } else if (prod.id == productId) {
        total += ci.quantity;
      }
    }
    return total;
  }

  /// Cantidad máxima de unidades enteras completas disponibles considerando stock fraccionado.
  int maxWholeUnitsAvailable(
    Product product, {
    CartItem? excludingItem,
    List<Product>? catalogProducts,
  }) {
    final freshProd = (catalogProducts != null && product.id > 0)
        ? (catalogProducts.where((p) => p.id == product.id).firstOrNull ??
            product)
        : product;
    final otherUsage = freshProd.id > 0
        ? _getOtherCartUsageForProduct(
            freshProd.id,
            excludingItem: excludingItem,
            catalogProducts: catalogProducts,
          )
        : 0.0;
    final effectiveStock = freshProd.stock - otherUsage;
    if (effectiveStock <= 0) return 0;
    return (effectiveStock + 0.010).floor();
  }

  /// Valida si [requestedQuantity] viola la disponibilidad de unidades enteras en
  /// productos con stock fraccionado (porciones). Retorna `null` si está permitido.
  String? validateUnitStockConstraint(
    Product product,
    double requestedQuantity, {
    CartItem? excludingItem,
    List<Product>? catalogProducts,
  }) {
    if (product.isSoldByWeight ||
        product.isService ||
        product.isCombo ||
        product.id <= 0 ||
        requestedQuantity <= 0 ||
        (product.calcConfig != null && product.calcConfig!.isNotEmpty)) {
      return null;
    }

    final freshProd = (catalogProducts != null)
        ? (catalogProducts.where((p) => p.id == product.id).firstOrNull ??
            product)
        : product;

    final otherUsage = _getOtherCartUsageForProduct(
      freshProd.id,
      excludingItem: excludingItem,
      catalogProducts: catalogProducts,
    );
    final effectiveStock = freshProd.stock - otherUsage;

    final hasFractionalCatalogStock = freshProd.stock > 0 &&
        (freshProd.stock - freshProd.stock.roundToDouble()).abs() > 0.005;
    final hasPartialOtherUsage = otherUsage > 0 &&
        (otherUsage - otherUsage.roundToDouble()).abs() > 0.005;

    // Preservar comportamiento histórico si el producto no está fraccionado.
    if (!hasFractionalCatalogStock && !hasPartialOtherUsage) {
      return null;
    }

    final safeEffective = effectiveStock < 0 ? 0.0 : effectiveStock;
    final maxWhole = (safeEffective + 0.010).floor();
    final isWholeUnitRequest = requestedQuantity >= 0.995 &&
        (requestedQuantity - requestedQuantity.roundToDouble()).abs() < 0.005;

    if (isWholeUnitRequest && requestedQuantity.round() > maxWhole) {
      final availLabel = safeEffective.toUnitStockDisplay(
        isSoldByWeight: false,
        unitSuffix: 'u',
      );
      if (maxWhole <= 0) {
        return 'No quedan unidades enteras completas de "${freshProd.name}" '
            '(disponible: $availLabel por porciones cortadas).';
      }
      return 'Solo podés vender hasta $maxWhole '
          '${maxWhole == 1 ? 'unidad entera' : 'unidades enteras'} '
          'de "${freshProd.name}" (disponible: $availLabel).';
    }

    if (requestedQuantity > safeEffective + 0.010) {
      final availLabel = safeEffective.toUnitStockDisplay(
        isSoldByWeight: false,
        unitSuffix: 'u',
      );
      return 'La cantidad solicitada supera el stock disponible de "${freshProd.name}" '
          '(disponible: $availLabel).';
    }

    return null;
  }

  void submitWeighedProductWithPromo(
    Product product,
    double weightInKg, {
    double? promotionalPrice,
    String? promotionalLabel,
    String? promotionalPeriodType,
    int? batchId,
    String? batchCode,
    String? batchExpirationDate,
  }) {
    if (!product.active) return;
    _addToCartDirectly(
      product,
      weightInKg,
      promotionalPrice: promotionalPrice,
      promotionalLabel: promotionalLabel,
      promotionalPeriodType: promotionalPeriodType,
      batchId: batchId,
      batchCode: batchCode,
      batchExpirationDate: batchExpirationDate,
    );
  }

  static int? _extractOfferProductId(dynamic p) {
    if (p is! Map) return null;
    final raw = p['id'] ?? p['product_id'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw != null) return int.tryParse(raw.toString());
    return null;
  }

  dynamic _findBestCachedOfferForProduct(Product product) {
    if (_cachedActiveOffers.isEmpty) return null;
    dynamic bestOffer;
    double? bestPrice;
    for (final offer in _cachedActiveOffers) {
      try {
        if ((offer as dynamic).isCurrentlyActive == false) continue;
      } catch (_) {}
      final products = offer.products as List? ?? [];
      if (products.any((p) => _extractOfferProductId(p) == product.id)) {
        final discounted = offer.calculateDiscountedPrice(product.sellingPrice, productId: product.id) as double;
        if (discounted > 0 && (bestPrice == null || discounted < bestPrice)) {
          bestPrice = discounted;
          bestOffer = offer;
        }
      }
    }
    return bestOffer;
  }

  void _addToCartDirectly(
    Product product,
    double quantity, {
    double? promotionalPrice,
    String? promotionalLabel,
    String? promotionalPeriodType,
    int? batchId,
    String? batchCode,
    String? batchExpirationDate,
  }) {
    double? resolvedPromoPrice = promotionalPrice;
    String? resolvedPromoLabel = promotionalLabel;
    String? resolvedPromoPeriodType = promotionalPeriodType;

    // Respaldo automático: si el llamador no pasó oferta explícita pero existe una oferta activa en caché
    if (resolvedPromoPrice == null && _cachedActiveOffers.isNotEmpty) {
      final bestOffer = _findBestCachedOfferForProduct(product);
      if (bestOffer != null) {
        resolvedPromoPrice = bestOffer.calculateDiscountedPrice(product.sellingPrice, productId: product.id) as double;
        resolvedPromoLabel = bestOffer.name as String?;
        resolvedPromoPeriodType = bestOffer.periodType as String?;
      }
    }

    _runPreservingGlobalSupplierFreight(() {
      if (product.isSoldByWeight) {
        _cart.add(CartItem(
          product: product,
          quantity: quantity,
          activeTier: _activeTier,
          wholesaleFactor: _currentWholesaleFactor,
          cardFactor: _currentCardFactor,
          customFactor: _currentCustomFactor,
          customTierLabel: _customTierLabel,
          promotionalPrice: resolvedPromoPrice,
          promotionalLabel: resolvedPromoLabel,
          promotionalPeriodType: resolvedPromoPeriodType,
          cardSurchargeOnOffersMode: _cardSurchargeOnOffersMode,
          discountTierOnOffersMode: _discountTierOnOffersMode,
          ignoreFixedPrices: _ignoreProductFixedPrices,
          batchId: batchId,
          batchCode: batchCode,
          batchExpirationDate: batchExpirationDate,
        ));
      } else {
        final index = _cart.indexWhere(
          (item) =>
              product.id > 0 &&
              item.product.id == product.id &&
              item.batchId == batchId &&
              !item.product.isSoldByWeight &&
              !item.isTemporary &&
              !item.saveToCatalog &&
              !item.isRenamed &&
              (item.customDetails == null || item.customDetails!.trim().isEmpty),
        );
        if (index >= 0) {
          final existing = _cart[index];
          // No pisar el producto con una instancia cacheada vieja si el ítem ya fue actualizado
          // o si tiene un precio/costo manual aplicado en esta venta
          if (!existing.hasManualPriceOverride &&
              existing.product.sellingPrice == product.sellingPrice &&
              existing.product.costPrice == product.costPrice) {
            existing.product = product; // Actualizar con el stock más reciente
          } else {
            existing.product = existing.product.copyWith(stock: product.stock);
          }
          existing.quantity += quantity;
          existing.manualSubtotal = null;
          existing.cardSurchargeOnOffersMode = _cardSurchargeOnOffersMode;
          existing.discountTierOnOffersMode = _discountTierOnOffersMode;
          existing.ignoreFixedPrices = _ignoreProductFixedPrices;
          if (resolvedPromoPrice != null) {
            _cart[index].agreedUnitPrice = null;
            _cart[index].promotionalPrice = resolvedPromoPrice;
            _cart[index].promotionalLabel = resolvedPromoLabel;
            _cart[index].promotionalPeriodType = resolvedPromoPeriodType;
          } else {
            // Si resolvedPromoPrice es null, limpiar la oferta obsoleta del ítem existente
            _cart[index].promotionalPrice = null;
            _cart[index].promotionalLabel = null;
            _cart[index].promotionalPeriodType = null;
          }
          if (existing.hasSupplierFreight) {
            _recomputeItemSupplierFreight(existing);
          }
        } else {
          _cart.add(CartItem(
            product: product,
            quantity: quantity,
            activeTier: _activeTier,
            wholesaleFactor: _currentWholesaleFactor,
            cardFactor: _currentCardFactor,
            customFactor: _currentCustomFactor,
            customTierLabel: _customTierLabel,
            promotionalPrice: resolvedPromoPrice,
            promotionalLabel: resolvedPromoLabel,
            promotionalPeriodType: resolvedPromoPeriodType,
            cardSurchargeOnOffersMode: _cardSurchargeOnOffersMode,
            discountTierOnOffersMode: _discountTierOnOffersMode,
            ignoreFixedPrices: _ignoreProductFixedPrices,
            batchId: batchId,
            batchCode: batchCode,
            batchExpirationDate: batchExpirationDate,
          ));
        }
      }
    });
    notifyListeners();
  }

  /// Agrega o actualiza un ítem proveniente de la Calculadora Ferretera (Machimbre, Chapas, Pintura)
  /// conservando la cantidad calculada (entera o decimal m² / ml) y la nota técnica en `customDetails`.
  void addCalculatedHardwareItem(
    Product product, {
    required double quantity,
    required String customDetails,
    PriceTier? overrideTier,
    double? overrideCustomFactor,
    String? overrideCustomLabel,
    double? promotionalPrice,
    String? promotionalLabel,
    String? promotionalPeriodType,
    CartItem? replacingItem,
  }) {
    if (!product.active || quantity <= 0) return;

    _runPreservingGlobalSupplierFreight(() {
      double? resolvedPromoPrice = promotionalPrice;
      String? resolvedPromoLabel = promotionalLabel;
      String? resolvedPromoPeriodType = promotionalPeriodType;

      if (resolvedPromoPrice == null && _cachedActiveOffers.isNotEmpty) {
        final bestOffer = _findBestCachedOfferForProduct(product);
        if (bestOffer != null) {
          resolvedPromoPrice = bestOffer.calculateDiscountedPrice(
            product.sellingPrice,
            productId: product.id,
          ) as double;
          resolvedPromoLabel = bestOffer.name as String?;
          resolvedPromoPeriodType = bestOffer.periodType as String?;
        }
      }

      final effectiveTier = overrideTier ?? _activeTier;
      final effectiveCustomFactor = effectiveTier == PriceTier.custom
          ? (overrideCustomFactor ?? _currentCustomFactor)
          : 1.0;
      final effectiveCustomLabel = effectiveTier == PriceTier.custom
          ? (overrideCustomLabel ?? _customTierLabel)
          : null;

      if (replacingItem != null) {
        final idx = _cart.indexOf(replacingItem);
        if (idx >= 0) {
          final bool productChanged = _cart[idx].product.id != product.id;
          final bool tierChanged =
              overrideTier != null && overrideTier != _cart[idx].activeTier;
          _cart[idx].product = product;
          _cart[idx].quantity = quantity;
          _cart[idx].customDetails = customDetails.trim();
          _cart[idx].manualSubtotal = null;
          _cart[idx].promotionalPrice = resolvedPromoPrice;
          _cart[idx].promotionalLabel = resolvedPromoLabel;
          _cart[idx].promotionalPeriodType = resolvedPromoPeriodType;
          _cart[idx].cardSurchargeOnOffersMode = _cardSurchargeOnOffersMode;
          _cart[idx].discountTierOnOffersMode = _discountTierOnOffersMode;
          _cart[idx].ignoreFixedPrices = _ignoreProductFixedPrices;
          if (overrideTier != null) {
            _cart[idx].activeTier = effectiveTier;
            _cart[idx].wholesaleFactor = _currentWholesaleFactor;
            _cart[idx].cardFactor = _currentCardFactor;
            _cart[idx].customFactor = effectiveCustomFactor;
            _cart[idx].customTierLabel = effectiveCustomLabel;
          }
          if (productChanged) {
            _cart[idx].manualUnitPrice = null;
            _cart[idx].manualCostPrice = null;
            _cart[idx].agreedUnitPrice = null;
            _cart[idx].customDescription = null;
            _cart[idx].batchId = null;
            _cart[idx].batchCode = null;
            _cart[idx].batchExpirationDate = null;
            _cart[idx].isTemporary = false;
            _cart[idx].saveToCatalog = false;
            _cart[idx].hasManualIvaOverride = false;
            _cart[idx].supplierFreightPerUnit = null;
            _cart[idx].supplierFreightInputMode = null;
            _cart[idx].supplierFreightInputValue = null;
            _cart[idx].supplierFreightPriceImpact = null;
          } else {
            if (tierChanged) {
              _cart[idx].agreedUnitPrice = null;
            }
            if (_cart[idx].hasSupplierFreight) {
              _recomputeItemSupplierFreight(
                _cart[idx],
                tierChanged: tierChanged,
              );
            }
          }
          return;
        }
      }

      _cart.add(
        CartItem(
          product: product,
          quantity: quantity,
          activeTier: effectiveTier,
          wholesaleFactor: _currentWholesaleFactor,
          cardFactor: _currentCardFactor,
          customFactor: effectiveCustomFactor,
          customTierLabel: effectiveCustomLabel,
          promotionalPrice: resolvedPromoPrice,
          promotionalLabel: resolvedPromoLabel,
          promotionalPeriodType: resolvedPromoPeriodType,
          cardSurchargeOnOffersMode: _cardSurchargeOnOffersMode,
          discountTierOnOffersMode: _discountTierOnOffersMode,
          ignoreFixedPrices: _ignoreProductFixedPrices,
          customDetails: customDetails.trim(),
        ),
      );
    });
    notifyListeners();
  }

  /// Agrega un Producto o Combo Rápido (temporal o con alta on-the-fly al catálogo) directamente al carrito
  void addQuickOrTemporaryItem(CartItem item) {
    _runPreservingGlobalSupplierFreight(() {
      item.cardSurchargeOnOffersMode = _cardSurchargeOnOffersMode;
      item.discountTierOnOffersMode = _discountTierOnOffersMode;
      _cart.add(item);
    });
    notifyListeners();
  }

  /// Sincroniza en el carrito un producto que acaba de ser editado en el Catálogo
  void syncUpdatedCatalogProduct(Product updatedCatalogProduct) {
    bool changed = false;
    _runPreservingGlobalSupplierFreight(() {
      for (final cartIt in _cart) {
        if (cartIt.product.id == updatedCatalogProduct.id) {
          final priceChangedInDb =
              (cartIt.product.sellingPrice - updatedCatalogProduct.sellingPrice)
                      .abs() >
                  0.005;
          final costChangedInDb =
              (cartIt.product.costPrice - updatedCatalogProduct.costPrice)
                      .abs() >
                  0.005;
          cartIt.product = updatedCatalogProduct;
          cartIt.hasManualIvaOverride = false;
          if (priceChangedInDb) {
            cartIt.manualUnitPrice = null;
            cartIt.manualSubtotal = null;
            cartIt.agreedUnitPrice = null;
            if (cartIt.promotionalLabel == null &&
                cartIt.promotionalPeriodType == null) {
              cartIt.promotionalPrice = null;
            }
          }
          if (costChangedInDb) {
            cartIt.manualCostPrice = null;
            cartIt.supplierFreightPerUnit = null;
            cartIt.supplierFreightInputMode = null;
            cartIt.supplierFreightInputValue = null;
            cartIt.supplierFreightPriceImpact = null;
          }
          changed = true;
        }
      }
      if (changed && _cachedActiveOffers.isNotEmpty) {
        syncActiveOffers(_cachedActiveOffers);
      }
    });
    if (changed) {
      notifyListeners();
    }
  }

  /// Actualiza el nombre temporal (alias de facturación/ticket), notas, precio de venta,
  /// costo, subtotal pactado o producto de catálogo actualizado de un ítem del carrito.
  void updateCartItemCustomDescription(
    CartItem item, {
    String? customDescription,
    String? customDetails,
    double? newUnitPrice,
    bool clearManualUnitPrice = false,
    double? newCostPrice,
    bool clearManualCostPrice = false,
    double? newManualSubtotal,
    bool clearManualSubtotal = false,
    double? newQuantity,
    double? newIvaRate,
    Product? updatedCatalogProduct,
    double? supplierFreightPerUnit,
    SupplierFreightInputMode? supplierFreightInputMode,
    double? supplierFreightInputValue,
    SupplierFreightPriceImpact? supplierFreightPriceImpact,
    bool clearSupplierFreight = false,
  }) {
    final activeGlobalFreight = _checkoutSupplierFreightAmount;
    final activeGlobalPass = _checkoutSupplierFreightPassToCustomer;
    if (_preGlobalFreightSnapshots.isNotEmpty) {
      _restorePreGlobalFreightSnapshots();
    }

    if (updatedCatalogProduct != null) {
      for (final cartIt in _cart) {
        if (cartIt.product.id == updatedCatalogProduct.id) {
          final priceChangedInDb =
              (cartIt.product.sellingPrice - updatedCatalogProduct.sellingPrice).abs() > 0.005;
          final costChangedInDb =
              (cartIt.product.costPrice - updatedCatalogProduct.costPrice).abs() > 0.005;
          cartIt.product = updatedCatalogProduct;
          cartIt.hasManualIvaOverride = false;
          if (priceChangedInDb) {
            cartIt.manualUnitPrice = null;
            cartIt.manualSubtotal = null;
            cartIt.agreedUnitPrice = null;
            if (cartIt.promotionalLabel == null &&
                cartIt.promotionalPeriodType == null) {
              cartIt.promotionalPrice = null;
            }
          }
          if (costChangedInDb) {
            cartIt.manualCostPrice = null;
            cartIt.supplierFreightPerUnit = null;
            cartIt.supplierFreightInputMode = null;
            cartIt.supplierFreightInputValue = null;
            cartIt.supplierFreightPriceImpact = null;
          }
        }
      }
      if (_cachedActiveOffers.isNotEmpty) {
        syncActiveOffers(_cachedActiveOffers);
      }
    }

    final cleanDesc = customDescription?.trim();
    final cleanDetails = customDetails?.trim();
    item.customDescription = (cleanDesc != null && cleanDesc.isNotEmpty && cleanDesc != item.product.name)
        ? cleanDesc
        : null;
    item.customDetails = (cleanDetails != null && cleanDetails.isNotEmpty)
        ? cleanDetails
        : null;
    if (newQuantity != null && newQuantity > 0) {
      item.quantity = newQuantity;
    }
    if (newIvaRate != null) {
      if ((newIvaRate - item.product.ivaRate).abs() > 0.01) {
        item.hasManualIvaOverride = true;
      }
      item.product = item.product.copyWith(ivaRate: newIvaRate);
    }

    if (item.isTemporary || item.saveToCatalog || item.product.id <= 0) {
      if (newUnitPrice != null && newUnitPrice > 0) {
        item.product = item.product.copyWith(sellingPrice: newUnitPrice);
      }
      if (newCostPrice != null && newCostPrice >= 0) {
        item.product = item.product.copyWith(costPrice: newCostPrice);
      }
    } else {
      if (clearManualUnitPrice) {
        item.manualUnitPrice = null;
        item.agreedUnitPrice = null;
      } else if (newUnitPrice != null && newUnitPrice > 0) {
        item.agreedUnitPrice = null;
        if ((newUnitPrice - item.defaultCalculatedUnitPrice).abs() < 0.005) {
          item.manualUnitPrice = null;
        } else {
          item.manualUnitPrice = newUnitPrice;
        }
      }

      if (clearManualCostPrice) {
        item.manualCostPrice = null;
      } else if (newCostPrice != null && newCostPrice >= 0) {
        if (!item.product.trackBatches &&
            (newCostPrice - item.product.costPrice).abs() < 0.005) {
          item.manualCostPrice = null;
        } else {
          item.manualCostPrice = newCostPrice;
        }
      }
    }

    if (clearManualSubtotal) {
      item.manualSubtotal = null;
    } else if (newManualSubtotal != null && newManualSubtotal > 0) {
      final calcSub = ((item.unitPrice * item.quantity) * 100).roundToDouble() / 100.0;
      if ((newManualSubtotal - calcSub).abs() < 0.005) {
        item.manualSubtotal = null;
      } else {
        item.manualSubtotal = newManualSubtotal;
      }
    } else if (newQuantity != null || newUnitPrice != null || clearManualUnitPrice) {
      item.manualSubtotal = null;
    }

    if (clearSupplierFreight || clearManualCostPrice) {
      item.supplierFreightPerUnit = null;
      item.supplierFreightInputMode = null;
      item.supplierFreightInputValue = null;
      item.supplierFreightPriceImpact = null;
    } else if (supplierFreightPerUnit != null && supplierFreightPerUnit > 0.004) {
      item.supplierFreightPerUnit = supplierFreightPerUnit;
      item.supplierFreightInputMode = supplierFreightInputMode;
      item.supplierFreightInputValue = supplierFreightInputValue;
      item.supplierFreightPriceImpact = supplierFreightPriceImpact;
    }

    if (activeGlobalFreight > 0.009) {
      applyCheckoutSupplierFreight(
        activeGlobalFreight,
        passToCustomer: activeGlobalPass,
        notify: false,
      );
    }
    notifyListeners();
  }

  /// Sincroniza ofertas activas con los productos actualmente en el carrito y guarda caché local
  void syncActiveOffers(List<dynamic> activeOffers) {
    _cachedActiveOffers = List<dynamic>.from(activeOffers);
    bool hasChanges = false;
    _runPreservingGlobalSupplierFreight(() {
      for (final item in _cart) {
        // Buscar todas las ofertas aplicables a este producto (vigentes hoy)
        final applicableOffers = <dynamic>[];
        for (final offer in activeOffers) {
          try {
            if ((offer as dynamic).isCurrentlyActive == false) continue;
          } catch (_) {}
          final products = offer.products as List? ?? [];
          if (products.any((p) => _extractOfferProductId(p) == item.product.id)) {
            applicableOffers.add(offer);
          }
        }

        // Seleccionar la oferta que otorgue el menor precio (mayor descuento)
        dynamic bestOffer;
        double? bestPrice;
        for (final offer in applicableOffers) {
          final discounted = offer.calculateDiscountedPrice(
              item.product.sellingPrice,
              productId: item.product.id) as double;
          if (discounted > 0 && (bestPrice == null || discounted < bestPrice)) {
            bestPrice = discounted;
            bestOffer = offer;
          }
        }

        if (bestOffer != null) {
          final discounted = bestOffer.calculateDiscountedPrice(
              item.product.sellingPrice,
              productId: item.product.id) as double;
          final periodType = bestOffer.periodType as String?;
          final double? frozenAgreementPrice =
              (item.agreedUnitPrice != null && item.agreedUnitPrice! > 0)
                  ? item.agreedUnitPrice
                  : ((item.promotionalPrice != null &&
                          item.promotionalPrice! > 0 &&
                          item.promotionalLabel == null &&
                          item.promotionalPeriodType == null)
                      ? item.promotionalPrice
                      : null);
          if (frozenAgreementPrice != null &&
              frozenAgreementPrice <= discounted) {
            continue;
          }
          if (item.agreedUnitPrice != null &&
              discounted < item.agreedUnitPrice!) {
            item.agreedUnitPrice = null;
            hasChanges = true;
          }
          if (item.promotionalPrice != discounted ||
              item.promotionalLabel != bestOffer.name ||
              item.promotionalPeriodType != periodType) {
            item.promotionalPrice = discounted;
            item.promotionalLabel = bestOffer.name;
            item.promotionalPeriodType = periodType;
            hasChanges = true;
          }
        } else if (item.promotionalPrice != null &&
            item.promotionalLabel != null &&
            item.promotionalPeriodType != null) {
          item.promotionalPrice = null;
          item.promotionalLabel = null;
          item.promotionalPeriodType = null;
          hasChanges = true;
        }
      }
    });
    if (hasChanges && !_isRunningGlobalFreightGuard) {
      notifyListeners();
    }
  }

  /// Guarda rápidamente el carrito actual como un presupuesto sin descontar stock
  Future<Quote?> saveCurrentCartAsQuote({
    required QuoteRepository quoteRepository,
    String? customerName,
    String? customerPhone,
    String? notes,
    int? userId,
  }) async {
    if (_cart.isEmpty) return null;
    final items = _cart.map((c) => QuoteItem(
      productId: c.product.id > 0 ? c.product.id : null,
      productName: c.effectiveDisplayName,
      customDetails: c.customDetails,
      unitPrice: c.unitPrice,
      quantity: c.quantity,
      subtotal: c.subtotal,
      product: c.product.id > 0 ? c.product : null,
      imageUrl: c.product.imageUrl,
    )).toList();

    final quote = await quoteRepository.createQuote(
      items: items,
      customerName: customerName ?? _selectedCustomer?.name,
      customerPhone: customerPhone ?? _selectedCustomer?.phone,
      notes: notes,
      userId: userId,
      priceList: _activeTier == PriceTier.custom ? (_customTierLabel ?? 'base') : _activeTier.name,
    );
    return quote;
  }


  void updateQuantity(CartItem cartItem, double newQuantity) {
    final index = _cart.indexOf(cartItem);
    if (index >= 0 && newQuantity > 0) {
      _runPreservingGlobalSupplierFreight(() {
        final target = _cart[index];
        target.quantity = newQuantity;
        target.manualSubtotal = null;
        if (target.hasSupplierFreight) {
          _recomputeItemSupplierFreight(target);
        }
      });
      notifyListeners();
    }
  }

  /// Pacta un subtotal total de mercadería exacto (ej. redondear \$25.430 a \$25.000)
  /// prorrateándolo en centavos enteros proporcionales al subtotal actual de cada línea
  /// y asignando el centavo de resto al ítem de mayor subtotal.
  /// Garantiza que `cartSubtotal == targetMerchandiseTotal` al centavo y cumple la
  /// tolerancia exacta de `SaleService` y `AfipWsfeService`.
  void applyAgreedTotalRounding(double targetMerchandiseTotal) {
    if (_cart.isEmpty) return;
    if ((targetMerchandiseTotal * 100).round() <= 0) return;

    final activeGlobalFreight = _checkoutSupplierFreightAmount;
    final activeGlobalPass = _checkoutSupplierFreightPassToCustomer;

    if (activeGlobalFreight > 0.009) {
      _restorePreGlobalFreightSnapshots();
      final effectiveBaseTarget = (activeGlobalPass &&
              targetMerchandiseTotal > activeGlobalFreight + 0.01)
          ? SupplierFreightCalculator.roundMoney(
              targetMerchandiseTotal - activeGlobalFreight)
          : targetMerchandiseTotal;
      final effectivePassAfter =
          activeGlobalPass && targetMerchandiseTotal > activeGlobalFreight + 0.01;
      _applyAgreedTotalRoundingCore(effectiveBaseTarget);
      applyCheckoutSupplierFreight(
        activeGlobalFreight,
        passToCustomer: effectivePassAfter,
        notify: false,
      );
      notifyListeners();
      return;
    }

    _applyAgreedTotalRoundingCore(targetMerchandiseTotal);
    notifyListeners();
  }

  void _applyAgreedTotalRoundingCore(double targetMerchandiseTotal) {
    if (_cart.isEmpty) return;
    final currentTotal = cartSubtotal;
    final targetCents = (targetMerchandiseTotal * 100).round();
    if (currentTotal <= 0 || targetCents <= 0) return;

    int largestIdx = -1;
    double largestSub = -1.0;
    for (int i = 0; i < _cart.length; i++) {
      final sub = _cart[i].subtotal;
      if (sub > largestSub) {
        largestSub = sub;
        largestIdx = i;
      }
    }
    if (largestIdx < 0) return;

    final newCentsList = List<int>.filled(_cart.length, 0);
    int allocatedCents = 0;

    for (int i = 0; i < _cart.length; i++) {
      final lineSub = _cart[i].subtotal;
      int lineCents = ((lineSub / currentTotal) * targetCents).round();
      if (targetCents >= _cart.length && lineSub > 0 && lineCents < 1) {
        lineCents = 1;
      }
      newCentsList[i] = lineCents;
      allocatedCents += lineCents;
    }

    final int diffCents = targetCents - allocatedCents;
    if (newCentsList[largestIdx] + diffCents >= 1) {
      newCentsList[largestIdx] += diffCents;
    } else {
      int remaining = targetCents;
      for (int i = 0; i < _cart.length; i++) {
        if (i == largestIdx) continue;
        final share = ((_cart[i].subtotal / currentTotal) * targetCents).floor();
        newCentsList[i] = share;
        remaining -= share;
      }
      newCentsList[largestIdx] = remaining > 0 ? remaining : 0;
    }

    for (int i = 0; i < _cart.length; i++) {
      final item = _cart[i];
      final newLineSub = newCentsList[i] / 100.0;
      final qty = item.quantity > 0 ? item.quantity : 1.0;
      final roundedUnit = ((newLineSub / qty) * 100).round() / 100.0;
      item.manualUnitPrice = roundedUnit;
      item.manualSubtotal = newLineSub;
    }
  }

  void removeFromCart(CartItem cartItem) {
    final activeGlobalFreight = _checkoutSupplierFreightAmount;
    final activeGlobalPass = _checkoutSupplierFreightPassToCustomer;
    if (_preGlobalFreightSnapshots.isNotEmpty) {
      _restorePreGlobalFreightSnapshots();
    }
    _cart.remove(cartItem);
    if (_cart.isEmpty) {
      _checkoutDraft = null;
      _checkoutSupplierFreightAmount = 0.0;
      _checkoutSupplierFreightPassToCustomer = false;
    } else if (activeGlobalFreight > 0.009) {
      applyCheckoutSupplierFreight(
        activeGlobalFreight,
        passToCustomer: activeGlobalPass,
        notify: false,
      );
    }
    notifyListeners();
  }

  String _defaultTierStr = 'base';
  String? _defaultTierLabel;

  void setDefaultTier(String tier, String? label) {
    _defaultTierStr = tier;
    _defaultTierLabel = label;
  }

  void clearCart() {
    _preGlobalFreightSnapshots.clear();
    _checkoutSupplierFreightAmount = 0.0;
    _checkoutSupplierFreightPassToCustomer = false;
    _cart.clear();
    _checkoutDraft = null;
    _selectedCustomer = null;
    _lastSelectedCustomer = null;
    _overrideIibbPerceptionRate = null;
    _activePendingSaleId = null;
    _activeQuoteId = null;
    _recalledUserName = null;
    _errorMessage = null;
    _isShiftClosed = false;
    _pendingFiscalInvoiceData = null;
    _authorizedDiscountPin = null;
    _authorizedExpiredBatchPin = null;
    // No reseteamos estas variables aquí porque la UI las necesita
    // inmediatamente después de la venta para mostrar el PDF Split.
    // _wasLastSaleDispatched = false;
    // _lastDeliveryNote = null;
    // Reseteamos el flete a 0.0 para que el carrito vacío muestre $0
    _shippingCost = 0.0;
    
    // Reseteamos el estado de logística para la próxima venta
    _currentRequiresDispatch = false;
    _currentFulfillmentStatus = 'pending';

    // Reset price tier al nivel bloqueado de la terminal o base
    _activeTier = _defaultTierStr == 'wholesale' ? PriceTier.wholesale
                : _defaultTierStr == 'card' ? PriceTier.card
                : _defaultTierStr.startsWith('custom_') ? PriceTier.custom
                : PriceTier.base;
    _customTierLabel = _defaultTierStr.startsWith('custom_') ? _defaultTierLabel : null;
    notifyListeners();
  }

  /// Carga un presupuesto en el carrito. Asume que Items ya vienen hidratados.
  /// Propaga el nivel de precio activo al momento de la carga para que los
  /// factores mayorista/tarjeta/custom se apliquen correctamente.
  void loadQuoteToCart(Quote quote, {BusinessSettings? settings, List<Customer>? availableCustomers}) {
    clearCart();
    _activeQuoteId = quote.id;

    // Intentar matchear el tier del presupuesto con el POS
    if (quote.priceList == 'wholesale') {
      setPriceTier(PriceTier.wholesale);
    } else if (quote.priceList == 'card') {
      setPriceTier(PriceTier.card);
    } else if (quote.priceList == 'base' || quote.priceList == 'Minorista') {
      setPriceTier(PriceTier.base);
    } else {
      // Buscar en listas custom
      final customTiers = settings?.customPriceTiers ?? [];
      final match = customTiers.firstWhere(
        (t) => t['name'] == quote.priceList,
        orElse: () => <String, dynamic>{},
      );
      if (match.isNotEmpty) {
        final mod = (match['modifier'] as num?)?.toDouble() ?? 0.0;
        setPriceTier(
          PriceTier.custom,
          customFactor: 1.0 + (mod / 100),
          customLabel: quote.priceList,
        );
      }
    }

    for (var item in quote.items) {
      if (item.product != null) {
        final prod = item.product!;
        double calculatedCustomFactor = _activeTier == PriceTier.custom ? _currentCustomFactor : 1.0;
        if (_activeTier == PriceTier.custom &&
            item.unitPrice > 0 &&
            prod.sellingPrice > 0 &&
            (item.unitPrice - prod.sellingPrice).abs() > 0.001) {
          calculatedCustomFactor = item.unitPrice / prod.sellingPrice;
        }
        final hasHigherBasePrice = _activeTier == PriceTier.base &&
            item.unitPrice > prod.sellingPrice + 0.009;
        // Si el precio pactado en el presupuesto es menor al precio de lista actual,
        // congelamos ese precio en agreedUnitPrice (sin inventar una "Oferta")
        final hasDiscountedPrice = item.unitPrice < prod.sellingPrice - 0.009 && item.unitPrice > 0;
        final customDesc = (item.productName.trim().isNotEmpty &&
                item.productName.trim() != prod.name.trim())
            ? item.productName.trim()
            : null;
        _cart.add(CartItem(
          product: prod,
          quantity: item.quantity,
          activeTier: _activeTier,
          wholesaleFactor: _currentWholesaleFactor,
          cardFactor: _currentCardFactor,
          customFactor: calculatedCustomFactor,
          customTierLabel: _customTierLabel,
          agreedUnitPrice: hasDiscountedPrice ? item.unitPrice : null,
          manualUnitPrice: hasHigherBasePrice ? item.unitPrice : null,
          cardSurchargeOnOffersMode: _cardSurchargeOnOffersMode,
          discountTierOnOffersMode: _discountTierOnOffersMode,
          ignoreFixedPrices: _ignoreProductFixedPrices,
          customDescription: customDesc,
          customDetails: item.customDetails,
        ));
      } else {
        final tempName = item.productName.trim().isNotEmpty
            ? item.productName.trim()
            : 'Producto Rápido';
        final tempProd = Product(
          id: 0,
          name: tempName,
          internalCode: 'TEMP-POS',
          costPrice: 0.0,
          sellingPrice: item.unitPrice,
          stock: 0.0,
          active: true,
          isSoldByWeight: false,
        );
        _cart.add(CartItem(
          product: tempProd,
          quantity: item.quantity,
          activeTier: PriceTier.base,
          wholesaleFactor: 1.0,
          cardFactor: 1.0,
          customFactor: 1.0,
          isTemporary: true,
          customDescription: tempName,
          customDetails: item.customDetails,
        ));
      }
    }

    // Intentar vincular cliente si el nombre del presupuesto coincide con un cliente registrado
    if (quote.customerName != null && quote.customerName!.isNotEmpty && availableCustomers != null) {
      final matchingCustomers = availableCustomers.where(
        (c) => c.name.trim().toLowerCase() == quote.customerName!.trim().toLowerCase()
      ).toList();
      if (matchingCustomers.length == 1) {
        _selectedCustomer = matchingCustomers.first;
        _lastSelectedCustomer = _selectedCustomer;
      }
    }

    notifyListeners();
  }

  void clearRecall() {
    _activePendingSaleId = null;
    clearCart();
  }

  /// Restaura el carrito al estado de la última venta procesada.
  /// Usado por el flujo de anulación en la vista previa del comprobante.
  void restoreLastSaleCart() {
    _cart.clear();
    _cart.addAll(_lastSaleCart);
    _shippingCost = _lastSaleShippingCost ?? 0.0;
    notifyListeners();
  }

  void recallOrderToCart(Map<String, dynamic> sale, {List<Customer>? availableCustomers}) {
    clearCart();
    // Use un temporizador mínimo o asegure que se haya limpiado el carrito (ya es sincrónico).

    final saleId = (sale['id'] as num).toInt();
    final rawItems = (sale['items'] as List?) ?? [];
    final priceList = sale['price_list']?.toString() ?? 'base';

    // Restaurar el tier/price_list de la orden en espera
    if (priceList == 'wholesale') {
      setPriceTier(PriceTier.wholesale);
    } else if (priceList == 'card') {
      setPriceTier(PriceTier.card);
    } else if (priceList == 'base' || priceList == 'Minorista') {
      setPriceTier(PriceTier.base);
    } else {
      // Lista custom - usamos el nombre de la lista como label
      setPriceTier(PriceTier.custom, customFactor: 1.0, customLabel: priceList);
    }

    final List<CartItem> recalledItems = rawItems.map<CartItem>((itemMap) {
      final prod = itemMap['product'] as Map<String, dynamic>? ?? {};
      final unitPriceCharged = double.tryParse(itemMap['unit_price'].toString()) ?? 0.0;
      final originalSellingPrice = double.tryParse(prod['selling_price']?.toString() ?? '') ?? unitPriceCharged;
      final resolvedIvaRate = double.tryParse(itemMap['iva_rate']?.toString() ?? '') ??
          double.tryParse(prod['iva_rate']?.toString() ?? '') ??
          21.0;
      final resolvedIsService = itemMap['is_service'] == true ||
          itemMap['is_service'] == 1 ||
          prod['is_service'] == true ||
          prod['is_service'] == 1;
      final product = Product(
        id: (prod['id'] as num?)?.toInt() ?? 0,
        name: itemMap['product_name']?.toString() ??
            prod['name']?.toString() ??
            'Producto',
        barcode: prod['barcode']?.toString(),
        internalCode: prod['internal_code']?.toString() ?? '',
        costPrice: double.tryParse(prod['cost_price']?.toString() ?? '0') ?? 0,
        sellingPrice: originalSellingPrice,
        ivaRate: resolvedIvaRate,
        priceWholesale: double.tryParse(prod['price_wholesale']?.toString() ?? ''),
        priceCard: double.tryParse(prod['price_card']?.toString() ?? ''),
        stock: double.tryParse(prod['stock']?.toString() ?? '0') ?? 0.0,
        active: true,
        isSoldByWeight:
            prod['is_sold_by_weight'] == true || prod['is_sold_by_weight'] == 1,
        isService: resolvedIsService,
        calcConfig: ProductModel.parseCalcConfig(prod['calc_config']),
      );

      // Calcular el factor real solo cuando estamos en lista custom y el precio pactado difiere.
      // En Base, los acuerdos menores van a agreedUnitPrice y los mayores a manualUnitPrice.
      double calculatedCustomFactor = _activeTier == PriceTier.custom ? _currentCustomFactor : 1.0;
      if (_activeTier == PriceTier.custom &&
          unitPriceCharged > 0 &&
          originalSellingPrice > 0 &&
          (unitPriceCharged - originalSellingPrice).abs() > 0.001) {
        calculatedCustomFactor = unitPriceCharged / originalSellingPrice;
      }

      // Si el precio pactado es menor al de lista, congelarlo en agreedUnitPrice
      // (separado de promotionalPrice para no inventar una etiqueta de "Oferta")
      final hasDiscountedPrice = unitPriceCharged < originalSellingPrice - 0.009 && unitPriceCharged > 0;
      final hasHigherBasePrice = _activeTier == PriceTier.base &&
          unitPriceCharged > originalSellingPrice + 0.009;

      final isTempItem = itemMap['is_temporary'] == true ||
          itemMap['is_temporary'] == 1 ||
          prod['id'] == null;
      final customDesc = itemMap['custom_description']?.toString();
      final customDet = itemMap['custom_details']?.toString();
      final itemUnitCost = double.tryParse(itemMap['unit_cost_price']?.toString() ?? '');
      final hasCustomCostOverride = !isTempItem &&
          itemUnitCost != null &&
          itemUnitCost >= 0 &&
          (itemUnitCost - product.costPrice).abs() > 0.005;

      final itemSubtotal = double.tryParse(itemMap['subtotal']?.toString() ?? '');
      final itemQty = double.tryParse(itemMap['quantity'].toString()) ?? 1.0;
      final calcSub = ((unitPriceCharged * itemQty) * 100).roundToDouble() / 100.0;
      final hasLotRoundingSubtotal = itemSubtotal != null &&
          itemSubtotal > 0 &&
          (itemSubtotal - calcSub).abs() >= 0.005 &&
          (itemSubtotal - calcSub).abs() <= ((0.02 * itemQty.abs()) > 0.05 ? (0.02 * itemQty.abs()) : 0.05) + 0.001;

      return CartItem(
        product: product,
        quantity: itemQty,
        activeTier: _activeTier,
        wholesaleFactor: _currentWholesaleFactor,
        cardFactor: _currentCardFactor,
        customFactor: calculatedCustomFactor,
        customTierLabel: _customTierLabel,
        agreedUnitPrice: hasDiscountedPrice ? unitPriceCharged : null,
        manualUnitPrice: hasHigherBasePrice ? unitPriceCharged : null,
        cardSurchargeOnOffersMode: _cardSurchargeOnOffersMode,
        discountTierOnOffersMode: _discountTierOnOffersMode,
        ignoreFixedPrices: _ignoreProductFixedPrices,
        isTemporary: isTempItem,
        customDescription: customDesc,
        customDetails: customDet,
        manualCostPrice: hasCustomCostOverride ? itemUnitCost : null,
        manualSubtotal: hasLotRoundingSubtotal ? itemSubtotal : null,
      );
    }).toList();

    _cart.addAll(recalledItems);
    _activePendingSaleId = saleId;
    _shippingCost = double.tryParse(sale['shipping_cost']?.toString() ?? '0') ?? 0.0;
    _recalledUserName = sale['user']?['name']?.toString();

    // Restaurar cliente si estaba asignado a la orden en espera (soporta objeto anidado v2.0+ y customer_id plano v1.8.5)
    if (sale['customer'] != null && sale['customer'] is Map<String, dynamic>) {
      _selectedCustomer = Customer.fromJson(sale['customer'] as Map<String, dynamic>);
      _lastSelectedCustomer = _selectedCustomer;
    } else if (sale['customer_id'] != null && availableCustomers != null) {
      final cid = (sale['customer_id'] as num?)?.toInt() ?? int.tryParse(sale['customer_id'].toString());
      if (cid != null) {
        final match = availableCustomers.where((c) => c.id == cid).toList();
        if (match.isNotEmpty) {
          _selectedCustomer = match.first;
          _lastSelectedCustomer = _selectedCustomer;
        }
      }
    }

    // Al recuperar, mantenemos el despacho desactivado por defecto para que el cajero
    // lo active manualmente si corresponde, evitando cobros automáticos inesperados.
    _currentRequiresDispatch = false;
    _currentFulfillmentStatus = 'pending';
    
    notifyListeners();
  }

  Future<List<Product>> search(String query) async {
    try {
      return await searchProductsUseCase(query);
    } catch (e) {
      _errorMessage = e.toString();
      notifyListeners();
      return [];
    }
  }

  Future<void> loadPaymentMethods() async {
    try {
      final list = await repository.fetchPaymentMethods();
      _paymentMethods = list.map((m) => PaymentMethod.fromJson(m)).toList();
      notifyListeners();
    } catch (e) {
      debugPrint('Error loading payment methods: $e');
    }
  }

  Future<bool> updatePaymentMethodSurcharge(int id, double newSurcharge) async {
    try {
      await repository.updatePaymentMethodSurcharge(id, newSurcharge);

      // Update local memory without refreshing the entire list to avoid UI flicker
      final idx = _paymentMethods.indexWhere((m) => m.id == id);
      if (idx != -1) {
        final old = _paymentMethods[idx];
        _paymentMethods[idx] = PaymentMethod(
          id: old.id,
          name: old.name,
          code: old.code,
          surchargeType: old.surchargeType,
          surchargeValue: newSurcharge,
          isCash: old.isCash,
          isActive: old.isActive,
          sortOrder: old.sortOrder,
        );
        notifyListeners();
      }
      return true;
    } catch (e) {
      debugPrint('Error updating surcharge: $e');
      return false;
    }
  }

  // ─────────────────────────────────────────────────────────────────
  // FLUJO NORMAL: Cobrar directamente
  // ─────────────────────────────────────────────────────────────────
  Future<bool> processCheckout({
    required int shiftId,
    required double totalSurcharge,
    required List<Map<String, dynamic>> payments,
    required double tenderedAmount,
    required double changeAmount,
    required String printerFormat,
    required LocalTerminalProvider localTerminal,
    int? userId,
    int? customerId,
    String? userName,
    BusinessSettings? settings,
    bool showPreview = true,
    bool requiresDispatch = false,
    String fulfillmentStatus = 'pending',
    dynamic checkDetails,
    String? deliveryAddress,
    double? iibbPerceptionAmount,
    double? iibbPerceptionRate,
    String? clientTransactionId,
  }) async {
    if (_cart.isEmpty || _isLoading) return false;

    _isLoading = true;
    _checkoutStageLabel = 'Registrando cobro...';
    _errorMessage = null;
    _printerWarning = null;
    _wasLastSaleDispatched = false;
    _lastDeliveryNote = null;
    notifyListeners();

    final cartSnapshot = List<CartItem>.from(_cart);
    final recalledUserSnapshot = _recalledUserName;
    final customerSnapshot = _selectedCustomer;
    // Solo aplicamos flete al comprobante si se requiere despacho y no es entrega inmediata
    final shippingCostSnapshot = (requiresDispatch && fulfillmentStatus == 'pending') ? _shippingCost : 0.0;
    final effectivePerceptionAmount = iibbPerceptionAmount ?? this.iibbPerceptionAmount;
    final effectivePerceptionRate = iibbPerceptionRate ??
        (this.iibbPerceptionRate > 0
            ? this.iibbPerceptionRate
            : (_overrideIibbPerceptionRate != null ? 0.0 : null));
    final totalSnapshot = ((cartSubtotal + effectivePerceptionAmount + shippingCostSnapshot) * 100).roundToDouble() / 100.0;
    final totalSavingsSnapshot = cartTotalSavings;
    final tierSurchargeSnapshot = cartTotalSurcharge;
    final grossSubtotalSnapshot = cartGrossSubtotal;
    final discountLabelSnapshot = activeTierDiscountLabel;

    try {
      String? extractedSaleId;

      if (_activePendingSaleId != null) {
        final success = await payPendingSale(
          saleId: _activePendingSaleId!,
          saleTotal: totalSnapshot,
          totalSurcharge: totalSurcharge,
          iibbPerceptionAmount: effectivePerceptionAmount,
          iibbPerceptionRate: effectivePerceptionRate,
          payments: payments,
          tenderedAmount: tenderedAmount,
          changeAmount: changeAmount,
          shiftId: shiftId,
          localTerminal: localTerminal,
          userName: userName,
          settings: settings,
          userId: userId,
          customerId: customerId ?? _selectedCustomer?.id,
          items: cartSnapshot,
          shippingCost: shippingCostSnapshot,
          checkDetails: checkDetails,
        );
        if (!success) {
          // El error se seteó dentro de payPendingSale
          return false;
        }
        extractedSaleId = _activePendingSaleId!.toString();
      } else {
        final result = await processSaleUseCase(
          total: ((totalSnapshot - shippingCostSnapshot) * 100).roundToDouble() / 100.0,
          totalSurcharge: totalSurcharge,
          iibbPerceptionAmount: effectivePerceptionAmount,
          iibbPerceptionRate: effectivePerceptionRate,
          payments: payments,
          tenderedAmount: tenderedAmount,
          changeAmount: changeAmount,
          shiftId: shiftId,
          items: cartSnapshot,
          userId: userId,
          customerId: customerId,
          quoteId: _activeQuoteId,
          status: 'completed',
          shippingCost: shippingCostSnapshot,
          requiresDispatch: requiresDispatch,
          fulfillmentStatus: fulfillmentStatus,
          checkDetails: checkDetails,
          deliveryAddress: deliveryAddress,
          priceList: _activeTier == PriceTier.base ? 'Minorista' : (_customTierLabel ?? _activeTier.toString().split('.').last),
          clientTransactionId: clientTransactionId,
        );

        // processSaleUseCase retorna entidad Sale
        extractedSaleId = result.id.toString();
        _lastDeliveryNote = result.deliveryNote;
      }

      if (requiresDispatch && _lastDeliveryNote == null) {
        _lastDeliveryNote = {
          'id': int.tryParse(extractedSaleId) ?? 0,
          'sale_id': int.tryParse(extractedSaleId) ?? 0,
          'status': fulfillmentStatus,
          if (deliveryAddress != null && deliveryAddress.trim().isNotEmpty)
            'delivery_address': deliveryAddress.trim(),
          'customer': customerSnapshot != null
              ? {
                  'id': customerSnapshot.id,
                  'name': customerSnapshot.name,
                  'document_number': customerSnapshot.documentNumber,
                  'tax_condition': customerSnapshot.taxCondition,
                  'fiscal_address': customerSnapshot.fiscalAddress,
                  'delivery_address': customerSnapshot.deliveryAddress,
                  'phone': customerSnapshot.phone,
                }
              : {'name': 'Consumidor Final'},
          'items': cartSnapshot
              .map((item) => {
                    'product_id': item.product.id,
                    'product_name': item.effectiveDisplayName,
                    'custom_description': item.customDescription,
                    'custom_details': item.customDetails,
                    'is_temporary': item.isTemporary,
                    'quantity': item.quantity,
                    'quantity_purchased': item.quantity,
                    'quantity_delivered':
                        fulfillmentStatus == 'delivered' ? item.quantity : 0.0,
                    'purchased_quantity': item.quantity,
                    'delivered_quantity':
                        fulfillmentStatus == 'delivered' ? item.quantity : 0.0,
                    'product': {
                      'id': item.product.id,
                      'name': item.effectiveDisplayName,
                      'internal_code': item.product.internalCode,
                      'is_sold_by_weight': item.product.isSoldByWeight,
                    },
                  })
              .toList(),
        };
      }

      // Emisión de Factura Fiscal Electrónica ARCA/AFIP si fue requerida
      // Para ventas pendientes, payPendingSale ya emitió y seteó _lastElectronicInvoice.
      if (_activePendingSaleId == null) {
        _lastElectronicInvoice = null;
        final fiscalData = _pendingFiscalInvoiceData;
        _pendingFiscalInvoiceData = null; // Se consume una sola vez
        if (fiscalData != null) {
          final sId = int.tryParse(extractedSaleId);
          if (sId != null) {
            _setCheckoutStage('Autorizando CAE en ARCA...');
            try {
              final invRes = await issueFiscalInvoice(sId, fiscalData);
              if (invRes != null && invRes['invoice'] != null) {
                _lastElectronicInvoice = invRes['invoice'] as Map<String, dynamic>;
              }
            } catch (e) {
              debugPrint('Rollback de venta por rechazo fiscal duro: $e');
              bool rolledBack = false;
              try {
                rolledBack = await voidPendingOrder(
                  sId,
                  shiftId: shiftId,
                  fiscalRollback: true,
                  voidReason: 'Rollback automático por rechazo fiscal ARCA',
                );
              } catch (rollbackError) {
                debugPrint('Error en rollback automático: $rollbackError');
              }
              final cleanErr = e.toString().replaceAll('Exception: ', '');
              if (rolledBack) {
                _errorMessage = 'ARCA rechazó la factura: $cleanErr';
                _isLoading = false;
                notifyListeners();
                return false;
              } else {
                // F3-AFIP-03 / FN-F3-06: Si la anulación automática no pudo completarse,
                // no retornamos false para evitar que un reintento duplique el cobro de una venta ya asentada.
                _lastElectronicInvoice = null;
                _printerWarning =
                    'ARCA rechazó la factura ($cleanErr). La venta #$sId quedó registrada como Ticket No Fiscal; puede emitir la factura desde Historial de Ventas.';
              }
            }
          }
        }
      }

      // ── Lógica de Resolución de Pagos ──
      // Resolvemos los nombres de los métodos de pago para los comprobantes
      final resolvedPayments = (payments.map((p) {
        final id = (p['payment_method_id'] as num?)?.toInt();
        final method = _paymentMethods.firstWhere(
          (m) => m.id == id,
          orElse: () => PaymentMethod(
            id: id ?? 0,
            name: p['method_name']?.toString() ?? 'PAGO',
            code: '',
            surchargeType: 'none',
            surchargeValue: 0,
            isCash: false,
            isActive: true,
            sortOrder: 0,
          ),
        );
        final amount = (p['total_amount'] as num?)?.toDouble() ??
            (p['base_amount'] as num?)?.toDouble() ??
            0.0;
        final transferAlias = p['transfer_account_alias']?.toString().trim();
        final transferSender = p['transfer_sender_name']?.toString().trim();
        final displayName = (transferAlias != null && transferAlias.isNotEmpty)
            ? '${method.name} ($transferAlias)'
            : method.name;

        return {
          'name': displayName, // Para la impresora térmica (pd['name'])
          'payment_method': {
            'name': displayName,
            'code': method.code,
          }, // Para el PDF A4 (p['payment_method']['name'])
          'amount': amount,
          'transfer_account_alias': transferAlias,
          'transfer_sender_name': transferSender,
          '_isCash': method.isCash,
        };
      }).toList()
        ..sort((a, b) {
          final aCash = (a['_isCash'] as bool?) ?? false;
          final bCash = (b['_isCash'] as bool?) ?? false;
          if (aCash == bCash) return 0;
          return aCash ? -1 : 1; // efectivo primero
        }));

      _lastSaleId = int.tryParse(extractedSaleId);
      _lastSaleTotal = totalSnapshot;
      _lastSaleShippingCost = shippingCostSnapshot;
      _lastTenderedAmount = tenderedAmount;
      _lastChangeAmount = changeAmount;
      _lastSurchargeAmount = totalSurcharge;
      _lastSalePayments =
          resolvedPayments; // Guardamos la versión resuelta con nombres
      _wasLastSaleDispatched = requiresDispatch;
      _lastSalePrinted = settings != null;
      _previewHandledInProvider = false;

      // Guardar snapshot del carrito ANTES de limpiarlo (lo necesita el dialog de Remito)
      _lastSaleCart = List<CartItem>.from(_cart);
      clearCart();

      // ── Lógica de Impresión (A4 o Térmica) ──
      // Solo se imprime si el usuario activó "Imprimir Comprobante" (settings != null).
      if (settings != null) {
        _setCheckoutStage('Preparando comprobante...');
        try {
        if (localTerminal.printerFormat.startsWith('a4')) {
          final isDeliveredNow = fulfillmentStatus == 'delivered';
          {
            // settings no es null aquí (garantizado por el guard externo)
            final salePayload = {
              'id': extractedSaleId,
              'iibb_perception_amount': effectivePerceptionAmount,
              'iibb_perception_rate': effectivePerceptionRate,
              'items': cartSnapshot.map((i) => {
                'product_name': i.effectiveDisplayName,
                'custom_description': i.customDescription,
                'custom_details': i.customDetails,
                'is_temporary': i.isTemporary,
                'quantity': i.quantity,
                'unit_price': i.unitPrice,
                'subtotal': i.subtotal,
                'iva_rate': i.product.ivaRate,
                'is_service': i.product.isService,
                'regular_price': i.effectiveRegularUnitPrice,
                'regular_subtotal': i.regularSubtotal,
                'discount_amount': i.discountSavings,
                'has_discount': i.hasDiscount,
                'discount_label': i.hasActiveOffer
                    ? i.offerBadgeLabel
                    : (i.hasAgreedPrice
                        ? 'Precio pactado'
                        : (i.promotionalLabel ?? '')),
                'surcharge_amount': i.surchargeAmount,
                'product': {
                  'name': i.effectiveDisplayName,
                  'internal_code': i.product.internalCode,
                  'is_sold_by_weight': i.product.isSoldByWeight,
                  'is_service': i.product.isService,
                  'iva_rate': i.product.ivaRate,
                  'selling_price': i.effectiveRegularUnitPrice,
                }
              }).toList(),
              'subtotal_list': grossSubtotalSnapshot,
              'discount_amount': totalSavingsSnapshot,
              'tier_surcharge_amount': tierSurchargeSnapshot,
              'discount_label': discountLabelSnapshot,
              'total': totalSnapshot,
              'shipping_cost': shippingCostSnapshot,
              'surcharge_amount': totalSurcharge,
              'tendered_amount': tenderedAmount,
              'change_amount': changeAmount,
              'payments': resolvedPayments,
              'customer': {
                'name': customerSnapshot?.name ?? 'Consumidor Final',
                if (customerSnapshot?.documentNumber != null)
                  'document_number': customerSnapshot!.documentNumber,
                if (customerSnapshot?.taxCondition != null)
                  'tax_condition': customerSnapshot!.taxCondition,
                if (customerSnapshot?.fiscalAddress != null)
                  'fiscal_address': customerSnapshot!.fiscalAddress,
                if (customerSnapshot?.deliveryAddress != null)
                  'delivery_address': customerSnapshot!.deliveryAddress,
              },
              if (deliveryAddress != null && deliveryAddress.trim().isNotEmpty)
                'delivery_address': deliveryAddress.trim(),
              'customer_name': customerSnapshot?.name ?? 'Consumidor Final',
              'electronic_invoice': _lastElectronicInvoice,
              'user': {'name': recalledUserSnapshot ?? userName},
              'cashier': {'name': userName},
            };

            Future<Uint8List>? pdfBytesFuture;
            Future<Uint8List> loadPdfBytes() {
              if (_lastElectronicInvoice != null) {
                return pdfBytesFuture ??=
                    AfipFiscalPdfService.generateFiscalInvoice(
                  sale: salePayload,
                  electronicInvoice: _lastElectronicInvoice!,
                  deliveryNote: (requiresDispatch &&
                          isDeliveredNow &&
                          _lastDeliveryNote != null)
                      ? _lastDeliveryNote
                      : null,
                  businessSettings: settings,
                  paperSize: localTerminal.pdfPaperSize,
                );
              } else if (requiresDispatch &&
                  isDeliveredNow &&
                  _lastDeliveryNote != null) {
                return pdfBytesFuture ??=
                    A4SplitPdfService.generateA4SplitReceiptAndDispatch(
                  sale: salePayload,
                  deliveryNote: _lastDeliveryNote!,
                  businessName: settings.companyName ?? 'Mi Negocio',
                  businessAddress: settings.address,
                  phone: settings.phone ?? '',
                  cuit: settings.taxId ?? '',
                  taxCondition: settings.taxCondition,
                  iibb: settings.iibb,
                  activityStartDate: settings.activityStartDate,
                  vendorName: userName,
                  paperSize: localTerminal.pdfPaperSize,
                  businessSettings: settings,
                );
              } else {
                return pdfBytesFuture ??=
                    A4SplitPdfService.generateA4SingleReceipt(
                  sale: salePayload,
                  businessName: settings.companyName ?? 'Mi Negocio',
                  businessAddress: settings.address,
                  phone: settings.phone ?? '',
                  cuit: settings.taxId ?? '',
                  taxCondition: settings.taxCondition,
                  iibb: settings.iibb,
                  activityStartDate: settings.activityStartDate,
                  vendorName: userName,
                  paperSize: localTerminal.pdfPaperSize,
                  businessSettings: settings,
                );
              }
            }

            final eagerFuture = loadPdfBytes();

            final ctx = AppConfig.navigatorKey.currentContext;
            if (ctx != null && ctx.mounted) {
              _previewHandledInProvider = true;
              if (showPreview) {
                final paperSize = localTerminal.pdfPaperSize;
                _setCheckoutStage('Comprobante en pantalla...');
                final result = await showDialog<String>(
                  context: ctx,
                  barrierDismissible: true,
                  builder: (dialogCtx) {
                    bool isVoiding = false;
                    return StatefulBuilder(
                      builder: (context, setState) {
                        return AppPdfPreviewModal(
                          title: 'Vista Previa - Venta #$extractedSaleId',
                          subtitle:
                              'Comprobante emitido • Hoja ${pdfPaperSizeLabel(paperSize)}',
                          icon: Icons.picture_as_pdf_rounded,
                          accent: AppModalAccent.blue,
                          pdfFileName: 'Comprobante_$extractedSaleId.pdf',
                          initialPageFormat:
                              pdfPageFormatFromPaperSize(paperSize),
                          dpi: 160.0,
                          build: (format) => eagerFuture,
                          canClose: !isVoiding,
                          onClose: isVoiding
                              ? null
                              : () => Navigator.pop(dialogCtx),
                          headerTrailing: isVoiding
                              ? const Padding(
                                  padding:
                                      EdgeInsets.symmetric(horizontal: 12),
                                  child: SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: AppColors.dangerLight,
                                    ),
                                  ),
                                )
                              : OutlinedButton.icon(
                                  onPressed: () async {
                                    final confirm =
                                        await AppConfirmDialog.show(
                                      dialogCtx,
                                      title: '¿Anular Venta?',
                                      message:
                                          'Esta acción cancelará el cobro en el sistema y devolverá los productos al carrito.',
                                      confirmLabel: 'SÍ, ANULAR',
                                      cancelLabel: 'NO, VOLVER',
                                      icon: Icons.cancel_outlined,
                                      isDestructive: true,
                                    );

                                    if (confirm == true) {
                                      final hasPermission =
                                          await AdminPinDialog.protectAction(
                                        dialogCtx,
                                        action: 'Anulación de Venta',
                                        permissionKey: AppPermissions.voidSales,
                                        onAuthorized: () async {
                                          setState(() {
                                            isVoiding = true;
                                          });
                                          try {
                                            // 1. Anular en el servidor
                                            final success =
                                                await voidPendingOrder(
                                              int.parse(extractedSaleId!),
                                              shiftId: shiftId,
                                            );
                                            if (!success) {
                                              if (dialogCtx.mounted) {
                                                SnackBarService.error(
                                                  dialogCtx,
                                                  'No se pudo anular la venta: ${_errorMessage ?? "Error desconocido"}',
                                                );
                                              }
                                              setState(() {
                                                isVoiding = false;
                                              });
                                              return;
                                            }
                                            // 2. Restaurar carrito localmente
                                            _cart.clear();
                                            _cart.addAll(_lastSaleCart);
                                            _shippingCost =
                                                _lastSaleShippingCost ?? 0.0;
                                            notifyListeners();
                                            // 3. Salir de la vista previa indicando anulación
                                            if (dialogCtx.mounted) {
                                              SnackBarService.warning(
                                                dialogCtx,
                                                'Venta anulada. Los productos han vuelto al carrito.',
                                              );
                                              Navigator.pop(
                                                dialogCtx,
                                                'annulled',
                                              );
                                            }
                                          } catch (e) {
                                            if (dialogCtx.mounted) {
                                              SnackBarService.error(
                                                dialogCtx,
                                                'Error al anular: $e',
                                              );
                                            }
                                            setState(() {
                                              isVoiding = false;
                                            });
                                          }
                                        },
                                      );

                                      if (hasPermission != true) {
                                        setState(() {
                                          isVoiding = false;
                                        });
                                      }
                                    }
                                  },
                                  icon: const Icon(
                                    Icons.delete_forever_rounded,
                                    size: 17,
                                  ),
                                  label:
                                      const Text('ANULAR COBRO Y VOLVER'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor:
                                        const Color(0xFFFCA5A5),
                                    backgroundColor: AppColors.danger
                                        .withValues(alpha: 0.22),
                                    side: BorderSide(
                                      color: AppColors.dangerLight
                                          .withValues(alpha: 0.55),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    textStyle: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                        );
                      },
                    );
                  },
                );


                if (result == 'annulled') {
                  _errorMessage = 'ANNULLED';
                  return false;
                }
              } else {
                final pdfBytes = await eagerFuture;
                await Printing.layoutPdf(
                  onLayout: (_) async => pdfBytes,
                  name: 'Comprobante_$extractedSaleId',
                );
              }
            }
          }
          // ── Apertura de gaveta en formato A4 si hubo pago en Efectivo ──
          if ((_hasCashInPayments(resolvedPayments) || tenderedAmount > 0) &&
              localTerminal.autoOpenCashDrawer) {
            try {
              await _activePrinter.openCashDrawer(localTerminal);
            } catch (e) {
              debugPrint('=== Drawer Kick Aislado (A4) no bloqueante: $e ===');
            }
          }
        } else {
          // Ruta Térmica: leer hardware 100% del LocalTerminalProvider
          final isNarrow = localTerminal.printerFormat == 'thermal_58';
          final paperWidth =
              isNarrow ? ThermalPaperWidth.mm58 : ThermalPaperWidth.mm80;
          ThermalPaperWidth selectedWidth = paperWidth;
          bool confirmedToPrint = true;

          // Mostrar Vista Previa Térmica DESPUÉS de que la venta y ARCA emitieron el comprobante real (igual que A4)
          if (showPreview) {
            final ctx = AppConfig.navigatorKey.currentContext;
            if (ctx != null && ctx.mounted) {
              _setCheckoutStage('Comprobante en pantalla...');
              confirmedToPrint = await TicketPreviewDialog.show(
                ctx,
                title:
                    'Vista Previa — ${_lastElectronicInvoice != null ? "Ticket Fiscal ARCA" : "Ticket"} ${isNarrow ? "58mm" : "80mm"}',
                paperWidth: paperWidth,
                onConfirmPrintWithWidth: (w) => selectedWidth = w,
                receiptBuilder: (w) => ThermalReceiptWidget(
                  paperWidth: w,
                  businessSettings: settings,
                  items: cartSnapshot,
                  payments: resolvedPayments,
                  total: totalSnapshot,
                  surchargeAmount: totalSurcharge,
                  discountAmount: totalSavingsSnapshot,
                  discountLabel: discountLabelSnapshot,
                  shippingCost: shippingCostSnapshot,
                  tenderedAmount: tenderedAmount,
                  changeAmount: changeAmount,
                  iibbPerceptionAmount: effectivePerceptionAmount,
                  iibbPerceptionRate: effectivePerceptionRate ?? 0.0,
                  electronicInvoice: _lastElectronicInvoice,
                  deliveryNote: (requiresDispatch &&
                          fulfillmentStatus == 'delivered' &&
                          _lastDeliveryNote != null)
                      ? _lastDeliveryNote
                      : null,
                  saleNumber: extractedSaleId,
                  cashierName: userName,
                  customerName:
                      _lastElectronicInvoice?['receiver_name']?.toString() ??
                          customerSnapshot?.name,
                  customerDoc:
                      _lastElectronicInvoice?['doc_number']?.toString() ??
                          customerSnapshot?.documentNumber,
                  customerAddress:
                      _lastElectronicInvoice?['receiver_address']?.toString() ??
                          customerSnapshot?.fiscalAddress ??
                          customerSnapshot?.deliveryAddress ??
                          deliveryAddress,
                ),
              );
            }
          }

          if (confirmedToPrint) {
            final selectedPaperStr =
                selectedWidth == ThermalPaperWidth.mm58 ? '58mm' : '80mm';
            _activePrinter.electronicInvoice = _lastElectronicInvoice;
            if (requiresDispatch &&
                fulfillmentStatus == 'delivered' &&
                _lastDeliveryNote != null) {
              // SPLIT TICKET: Venta + Remito en el mismo rollo (58mm y 80mm, Fiscal y No Fiscal)
              await _activePrinter.printSplitTicket(
                electronicInvoice: _lastElectronicInvoice,
                items: cartSnapshot,
                total: totalSnapshot,
                shippingCost: shippingCostSnapshot,
                settings: settings,
                localTerminal: localTerminal,
                deliveryNote: _lastDeliveryNote!,
                paymentDetails: resolvedPayments,
                receiptNumber: extractedSaleId,
                deliveryNoteNumber: _lastDeliveryNote!['id']?.toString(),
                userName: recalledUserSnapshot ?? userName,
                cashierName: userName,
                surchargeAmount: totalSurcharge,
                discountAmount: totalSavingsSnapshot,
                discountLabel: discountLabelSnapshot,
                tenderedAmount: tenderedAmount,
                changeAmount: changeAmount,
                customerName:
                    _lastElectronicInvoice?['receiver_name']?.toString() ??
                        _lastDeliveryNote!['sale']?['customer']?['name']
                            ?.toString() ??
                        _lastDeliveryNote!['sale']?['customer_name']
                            ?.toString() ??
                        customerSnapshot?.name,
                customerDoc:
                    _lastElectronicInvoice?['doc_number']?.toString() ??
                        customerSnapshot?.documentNumber,
                customerAddress:
                    _lastElectronicInvoice?['receiver_address']?.toString() ??
                        customerSnapshot?.fiscalAddress ??
                        customerSnapshot?.deliveryAddress ??
                        deliveryAddress,
                paperSizeOverride: selectedPaperStr,
                iibbPerceptionAmount: effectivePerceptionAmount,
                iibbPerceptionRate: effectivePerceptionRate ?? 0.0,
              );
            } else {
              await _activePrinter.printSaleTicket(
                electronicInvoice: _lastElectronicInvoice,
                items: cartSnapshot,
                total: totalSnapshot,
                settings: settings,
                localTerminal: localTerminal,
                paperSizeOverride: selectedPaperStr,
                paymentDetails: resolvedPayments,
                receiptNumber: extractedSaleId,
                userName: recalledUserSnapshot ?? userName,
                cashierName: userName,
                customerName:
                    _lastElectronicInvoice?['receiver_name']?.toString() ??
                        customerSnapshot?.name,
                customerDoc:
                    _lastElectronicInvoice?['doc_number']?.toString() ??
                        customerSnapshot?.documentNumber,
                customerAddress:
                    _lastElectronicInvoice?['receiver_address']?.toString() ??
                        customerSnapshot?.fiscalAddress ??
                        customerSnapshot?.deliveryAddress ??
                        deliveryAddress,
                surchargeAmount: totalSurcharge,
                discountAmount: totalSavingsSnapshot,
                discountLabel: discountLabelSnapshot,
                tenderedAmount: tenderedAmount,
                changeAmount: changeAmount,
                shippingCost: shippingCostSnapshot,
                iibbPerceptionAmount: effectivePerceptionAmount,
                iibbPerceptionRate: effectivePerceptionRate ?? 0.0,
              );
            }
          } else if ((_hasCashInPayments(resolvedPayments) ||
                  tenderedAmount > 0) &&
              localTerminal.autoOpenCashDrawer) {
            try {
              await _activePrinter.openCashDrawer(localTerminal);
            } catch (e) {
              debugPrint(
                  '=== Drawer Kick Aislado (preview cancelado) no bloqueante: $e ===');
            }
          }
        }
      } catch (e) {
        _printerWarning =
            'Venta exitosa, pero la impresora no responde: ${e.toString()}';
        debugPrint('=== Printer Error: $e ===');
      }
      } else if ((_hasCashInPayments(resolvedPayments) || tenderedAmount > 0) &&
          localTerminal.autoOpenCashDrawer) {
        // ── Drawer Kick Aislado: el cajero destildó "Imprimir Comprobante", pero cobró en Efectivo ──
        try {
          await _activePrinter.openCashDrawer(localTerminal);
        } catch (e) {
          debugPrint('=== Drawer Kick Aislado (sin ticket) no bloqueante: $e ===');
        }
      }

      // ── El Remito de Logística (Fricción Cero) ──
      // El backend PosController ya se encargó de crearlo atómicamente y retornarlo.
      // Si el backend no pudo crearlo o hubo un problema, ya lo capturaremos.
      // Ya extrajimos _lastDeliveryNote de la respuesta al inicio de esta función.

      return true;
    } on ClosedShiftException catch (e) {
      _isShiftClosed = true;
      _errorMessage = e.message;
      return false;
    } on SessionExpiredException catch (e) {
      // Sesión única: otro dispositivo inició sesión con este usuario.
      // Guardamos el mensaje con la key SESSION_EXPIRED para que la UI lo detecte.
      _errorMessage = 'SESSION_EXPIRED: ${e.message}';
      return false;
    } catch (e) {
      _errorMessage = e.toString();
      return false;
    } finally {
      _isLoading = false;
      _checkoutStageLabel = null;
      notifyListeners();
    }
  }

  // ─────────────────────────────────────────────────────────────────
  // FLUJO PREVENTA: Dejar en espera
  // ─────────────────────────────────────────────────────────────────
  Future<bool> holdOrder({
    required int shiftId,
    int? userId,
  }) async {
    if (_cart.isEmpty) return false;
    // Guard contra doble-click: solo permite un holdOrder a la vez
    if (_isHoldingOrder || _isLoading) return false;

    _isHoldingOrder = true;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    // Snapshot inmutable del carrito ANTES del await
    final cartSnapshot = List<CartItem>.from(_cart);
    final totalSnapshot = cartTotal;
    final shippingCostSnapshot = (_currentRequiresDispatch && _currentFulfillmentStatus == 'pending') ? _shippingCost : 0.0;

    try {
      await processSaleUseCase(
        total: ((totalSnapshot - shippingCostSnapshot) * 100).roundToDouble() / 100.0,
        totalSurcharge: 0,
        payments: [], // Dummy para ordenes pending, se ingora en el form request de laravel por el exclude_if
        shiftId: shiftId,
        items: cartSnapshot,
        userId: userId,
        customerId: _selectedCustomer?.id,
        status: 'pending',
        shippingCost: shippingCostSnapshot,
        priceList: _activeTier == PriceTier.base ? 'Minorista' : (_customTierLabel ?? _activeTier.toString().split('.').last),
      );

      clearCart();
      await loadPendingSales();
      return true;
    } on ClosedShiftException catch (e) {
      _isShiftClosed = true;
      _errorMessage = e.message;
      return false;
    } on SessionExpiredException catch (e) {
      _errorMessage = 'SESSION_EXPIRED: ${e.message}';
      return false;
    } catch (e) {
      _errorMessage = e.toString();
      return false;
    } finally {
      _isHoldingOrder = false;
      _isLoading = false;
      notifyListeners();
    }
  }

  // ─────────────────────────────────────────────────────────────────
  // Cargar lista de pendientes desde el backend
  // ─────────────────────────────────────────────────────────────────
  Future<void> loadPendingSales() async {
    _isPendingLoading = true;
    notifyListeners();
    try {
      _pendingSales = await repository.fetchPendingSales();
    } catch (e) {
      debugPrint('=== Error cargando pendientes: $e ===');
    } finally {
      _isPendingLoading = false;
      notifyListeners();
    }
  }

  // ─────────────────────────────────────────────────────────────────
  // Anular una orden pendiente (eliminarla y devolver stock)
  // ─────────────────────────────────────────────────────────────────
  Future<bool> voidPendingOrder(
    int saleId, {
    required int shiftId,
    bool fiscalRollback = false,
    String? voidReason,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      await repository.voidPendingSale(
        saleId,
        shiftId: shiftId,
        fiscalRollback: fiscalRollback,
        voidReason: voidReason,
      );

      if (_activePendingSaleId == saleId) {
        clearRecall();
      }

      await loadPendingSales();
      return true;
    } catch (e) {
      _errorMessage = e.toString();
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  // ─────────────────────────────────────────────────────────────────
  // Cobrar una orden pendiente
  // ─────────────────────────────────────────────────────────────────
  Future<bool> payPendingSale({
    required int saleId,
    required double saleTotal,
    required double totalSurcharge,
    required List<Map<String, dynamic>> payments,
    required double tenderedAmount,
    required double changeAmount,
    required int shiftId,
    required LocalTerminalProvider localTerminal,
    String? userName,
    BusinessSettings? settings,
    int? userId,
    int? customerId,
    List<CartItem>? items,
    bool showPreview = true,
    double shippingCost = 0.0,
    dynamic checkDetails,
    double? iibbPerceptionAmount,
    double? iibbPerceptionRate,
  }) async {
    _isLoading = true;
    if (items == null) {
      _checkoutStageLabel = 'Registrando cobro...';
    }
    _errorMessage = null;
    _printerWarning = null;
    _lastSalePrinted = settings != null;
    notifyListeners();

    try {
      await repository.payPendingSale(
        saleId: saleId,
        totalSurcharge: totalSurcharge,
        iibbPerceptionAmount: iibbPerceptionAmount,
        iibbPerceptionRate: iibbPerceptionRate,
        payments: payments,
        tenderedAmount: tenderedAmount,
        changeAmount: changeAmount,
        shiftId: shiftId,
        userId: userId,
        customerId: customerId,
        items: items,
        shippingCost: shippingCost,
        checkDetails: checkDetails,
      );

      // Emisión fiscal para venta pendiente si fue requerida
      // FN-F4-02: Limpiar factura previa antes de evaluar si esta venta en espera requiere emisión fiscal
      _lastElectronicInvoice = null;
      final fiscalData = _pendingFiscalInvoiceData;
      _pendingFiscalInvoiceData = null; // Se consume una sola vez
      if (fiscalData != null) {
        _setCheckoutStage('Autorizando CAE en ARCA...');
        try {
          final invRes = await issueFiscalInvoice(saleId, fiscalData);
          if (invRes != null && invRes['invoice'] != null) {
            _lastElectronicInvoice = invRes['invoice'] as Map<String, dynamic>;
          }
        } catch (e) {
          debugPrint('Contingencia / rechazo fiscal en payPendingSale: $e');
          _lastElectronicInvoice = null;
          final cleanErr = e.toString().replaceAll('Exception: ', '');
          _printerWarning =
              'No se pudo autorizar la Factura Fiscal en ARCA ($cleanErr). Se emite comprobante en contingencia; puede reintentar desde Historial de Ventas.';
        }
      }

      // Imprimir ticket si hay impresora configurada.
      // (Si items != null, significa que venimos desde processCheckout, que YA imprime el ticket)
      if (settings != null && items == null) {
        final safeSettings =
            settings; // non-nullable alias for Dart type promotion
        // Reconstruir CartItems desde el mapa en memoria para el ticket
        final pendingEntry = _pendingSales.firstWhere(
          (s) => s['id'] == saleId,
          orElse: () => <String, dynamic>{},
        );
        final rawItems = (pendingEntry['items'] as List?) ?? [];
        final ticketItems = rawItems.map<CartItem>((itemMap) {
          final prod = itemMap['product'] as Map<String, dynamic>? ?? {};
          final ivaRateVal = double.tryParse(
                  (itemMap['iva_rate'] ?? prod['iva_rate'] ?? '21')
                      .toString()) ??
              21.0;
          final unitPriceVal =
              double.tryParse(itemMap['unit_price'].toString()) ?? 0.0;
          final regPriceVal = double.tryParse((itemMap['regular_price'] ??
                      prod['selling_price'] ??
                      unitPriceVal)
                  .toString()) ??
              unitPriceVal;
          final hasSavings = regPriceVal > unitPriceVal + 0.01;
          final product = Product(
            id: (prod['id'] as num?)?.toInt() ?? 0,
            name: itemMap['product_name']?.toString() ??
                prod['name']?.toString() ??
                'Producto',
            internalCode: prod['internal_code']?.toString() ?? '',
            costPrice: 0,
            sellingPrice: hasSavings ? regPriceVal : unitPriceVal,
            ivaRate: ivaRateVal,
            stock: 0,
            active: true,
            isSoldByWeight: prod['is_sold_by_weight'] == true ||
                prod['is_sold_by_weight'] == 1,
          );
          return CartItem(
            product: product,
            quantity: double.tryParse(itemMap['quantity'].toString()) ?? 1.0,
            promotionalPrice: hasSavings ? unitPriceVal : null,
            promotionalLabel: hasSavings
                ? (itemMap['discount_label']?.toString() ?? 'Descuento')
                : null,
            isTemporary: itemMap['is_temporary'] == true ||
                itemMap['is_temporary'] == 1 ||
                prod['id'] == null,
            customDescription: itemMap['custom_description']?.toString(),
            customDetails: itemMap['custom_details']?.toString(),
          );
        }).toList();

        if (ticketItems.isNotEmpty) {
          _setCheckoutStage('Preparando comprobante...');
          try {
            // Resolver nombres y ordenar: efectivo primero
            final resolvedPayments = (payments.map((p) {
              final id = (p['payment_method_id'] as num?)?.toInt();
              final method = _paymentMethods.firstWhere(
                (m) => m.id == id,
                orElse: () => PaymentMethod(
                  id: id ?? 0,
                  name: p['method_name']?.toString() ?? 'PAGO',
                  code: '',
                  surchargeType: 'none',
                  surchargeValue: 0,
                  isCash: false,
                  isActive: true,
                  sortOrder: 0,
                ),
              );
              final amount = (p['base_amount'] as num?)?.toDouble() ??
                  (p['total_amount'] as num?)?.toDouble() ??
                  0.0;
              final transferAlias = p['transfer_account_alias']?.toString().trim();
              final transferSender = p['transfer_sender_name']?.toString().trim();
              final displayName = (transferAlias != null && transferAlias.isNotEmpty)
                  ? '${method.name} ($transferAlias)'
                  : method.name;
              return {
                'name': displayName,
                'amount': amount,
                'transfer_account_alias': transferAlias,
                'transfer_sender_name': transferSender,
                '_isCash': method.isCash
              };
            }).toList()
                  ..sort((a, b) {
                    final aCash = (a['_isCash'] as bool?) ?? false;
                    final bCash = (b['_isCash'] as bool?) ?? false;
                    if (aCash == bCash) return 0;
                    return aCash ? -1 : 1;
                  }))
                .map((p) => {
                      'name': p['name'],
                      'amount': p['amount'],
                      'transfer_account_alias': p['transfer_account_alias'],
                      'transfer_sender_name': p['transfer_sender_name'],
                      'payment_method': {'name': p['name']},
                    })
                .toList();

            final resolvedCustName =
                (customerId != null && _selectedCustomer?.id == customerId)
                    ? _selectedCustomer?.name
                    : (pendingEntry['customer']?['name'] as String? ??
                        pendingEntry['customer_name'] as String? ??
                        _selectedCustomer?.name);
            final resolvedCustDoc =
                (customerId != null && _selectedCustomer?.id == customerId)
                    ? _selectedCustomer?.documentNumber
                    : (pendingEntry['customer']?['document_number'] as String? ??
                        _selectedCustomer?.documentNumber);
            final resolvedCustTaxCond =
                (customerId != null && _selectedCustomer?.id == customerId)
                    ? _selectedCustomer?.taxCondition
                    : (pendingEntry['customer']?['tax_condition'] as String? ??
                        _selectedCustomer?.taxCondition);
            final resolvedCustAddress =
                (customerId != null && _selectedCustomer?.id == customerId)
                    ? (_selectedCustomer?.fiscalAddress ??
                        _selectedCustomer?.deliveryAddress)
                    : (pendingEntry['customer']?['fiscal_address'] as String? ??
                        pendingEntry['customer']?['delivery_address'] as String? ??
                        pendingEntry['delivery_address'] as String? ??
                        _selectedCustomer?.fiscalAddress ??
                        _selectedCustomer?.deliveryAddress);

            // Descontar totalSurcharge si saleTotal ya venía como _grandTotal desde CheckoutDialog
            final itemsSubtotal = ticketItems.fold<double>(
                0.0, (sum, item) => sum + item.subtotal);
            final itemsSavings = ticketItems.fold<double>(
                0.0, (sum, item) => sum + item.discountSavings);
            final itemsGross = ticketItems.fold<double>(
                0.0, (sum, item) => sum + item.regularSubtotal);
            final expectedBaseTotal = itemsSubtotal +
                shippingCost +
                (iibbPerceptionAmount ?? 0.0);
            final baseSaleTotal = (totalSurcharge > 0 &&
                    (saleTotal - expectedBaseTotal - totalSurcharge).abs() < 0.05)
                ? expectedBaseTotal
                : saleTotal;

            if (localTerminal.printerFormat.startsWith('a4')) {
              final salePayload = <String, dynamic>{
                'id': saleId,
                'iibb_perception_amount': iibbPerceptionAmount ?? 0.0,
                'iibb_perception_rate': iibbPerceptionRate ?? 0.0,
                'items': ticketItems
                    .map((i) => {
                          'product_name': i.effectiveDisplayName,
                          'custom_description': i.customDescription,
                          'custom_details': i.customDetails,
                          'is_temporary': i.isTemporary,
                          'quantity': i.quantity,
                          'unit_price': i.unitPrice,
                          'subtotal': i.subtotal,
                          'iva_rate': i.product.ivaRate,
                          'is_service': i.product.isService,
                          'regular_price': i.effectiveRegularUnitPrice,
                          'regular_subtotal': i.regularSubtotal,
                          'discount_amount': i.discountSavings,
                          'has_discount': i.hasDiscount,
                          'discount_label': i.hasActiveOffer
                              ? i.offerBadgeLabel
                              : (i.hasAgreedPrice
                                  ? 'Precio pactado'
                                  : (i.promotionalLabel ?? '')),
                          'surcharge_amount': i.surchargeAmount,
                          'product': {
                            'name': i.effectiveDisplayName,
                            'internal_code': i.product.internalCode,
                            'is_sold_by_weight': i.product.isSoldByWeight,
                            'is_service': i.product.isService,
                            'iva_rate': i.product.ivaRate,
                            'selling_price': i.effectiveRegularUnitPrice,
                          }
                        })
                    .toList(),
                'subtotal_list': itemsGross,
                'discount_amount': itemsSavings,
                'tier_surcharge_amount': ticketItems.fold<double>(
                  0.0,
                  (sum, i) => sum + i.surchargeAmount,
                ),
                'total': baseSaleTotal,
                'shipping_cost': shippingCost,
                'surcharge_amount': totalSurcharge,
                'tendered_amount': tenderedAmount,
                'change_amount': changeAmount,
                'payments': resolvedPayments,
                'customer': {
                  'name': resolvedCustName ?? 'Consumidor Final',
                  if (resolvedCustDoc != null)
                    'document_number': resolvedCustDoc,
                  if (resolvedCustTaxCond != null)
                    'tax_condition': resolvedCustTaxCond,
                  if (resolvedCustAddress != null)
                    'fiscal_address': resolvedCustAddress,
                },
                'customer_name': resolvedCustName ?? 'Consumidor Final',
                'electronic_invoice': _lastElectronicInvoice,
                'user': {
                  'name': pendingEntry['user']?['name'] as String? ?? userName
                },
                'cashier': {'name': userName},
              };

              Future<Uint8List>? pdfBytesFuture;
              Future<Uint8List> loadPdfBytes() {
                if (_lastElectronicInvoice != null) {
                  return pdfBytesFuture ??=
                      AfipFiscalPdfService.generateFiscalInvoice(
                    sale: salePayload,
                    electronicInvoice: _lastElectronicInvoice!,
                    businessSettings: safeSettings,
                    paperSize: localTerminal.pdfPaperSize,
                  );
                } else {
                  return pdfBytesFuture ??=
                      A4SplitPdfService.generateA4SingleReceipt(
                    sale: salePayload,
                    businessName: safeSettings.companyName ?? 'Mi Negocio',
                    businessAddress: safeSettings.address,
                    phone: safeSettings.phone ?? '',
                    cuit: safeSettings.taxId ?? '',
                    taxCondition: safeSettings.taxCondition,
                    iibb: safeSettings.iibb,
                    activityStartDate: safeSettings.activityStartDate,
                    vendorName: userName,
                    paperSize: localTerminal.pdfPaperSize,
                    businessSettings: safeSettings,
                  );
                }
              }

              final eagerFuture = loadPdfBytes();
              final ctx = AppConfig.navigatorKey.currentContext;
              if (ctx != null && ctx.mounted) {
                if (showPreview) {
                  // Guardar snapshot para restaurar si se anula desde la preview
                  _lastSaleCart = List<CartItem>.from(ticketItems);
                  final paperSize = localTerminal.pdfPaperSize;
                  _setCheckoutStage('Comprobante en pantalla...');

                  final result = await showDialog<String>(
                    context: ctx,
                    barrierDismissible: true,
                    builder: (dialogCtx) {
                      bool isVoiding = false;
                      return StatefulBuilder(
                        builder: (context, setState) {
                          return AppPdfPreviewModal(
                            title: 'Comprobante #$saleId',
                            subtitle:
                                'Comprobante emitido • Hoja ${pdfPaperSizeLabel(paperSize)}',
                            icon: Icons.picture_as_pdf_rounded,
                            accent: AppModalAccent.blue,
                            pdfFileName: 'Comprobante_$saleId.pdf',
                            initialPageFormat:
                                pdfPageFormatFromPaperSize(paperSize),
                            dpi: 160.0,
                            build: (format) => eagerFuture,
                            canClose: !isVoiding,
                            onClose: isVoiding
                                ? null
                                : () => Navigator.pop(dialogCtx),
                            headerTrailing: isVoiding
                                ? const Padding(
                                    padding:
                                        EdgeInsets.symmetric(horizontal: 12),
                                    child: SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: AppColors.dangerLight,
                                      ),
                                    ),
                                  )
                                : OutlinedButton.icon(
                                    onPressed: () async {
                                      final confirm =
                                          await AppConfirmDialog.show(
                                        dialogCtx,
                                        title: '¿Anular Venta?',
                                        message:
                                            'Esta acción cancelará el cobro en el sistema y devolverá los productos al carrito.',
                                        confirmLabel: 'SÍ, ANULAR',
                                        cancelLabel: 'NO, VOLVER',
                                        icon: Icons.cancel_outlined,
                                        isDestructive: true,
                                      );
                                      if (confirm == true) {
                                        final hasPermission =
                                            await AdminPinDialog.protectAction(
                                          dialogCtx,
                                          action: 'Anulación de Venta',
                                          permissionKey:
                                              AppPermissions.voidSales,
                                          onAuthorized: () async {
                                            setState(() => isVoiding = true);
                                            try {
                                              final success =
                                                  await voidPendingOrder(
                                                saleId,
                                                shiftId: shiftId,
                                              );
                                              if (!success) {
                                                if (dialogCtx.mounted) {
                                                  SnackBarService.error(
                                                    dialogCtx,
                                                    'No se pudo anular la venta: ${_errorMessage ?? "Error desconocido"}',
                                                  );
                                                }
                                                setState(
                                                    () => isVoiding = false);
                                                return;
                                              }
                                              // Restaurar carrito al estado previo
                                              _cart.clear();
                                              _cart.addAll(_lastSaleCart);
                                              _shippingCost = shippingCost;
                                              notifyListeners();
                                              if (dialogCtx.mounted) {
                                                SnackBarService.warning(
                                                  dialogCtx,
                                                  'Venta anulada. Los productos han vuelto al carrito.',
                                                );
                                                Navigator.pop(
                                                  dialogCtx,
                                                  'annulled',
                                                );
                                              }
                                            } catch (e) {
                                              if (dialogCtx.mounted) {
                                                SnackBarService.error(
                                                  dialogCtx,
                                                  'Error al anular: $e',
                                                );
                                                setState(
                                                    () => isVoiding = false);
                                              }
                                            }
                                          },
                                        );
                                        if (hasPermission != true) {
                                          setState(() => isVoiding = false);
                                        }
                                      }
                                    },
                                    icon: const Icon(
                                      Icons.delete_forever_rounded,
                                      size: 17,
                                    ),
                                    label:
                                        const Text('ANULAR COBRO Y VOLVER'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor:
                                          const Color(0xFFFCA5A5),
                                      backgroundColor: AppColors.danger
                                          .withValues(alpha: 0.22),
                                      side: BorderSide(
                                        color: AppColors.dangerLight
                                            .withValues(alpha: 0.55),
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      visualDensity: VisualDensity.compact,
                                      textStyle: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                          );
                        },
                      );
                    },
                  );

                  if (result == 'annulled') {
                    _errorMessage = 'ANNULLED';
                    return false;
                  }
                } else {
                  final pdfBytes = await eagerFuture;
                  await Printing.layoutPdf(
                    onLayout: (_) async => pdfBytes,
                    name: 'Comprobante_$saleId',
                  );
                }
              }
              if ((_hasCashInPayments(payments) || tenderedAmount > 0) &&
                  localTerminal.autoOpenCashDrawer) {
                try {
                  await _activePrinter.openCashDrawer(localTerminal);
                } catch (e) {
                  debugPrint('=== Drawer Kick Aislado (pending A4) no bloqueante: $e ===');
                }
              }
            } else {
              final isNarrow = localTerminal.printerFormat == 'thermal_58';
              final paperWidth =
                  isNarrow ? ThermalPaperWidth.mm58 : ThermalPaperWidth.mm80;
              ThermalPaperWidth selectedWidth = paperWidth;

              bool confirmedToPrint = true;
              if (showPreview) {
                final ctx = AppConfig.navigatorKey.currentContext;
                if (ctx != null && ctx.mounted) {
                  _setCheckoutStage('Comprobante en pantalla...');
                  confirmedToPrint = await TicketPreviewDialog.show(
                    ctx,
                    title:
                        'Vista Previa — ${_lastElectronicInvoice != null ? "Ticket Fiscal ARCA" : "Ticket"} ${isNarrow ? "58mm" : "80mm"}',
                    paperWidth: paperWidth,
                    onConfirmPrintWithWidth: (w) => selectedWidth = w,
                    receiptBuilder: (w) => ThermalReceiptWidget(
                      paperWidth: w,
                      businessSettings: safeSettings,
                      items: ticketItems,
                      payments: resolvedPayments,
                      total: baseSaleTotal,
                      surchargeAmount: totalSurcharge,
                      discountAmount: itemsSavings,
                      shippingCost: shippingCost,
                      tenderedAmount: tenderedAmount,
                      changeAmount: changeAmount,
                      iibbPerceptionAmount: iibbPerceptionAmount ?? 0.0,
                      iibbPerceptionRate: iibbPerceptionRate ?? 0.0,
                      electronicInvoice: _lastElectronicInvoice,
                      saleNumber: saleId.toString(),
                      cashierName: userName,
                      customerName: resolvedCustName,
                      customerDoc: resolvedCustDoc,
                      customerAddress: resolvedCustAddress,
                    ),
                  );
                }
              }

              if (confirmedToPrint) {
                final selectedPaperStr =
                    selectedWidth == ThermalPaperWidth.mm58 ? '58mm' : '80mm';
                _activePrinter.electronicInvoice = _lastElectronicInvoice;
                await _activePrinter.printSaleTicket(
                  electronicInvoice: _lastElectronicInvoice,
                  items: ticketItems,
                  total: baseSaleTotal,
                  settings: safeSettings,
                  localTerminal: localTerminal,
                  receiptNumber: saleId.toString(),
                  paymentDetails: resolvedPayments,
                  userName: pendingEntry['user']?['name'] as String? ?? userName,
                  cashierName: userName,
                  customerName: resolvedCustName,
                  customerDoc: resolvedCustDoc,
                  customerAddress: resolvedCustAddress,
                  surchargeAmount: totalSurcharge,
                  discountAmount: itemsSavings,
                  tenderedAmount: tenderedAmount,
                  changeAmount: changeAmount,
                  shippingCost: shippingCost,
                  paperSizeOverride: selectedPaperStr,
                  iibbPerceptionAmount: iibbPerceptionAmount ?? 0.0,
                  iibbPerceptionRate: iibbPerceptionRate ?? 0.0,
                );
              } else if ((_hasCashInPayments(payments) || tenderedAmount > 0) &&
                  localTerminal.autoOpenCashDrawer) {
                try {
                  await _activePrinter.openCashDrawer(localTerminal);
                } catch (e) {
                  debugPrint(
                      '=== Drawer Kick Aislado (pending preview cancelada) no bloqueante: $e ===');
                }
              }
            }
          } catch (e) {
            _printerWarning =
                'Cobro exitoso, pero la impresora no responde: ${e.toString()}';
            debugPrint('=== Printer Error (pending): $e ===');
          }
        }
      } else if (items == null &&
          settings == null &&
          (_hasCashInPayments(payments) || tenderedAmount > 0) &&
          localTerminal.autoOpenCashDrawer) {
        // ── Drawer Kick Aislado en orden pendiente cuando se destildó "Imprimir Comprobante" ──
        try {
          await _activePrinter.openCashDrawer(localTerminal);
        } catch (e) {
          debugPrint('=== Drawer Kick Aislado (pending sin ticket) no bloqueante: $e ===');
        }
      }

      await loadPendingSales();
      return true;
    } catch (e) {
      _errorMessage = e.toString();
      return false;
    } finally {
      _isLoading = false;
      if (items == null) {
        _checkoutStageLabel = null;
      }
      notifyListeners();
    }
  }
}
