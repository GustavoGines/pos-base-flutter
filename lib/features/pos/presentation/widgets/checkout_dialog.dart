import 'dart:math';
import 'package:frontend_desktop/core/utils/currency_formatter.dart';
import 'package:frontend_desktop/core/utils/iibb_fiscal_calculator.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:frontend_desktop/features/catalog/presentation/providers/catalog_provider.dart';
import '../providers/pos_provider.dart';
import '../../domain/entities/cart_item.dart';
import '../../domain/entities/payment_method.dart';
import '../../../cash_register/presentation/providers/cash_register_provider.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../auth/presentation/widgets/admin_pin_dialog.dart';
import '../../../../core/constants/app_permissions.dart';
import '../../../../core/network/api_client.dart';
import '../../../settings/presentation/providers/settings_provider.dart';
import '../../../settings/domain/entities/business_settings.dart';
import '../../../customers/presentation/widgets/customer_form_dialog.dart';
import '../../../customers/providers/customer_provider.dart';
import '../../../customers/models/customer_model.dart';
import '../../../../core/utils/snack_bar_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend_desktop/core/presentation/widgets/app_modal_shell.dart';
import 'package:frontend_desktop/core/providers/local_terminal_provider.dart';
import 'package:frontend_desktop/core/theme/app_theme.dart';
import 'mercadopago_qr_dialog.dart';
import 'posnet_waiting_dialog.dart';

class PaymentLine {
  PaymentMethod? method;
  TextEditingController controller;
  FocusNode amountFocus;
  TextEditingController percentageController;
  FocusNode percentageFocus;
  bool isAutoCalculated;

  // Integración Mercado Pago (QR y Point)
  bool mpPaid = false;
  String? mpPaymentId;
  String? mpOrderId;
  String? mpExternalReference;

  TextEditingController checkBankController;
  TextEditingController checkNumberController;
  TextEditingController checkIssuerCuitController;
  TextEditingController checkIssuerNameController;
  TextEditingController checkIssueDateController;
  TextEditingController checkPaymentDateController;
  TextEditingController transferAliasController;
  TextEditingController transferSenderController;

  PaymentLine(
      {this.method,
      double initialAmount = 0.0,
      double? defaultCardSurcharge,
      bool disableSurcharge = false,
      this.isAutoCalculated = false})
      : controller = TextEditingController(
            text: initialAmount > 0 ? initialAmount.toArsInput() : ''),
        amountFocus = FocusNode(),
        percentageController = TextEditingController(),
        percentageFocus = FocusNode(),
        checkBankController = TextEditingController(),
        checkNumberController = TextEditingController(),
        checkIssuerCuitController = TextEditingController(),
        checkIssuerNameController = TextEditingController(),
        checkIssueDateController = TextEditingController(
            text: DateTime.now().toString().split(' ')[0]),
        checkPaymentDateController = TextEditingController(
            text: DateTime.now()
                .add(const Duration(days: 30))
                .toString()
                .split(' ')[0]),
        transferAliasController = TextEditingController(),
        transferSenderController = TextEditingController() {
    updateMethod(method,
        defaultCardSurcharge: defaultCardSurcharge,
        disableSurcharge: disableSurcharge);
  }

  double get amount => ArsThousandsInputFormatter.parse(controller.text);
  double get currentPercentage =>
      double.tryParse(percentageController.text.replaceAll(',', '.')) ?? 0.0;

  double get surcharge {
    if (method == null || method!.isCash) return 0.0;
    return (currentPercentage / 100.0) * amount;
  }

  double get total => amount + surcharge;

  void updateMethod(PaymentMethod? m,
      {double? defaultCardSurcharge, bool disableSurcharge = false}) {
    if (m?.code != method?.code ||
        (m?.code != 'mercadopago_qr' && m?.code != 'mercadopago_point')) {
      mpPaid = false;
      mpPaymentId = null;
      mpOrderId = null;
      mpExternalReference = null;
    }
    method = m;
    if (disableSurcharge) {
      percentageController.text = '0.0';
      return;
    }
    double val = m?.surchargeValue ?? 0.0;

    // Si el cajero selecciona tarjeta de crédito/débito y la BD local no tiene un recargo específico,
    // inyectamos automáticamente el recargo global de configuraciones (ej: 15%).
    if (m != null &&
        val == 0.0 &&
        defaultCardSurcharge != null &&
        defaultCardSurcharge > 0) {
      if (m.code.contains('credito') ||
          m.code.contains('credit') ||
          m.code.contains('tarjeta')) {
        val = defaultCardSurcharge;
      }
    }

    percentageController.text = val.toStringAsFixed(1);
  }

  void dispose() {
    controller.dispose();
    amountFocus.dispose();
    percentageController.dispose();
    percentageFocus.dispose();
    checkBankController.dispose();
    checkNumberController.dispose();
    checkIssuerCuitController.dispose();
    checkIssuerNameController.dispose();
    checkIssueDateController.dispose();
    checkPaymentDateController.dispose();
    transferAliasController.dispose();
    transferSenderController.dispose();
  }
}

class CheckoutDialog extends StatefulWidget {
  final double total;
  final int? saleId;
  final Customer? initialCustomer;

  const CheckoutDialog({
    super.key,
    required this.total,
    this.saleId,
    this.initialCustomer,
  });

  @override
  State<CheckoutDialog> createState() => _CheckoutDialogState();
}

class _CheckoutDialogState extends State<CheckoutDialog> {
  bool _isSubmitting = false;
  final List<PaymentLine> _lines = [];
  late String _clientTransactionId = _generateTransactionUuid();

  static String _generateTransactionUuid() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 1
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    return '${hex(bytes[0])}${hex(bytes[1])}${hex(bytes[2])}${hex(bytes[3])}-'
        '${hex(bytes[4])}${hex(bytes[5])}-'
        '${hex(bytes[6])}${hex(bytes[7])}-'
        '${hex(bytes[8])}${hex(bytes[9])}-'
        '${hex(bytes[10])}${hex(bytes[11])}${hex(bytes[12])}${hex(bytes[13])}${hex(bytes[14])}${hex(bytes[15])}';
  }

  // Devuelve el orden de prioridad comercial (1 al 8) para cada método de pago:
  // 1: Efectivo, 2: MP Point, 3: MP QR, 4: Débito, 5: Crédito, 6: Transferencia, 7: Cta. Cte., 8: Cheque
  int _getMethodOrderNumber(String code) {
    final normalized = code.toLowerCase().trim();
    if (normalized == 'cash' ||
        normalized == 'efectivo' ||
        normalized.contains('efectivo')) {
      return 1;
    }
    if (normalized == 'mercadopago_point') {
      return 2;
    }
    if (normalized == 'mercadopago_qr') {
      return 3;
    }
    if (normalized == 'card_debit' ||
        normalized == 'debit_card' ||
        normalized == 'tarjeta_debito' ||
        normalized.contains('debit') ||
        normalized.contains('debito')) {
      return 4;
    }
    if (normalized == 'card_credit' ||
        normalized == 'credit_card' ||
        normalized == 'tarjeta_credito' ||
        normalized.contains('credit') ||
        normalized.contains('credito')) {
      return 5;
    }
    if (normalized.contains('transfer')) {
      return 6;
    }
    if (normalized == 'cuenta_corriente') {
      return 7;
    }
    if (normalized == 'cheque') {
      return 8;
    }
    return 99;
  }

  // Obtener badge de atajo para un método de pago
  String? _getShortcutBadge(PaymentMethod method) {
    final order = _getMethodOrderNumber(method.code);
    if (order >= 1 && order <= 8) {
      return 'Ctrl+$order';
    }
    return null;
  }

  // Seleccionar método de pago por orden comercial (Ctrl+1..8)
  void _selectPaymentMethodByOrderIndex(int orderNumber) {
    if (orderNumber < 1 || orderNumber > 8) return;
    if (_lines.isEmpty || _isSubmitting) return;

    // Si el cajero tiene el cursor en una línea específica, cambia el método de esa línea;
    // de lo contrario, cambia el método de la última línea agregada.
    final focusedIdx = _lines.indexWhere(
        (l) => l.amountFocus.hasFocus || l.percentageFocus.hasFocus);
    final lineIndex = focusedIdx != -1 ? focusedIdx : _lines.length - 1;
    final line = _lines[lineIndex];
    if (line.mpPaid) return;

    final provider = context.read<PosProvider>();
    final settings = context.read<SettingsProvider>().settings;

    final availableMethods = provider.paymentMethods.toList();

    PaymentMethod? targetMethod;
    for (final m in availableMethods) {
      if (_getMethodOrderNumber(m.code) == orderNumber) {
        targetMethod = m;
        break;
      }
    }
    if (targetMethod == null) return;

    // Verificar si está bloqueado por licencia / plan
    final isCuentaCorriente = targetMethod.code == 'cuenta_corriente';
    final isCheque = targetMethod.code == 'cheque';
    final isLocked =
        (isCuentaCorriente && settings?.features.currentAccounts != true) ||
            (isCheque && settings?.features.checks != true);

    if (isLocked) {
      _showProUpsellDialog(targetMethod.name);
      return;
    }

    setState(() {
      if (lineIndex < _previousValidMethods.length) {
        _previousValidMethods[lineIndex] = targetMethod!;
      }
      line.updateMethod(
        targetMethod,
        defaultCardSurcharge: settings?.globalCardPercentage,
        disableSurcharge: _isCartAlreadySurcharged,
      );
      _syncPaymentsWithGrandTotal();
    });

    _syncCashField(
      autoFocus: targetMethod.isCash && _lines.length == 1,
      forceExact: true,
    );
  }

  // Chip compacto de atajo (a prueba de overflow en resoluciones pequeñas)
  Widget _shortcutChip(String key, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Colors.grey.shade300, width: 0.5),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$key ',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: Colors.blue.shade800,
              ),
            ),
            TextSpan(
              text: label,
              style: TextStyle(
                fontSize: 10,
                color: Colors.grey.shade700,
              ),
            ),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  @visibleForTesting
  List<PaymentLine> get paymentLines => _lines;

  @visibleForTesting
  void confirmMpPaymentForTesting(
    PaymentLine line, {
    String mpPaymentId = 'MP-TEST-9988',
    String mpOrderId = 'ORD-TEST-7766',
    String externalReference = 'POS-REF-5544',
  }) {
    setState(() {
      line.mpPaid = true;
      line.mpPaymentId = mpPaymentId;
      line.mpOrderId = mpOrderId;
      line.mpExternalReference = externalReference;
    });
  }

  // Rastreo del último método VÁLIDO por línea para revertir si el usuario
  // intenta seleccionar una opción bloqueada (ej: cuenta_corriente en plan Basic)
  final List<PaymentMethod?> _previousValidMethods = [];
  bool _printReceipt = true;
  bool _showPreview = false;
  bool _requiresDispatch = false;
  String _fulfillmentStatus = 'pending';

  // Global cash tendered
  final _cashTenderedCtrl = TextEditingController();
  // FocusNode dedicado para poder enfocar el campo por código
  final _cashTenderedFocus = FocusNode();
  // FocusNode raíz del diálogo para recuperar foco tras cerrar sub-modales (ej: Selector de Cliente)
  final _dialogFocusNode = FocusNode();

  bool _saleCompleted = false;
  double? _frozenCartTotal;
  double? _frozenIibbAmount;
  PosProvider? _posProviderRef;

  late TextEditingController _shippingCostCtrl;
  late TextEditingController _supplierFreightCtrl;
  bool _expandSupplierFreight = false;
  bool _passSupplierFreightToCustomer = false;
  final _deliveryAddressCtrl = TextEditingController();

  Customer? _selectedCustomer;
  Customer? _matchedFiscalCustomer;
  double? _customIibbRateOverride;

  Customer? get _effectiveIibbCustomer =>
      _selectedCustomer ?? _matchedFiscalCustomer;

  bool get _isFiscalCuitSubjectToIibb {
    if (!_isFiscalMode) return false;
    final normCond =
        IibbFiscalCalculator.normalizeTaxConditionKey(_fiscalTaxCondition);
    if (normCond == 'consumidor_final') return false;
    final settings = context.read<SettingsProvider>().settings;
    final isSubject = settings?.isTaxConditionSubjectToIibb(normCond) ??
        (normCond == 'responsable_inscripto');
    if (!isSubject) return false;
    return _voucherType == 1 || _fiscalDocType == 80;
  }

  bool get _canBusinessApplyIibb {
    final settings = context.read<SettingsProvider>().settings;
    if (settings?.isEffectiveIibbPerceptionAgent != true) return false;
    if (_isFiscalMode && _voucherType == 11) return false;
    return true;
  }

  double? get _effectiveIibbRate {
    if (!_canBusinessApplyIibb) return 0.0;
    if (_customIibbRateOverride != null) {
      return _customIibbRateOverride! > 0 ? _customIibbRateOverride : 0.0;
    }
    final settings = context.read<SettingsProvider>().settings;
    if (_isFiscalMode &&
        IibbFiscalCalculator.normalizeTaxConditionKey(_fiscalTaxCondition) ==
            'consumidor_final') {
      return 0.0;
    }

    final customer = _effectiveIibbCustomer;
    if (customer?.appliesIibbPerception == true) {
      final custRate = customer?.iibbPerceptionRate ?? 0.0;
      return custRate > 0
          ? custRate
          : (settings?.defaultIibbPerceptionRate ?? 0.0);
    }
    // Si se emite Factura A o C sujeta a IIBB (receptor CUIT RI/Monotributo) y el cliente no tiene
    // una alícuota desactivada manualmente con tasa previa, aplicar la alícuota general de Ajustes.
    if (_isFiscalCuitSubjectToIibb) {
      final hasExplicitlyDisabledCustomRate = customer != null &&
          customer.appliesIibbPerception == false &&
          (customer.iibbPerceptionRate ?? 0.0) > 0;
      if (!hasExplicitlyDisabledCustomRate) {
        return settings?.defaultIibbPerceptionRate ?? 0.0;
      }
    }
    return 0.0;
  }

  String? _remoteMatchedName;
  String? _remoteMatchedSource;
  bool _autoMatchedCustomerByDoc = false;
  bool _isLookingUpPadron = false;
  String? _lastPadronNotFoundDoc;

  // ── Facturación Fiscal ARCA / AFIP ──
  static const double _cfAnonymousLimit = 340000.0;
  bool get _exceedsAnonymousLimit => _grandTotal >= _cfAnonymousLimit;

  bool get _hasValidRecipientDoc {
    final cleanDoc = _fiscalDocNumberCtrl.text.replaceAll(RegExp(r'\D'), '');
    if (cleanDoc.isEmpty) return false;
    var effectiveDocType =
        (_exceedsAnonymousLimit && _fiscalDocType == 99) ? 96 : _fiscalDocType;
    if (effectiveDocType == 99) {
      effectiveDocType = cleanDoc.length == 11 ? 80 : 96;
    }
    if (effectiveDocType == 96) {
      return cleanDoc.length >= 7 &&
          cleanDoc.length <= 8 &&
          int.tryParse(cleanDoc) != null;
    }
    if (effectiveDocType == 80 || effectiveDocType == 86) {
      return AfipModulo11.validateCuit(cleanDoc);
    }
    return false;
  }

  bool _isFiscalMode = false;
  int _voucherType = 6; // 1 = Factura A, 6 = Factura B, 11 = Factura C
  int _fiscalDocType =
      99; // 80 = CUIT, 86 = CUIL, 96 = DNI, 99 = Consumidor Final
  final _fiscalDocNumberCtrl = TextEditingController();
  final _fiscalReceiverNameCtrl = TextEditingController();
  final _fiscalReceiverAddressCtrl = TextEditingController();
  String _fiscalTaxCondition = 'consumidor_final';

  void _syncFiscalDocTypeWithAmount() {
    if (_voucherType == 1) {
      _fiscalDocType = 80;
    } else if (_exceedsAnonymousLimit && _fiscalDocType == 99) {
      _fiscalDocType = 96;
    }
  }

  void _onFiscalDocNumberChanged(String rawVal) {
    final digits = rawVal.replaceAll(RegExp(r'\D'), '');
    Customer? matched;
    try {
      final custProv = context.read<CustomerProvider>();
      matched = AfipModulo11.findMatchingCustomer(custProv.customers, digits);
    } catch (_) {}

    setState(() {
      _lastPadronNotFoundDoc = null;
      _fiscalDocType = AfipModulo11.inferDocType(
        digits,
        currentDocType: _fiscalDocType,
        isFacturaA: _voucherType == 1,
        requiresIdentification: _exceedsAnonymousLimit,
      );

      if (matched != null) {
        final previousMatchedId = _matchedFiscalCustomer?.id;
        _autoMatchedCustomerByDoc = true;
        _matchedFiscalCustomer = matched;
        if (_selectedCustomer == null && previousMatchedId != matched.id) {
          _customIibbRateOverride = null;
        }
        _remoteMatchedName = null;
        _remoteMatchedSource = null;
        _fiscalReceiverNameCtrl.text = matched.name;
        _fiscalReceiverAddressCtrl.text =
            matched.fiscalAddress ?? matched.deliveryAddress ?? '';
        if (_deliveryAddressCtrl.text.trim().isEmpty &&
            matched.deliveryAddress != null &&
            matched.deliveryAddress!.isNotEmpty) {
          _deliveryAddressCtrl.text = matched.deliveryAddress!;
        }
        if (_voucherType == 1) {
          _fiscalTaxCondition = matched.taxCondition == 'monotributo'
              ? 'monotributo'
              : 'responsable_inscripto';
        } else if (_voucherType == 6) {
          _fiscalTaxCondition = matched.taxCondition == 'exento'
              ? 'exento'
              : 'consumidor_final';
        } else {
          _fiscalTaxCondition = matched.taxCondition;
        }
        if (_selectedCustomer == null) {
          _syncPaymentsWithGrandTotal();
        }
      } else if (_autoMatchedCustomerByDoc) {
        _autoMatchedCustomerByDoc = false;
        _matchedFiscalCustomer = null;
        _remoteMatchedName = null;
        _remoteMatchedSource = null;
        if (_selectedCustomer == null) {
          _customIibbRateOverride = null;
          _fiscalReceiverNameCtrl.clear();
          _fiscalReceiverAddressCtrl.clear();
          _syncPaymentsWithGrandTotal();
        }
      }
    });

    if (matched == null &&
        (digits.length == 7 ||
            digits.length == 8 ||
            (digits.length == 11 && AfipModulo11.validateCuit(digits)))) {
      _lookupRemoteFiscalRecipient(digits);
    }
  }

  Future<void> _lookupRemoteFiscalRecipient(String digits) async {
    try {
      if (mounted) {
        setState(() => _isLookingUpPadron = true);
      }
      final custProv = context.read<CustomerProvider>();
      final data = await custProv.lookupFiscalRecipient(digits);
      if (!mounted) return;
      final currentDigits =
          _fiscalDocNumberCtrl.text.replaceAll(RegExp(r'\D'), '');
      if (currentDigits != digits) {
        setState(() => _isLookingUpPadron = false);
        return;
      }
      if (data == null || data['found'] != true) {
        setState(() {
          _isLookingUpPadron = false;
          _lastPadronNotFoundDoc = digits;
        });
        return;
      }

      final name = (data['name'] ?? '').toString().trim();
      final address = (data['address'] ?? '').toString().trim();
      final taxCond = (data['tax_condition'] ?? 'consumidor_final').toString();
      final source = (data['source'] ?? 'arca_padron').toString();

      if (name.isEmpty) {
        setState(() {
          _isLookingUpPadron = false;
          _lastPadronNotFoundDoc = digits;
        });
        return;
      }

      setState(() {
        _isLookingUpPadron = false;
        _lastPadronNotFoundDoc = null;
        if (_fiscalReceiverNameCtrl.text.trim().isEmpty ||
            _autoMatchedCustomerByDoc) {
          _fiscalReceiverNameCtrl.text = name;
          if (address.isNotEmpty) {
            _fiscalReceiverAddressCtrl.text = address;
            if (_deliveryAddressCtrl.text.trim().isEmpty) {
              _deliveryAddressCtrl.text = address;
            }
          }
          _remoteMatchedName = name;
          _remoteMatchedSource = source;
          _autoMatchedCustomerByDoc = true;

          if (_voucherType == 1) {
            _fiscalTaxCondition = taxCond == 'monotributo'
                ? 'monotributo'
                : 'responsable_inscripto';
          } else if (_voucherType == 6) {
            _fiscalTaxCondition =
                taxCond == 'exento' ? 'exento' : 'consumidor_final';
          } else {
            _fiscalTaxCondition = taxCond;
          }
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _isLookingUpPadron = false);
      }
    }
  }

  @visibleForTesting
  bool get isFiscalMode => _isFiscalMode;

  @visibleForTesting
  int get voucherType => _voucherType;

  @visibleForTesting
  bool get isFiscalValid => _isFiscalValid;

  @visibleForTesting
  void setFiscalModeForTesting(bool isFiscal) {
    setState(() {
      _isFiscalMode = isFiscal;
      if (_isFiscalMode) {
        if (_selectedCustomer != null) {
          _syncCustomerWithFiscal(_selectedCustomer);
        }
        _syncFiscalDocTypeWithAmount();
      }
    });
  }

  @visibleForTesting
  void setVoucherTypeForTesting(int vType) {
    _onVoucherTypeChanged(vType);
  }

  void _syncCustomerWithFiscal(Customer? c) {
    if (c != null) {
      final cleanDoc = c.documentNumber.replaceAll(RegExp(r'\D'), '');
      _fiscalDocNumberCtrl.text = cleanDoc;
      _fiscalReceiverNameCtrl.text = c.name;
      _fiscalReceiverAddressCtrl.text =
          c.fiscalAddress ?? c.deliveryAddress ?? '';
      _fiscalTaxCondition = c.taxCondition;
      if (_voucherType == 1 &&
          _fiscalTaxCondition != 'responsable_inscripto' &&
          _fiscalTaxCondition != 'monotributo') {
        _fiscalTaxCondition = 'responsable_inscripto';
      } else if (_voucherType == 6 &&
          (_fiscalTaxCondition == 'responsable_inscripto' ||
              _fiscalTaxCondition == 'monotributo')) {
        _fiscalTaxCondition = 'consumidor_final';
      }

      if (_voucherType == 1 || _fiscalTaxCondition != 'consumidor_final') {
        _fiscalDocType = 80;
      } else if (cleanDoc.isEmpty) {
        _fiscalDocType = _exceedsAnonymousLimit ? 96 : 99;
      } else if (c.documentType == 99 ||
          ![80, 86, 96].contains(c.documentType)) {
        _fiscalDocType = cleanDoc.length == 11 ? 80 : 96;
      } else {
        _fiscalDocType = c.documentType;
      }
    }
  }

  void _onVoucherTypeChanged(int newType) {
    final settings = context.read<SettingsProvider>().settings;
    final issuerCond = (settings?.taxCondition ?? '').trim().toLowerCase();
    final isIssuerInscripto = issuerCond.contains('inscripto');
    final isIssuerMonotributo =
        issuerCond.contains('monotributo') || issuerCond.contains('exento');
    if (isIssuerInscripto && newType == 11) return;
    if (isIssuerMonotributo && newType != 11) return;

    setState(() {
      _voucherType = newType;
      if (newType == 1) {
        _fiscalDocType = 80;
        if (_fiscalTaxCondition != 'responsable_inscripto' &&
            _fiscalTaxCondition != 'monotributo') {
          _fiscalTaxCondition = 'responsable_inscripto';
        }
      } else if (newType == 6) {
        if (_fiscalTaxCondition == 'responsable_inscripto' ||
            _fiscalTaxCondition == 'monotributo') {
          _fiscalTaxCondition = 'consumidor_final';
          if (_selectedCustomer == null && _fiscalDocType == 80) {
            _fiscalDocType = _exceedsAnonymousLimit ? 96 : 99;
          }
        }
        _syncFiscalDocTypeWithAmount();
      } else if (newType == 11) {
        if (_fiscalDocType == 80 &&
            _fiscalTaxCondition == 'responsable_inscripto' &&
            _selectedCustomer == null) {
          _fiscalDocType = _exceedsAnonymousLimit ? 96 : 99;
          _fiscalTaxCondition = 'consumidor_final';
        }
        _syncFiscalDocTypeWithAmount();
      }
      _syncPaymentsWithGrandTotal();
    });
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setInt('last_voucher_type', newType));
  }

  bool get _isFiscalValid {
    if (!_isFiscalMode) return true;
    final docNum = _fiscalDocNumberCtrl.text.trim();
    final cleanDoc = docNum.replaceAll(RegExp(r'\D'), '');
    if (_voucherType == 1) {
      if (_fiscalDocType != 80) return false;
      if (cleanDoc.isEmpty || !AfipModulo11.isValid(cleanDoc)) return false;
      if (_fiscalTaxCondition != 'responsable_inscripto' &&
          _fiscalTaxCondition != 'monotributo') {
        return false;
      }
      if (_fiscalReceiverNameCtrl.text.trim().isEmpty) return false;
      return true;
    } else if (_voucherType == 6 || _voucherType == 11) {
      if (_fiscalTaxCondition != 'consumidor_final') {
        if (cleanDoc.isEmpty || !AfipModulo11.isValid(cleanDoc)) {
          return false;
        }
        return true;
      }
      final effectiveDocType = cleanDoc.isEmpty
          ? (_exceedsAnonymousLimit ? 96 : 99)
          : (_fiscalDocType == 99
              ? (cleanDoc.length == 11 ? 80 : 96)
              : _fiscalDocType);
      if (_exceedsAnonymousLimit &&
          (effectiveDocType == 99 || cleanDoc.isEmpty)) {
        return false;
      }
      if (effectiveDocType == 80 || effectiveDocType == 86) {
        if (cleanDoc.isEmpty || !AfipModulo11.isValid(cleanDoc)) {
          return false;
        }
      }
      if (effectiveDocType == 96) {
        if (cleanDoc.length < 7 || cleanDoc.length > 8) {
          return false;
        }
      }
      return true;
    }
    return true;
  }

  bool get _isCartAlreadySurcharged {
    // En Modo Básico (toggle off) los surcharges de métodos de pago SIEMPRE aplican.
    final settings = context.read<SettingsProvider>().settings;
    if (settings == null || !settings.hasMultiPriceEnabled) return false;
    // En Modo Avanzado: suprimimos el recargo del método si el carrito ya tiene
    // el factor de tarjeta o un custom con recargo positivo (para evitar doble cobro).
    final pos = context.read<PosProvider>();
    return pos.activeTier == PriceTier.card ||
        (pos.activeTier == PriceTier.custom && pos.currentCustomFactor > 1.0);
  }

  bool _isCreditOrSurchargedCardMethod(PaymentMethod? method) {
    if (method == null || method.isCash) return false;
    final code = method.code.toLowerCase().trim();
    if (method.surchargeValue > 0.001) return true;
    return code.contains('credit') ||
        code.contains('credito') ||
        code == 'tarjeta';
  }

  bool get _shouldShowCardTierHybridBanner {
    if (widget.saleId != null || !_isCartAlreadySurcharged) return false;
    return _lines.any(
      (l) => l.method != null && !_isCreditOrSurchargedCardMethod(l.method),
    );
  }

  void _convertCartToRetailAndSurchargeCardOnly() {
    if (widget.saleId != null || _lines.any((l) => l.mpPaid)) return;
    final pos = context.read<PosProvider>();
    final settings = context.read<SettingsProvider>().settings;

    pos.setPriceTier(PriceTier.base);

    for (final line in _lines) {
      line.updateMethod(
        line.method,
        defaultCardSurcharge: settings?.globalCardPercentage,
        disableSurcharge: false,
      );
    }

    final double newTargetTotal = _baseTotal + _shippingCostToApply;
    if (_lines.length == 1) {
      final newText = newTargetTotal.toArsInput();
      if (_lines[0].controller.text != newText) {
        _lines[0].controller.removeListener(_onAmountChanged);
        _lines[0].controller.text = newText;
        _lines[0].controller.addListener(_onAmountChanged);
      }
    } else if (_lines.isNotEmpty) {
      double remaining = newTargetTotal;
      for (int i = 0; i < _lines.length - 1; i++) {
        final current = _lines[i].amount;
        final clamped = current.clamp(0.0, remaining);
        if ((clamped - current).abs() > 0.009) {
          _lines[i].controller.removeListener(_onAmountChanged);
          _lines[i].controller.text =
              clamped > 0.009 ? clamped.toArsInput() : '0';
          _lines[i].controller.addListener(_onAmountChanged);
        }
        remaining = (remaining - clamped).clamp(0.0, double.infinity);
      }
      final last = _lines.last;
      last.controller.removeListener(_onAmountChanged);
      last.controller.text = remaining > 0.009 ? remaining.toArsInput() : '0';
      last.controller.addListener(_onAmountChanged);
    }

    setState(() {});
    _syncCashField(autoFocus: false, forceExact: true);
    _saveDraftToProvider();
  }

  Widget _buildCardTierHybridBanner(PosProvider pos) {
    final tierTitle = pos.activeTier == PriceTier.card
        ? 'Lista Tarjeta'
        : 'Lista ${pos.customTierLabel ?? 'Especial'}';
    final hasPaidMp = _lines.any((l) => l.mpPaid);
    return Container(
      key: const ValueKey('hybrid_card_tier_banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.amber.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.amber.shade400),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded,
                  color: Colors.amber.shade900, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Atención: Todo el carrito tiene recargo de $tierTitle.',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.amber.shade900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Estás cobrando con un medio sin recargo de tarjeta (Efectivo / Transferencia / Mixto).',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.brown.shade800,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('convert_cart_to_retail_btn'),
              onPressed:
                  hasPaidMp ? null : _convertCartToRetailAndSurchargeCardOnly,
              icon: const Icon(Icons.swap_horiz_rounded, size: 17),
              label: const Text(
                'Pasar carrito a Minorista y recargar solo el pago con Tarjeta',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.amber.shade900,
                backgroundColor: Colors.white,
                side: BorderSide(color: Colors.amber.shade700),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
            ),
          ),
        ],
      ),
    );
  }

  CheckoutDraftState? _getCheckoutDraft(PosProvider? posProvider) {
    if (widget.saleId != null || posProvider == null) return null;
    try {
      return posProvider.checkoutDraft;
    } catch (_) {
      return null;
    }
  }

  void _clearCheckoutDraftSafe(PosProvider posProvider) {
    try {
      posProvider.clearCheckoutDraft();
    } catch (_) {}
  }

  String? _getAuthorizedDiscountPinSafe(PosProvider posProvider) {
    try {
      return posProvider.authorizedDiscountPin;
    } catch (_) {
      return null;
    }
  }

  String? _getAuthorizedExpiredBatchPinSafe(PosProvider posProvider) {
    try {
      return posProvider.authorizedExpiredBatchPin;
    } catch (_) {
      return null;
    }
  }

  double _getCheckoutSupplierFreightAmountSafe(PosProvider? posProvider) {
    if (widget.saleId != null || posProvider == null) return 0.0;
    try {
      return posProvider.checkoutSupplierFreightAmount;
    } catch (_) {
      return 0.0;
    }
  }

  bool _getCheckoutSupplierFreightPassSafe(PosProvider? posProvider) {
    if (widget.saleId != null || posProvider == null) return false;
    try {
      return posProvider.checkoutSupplierFreightPassToCustomer;
    } catch (_) {
      return false;
    }
  }

  bool _hasCartItemsSafe(PosProvider? posProvider) {
    if (widget.saleId != null || posProvider == null) return false;
    try {
      return posProvider.cart.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void _saveDraftToProvider() {
    final posProvider = _posProviderRef;
    if (_saleCompleted ||
        widget.saleId != null ||
        posProvider == null ||
        posProvider.cart.isEmpty ||
        _lines.isEmpty) {
      return;
    }

    final draftLines = _lines
        .map((l) => CheckoutDraftLine(
              methodId: l.method?.id,
              methodCode: l.method?.code,
              amount: l.amount,
              percentageText: l.percentageController.text,
              isAutoCalculated: l.isAutoCalculated,
              mpPaid: l.mpPaid,
              mpPaymentId: l.mpPaymentId,
              mpOrderId: l.mpOrderId,
              mpExternalReference: l.mpExternalReference,
              checkBank: l.checkBankController.text,
              checkNumber: l.checkNumberController.text,
              checkIssuerCuit: l.checkIssuerCuitController.text,
              checkIssuerName: l.checkIssuerNameController.text,
              checkIssueDate: l.checkIssueDateController.text,
              checkPaymentDate: l.checkPaymentDateController.text,
              transferAccountAlias: l.transferAliasController.text.trim().isNotEmpty
                  ? l.transferAliasController.text.trim()
                  : null,
              transferSenderName: l.transferSenderController.text.trim(),
            ))
        .toList();

    final currentIibb = posProvider.calculateIibbPerceptionAmount(
      customer: _effectiveIibbCustomer,
      overrideRate: _customIibbRateOverride,
    );
    final currentShipping = (_requiresDispatch && _fulfillmentStatus == 'pending')
        ? ArsThousandsInputFormatter.parse(_shippingCostCtrl.text)
        : 0.0;

    try {
      posProvider.saveCheckoutDraft(CheckoutDraftState(
        lines: draftLines,
        cashTenderedText: _cashTenderedCtrl.text,
        lastTargetTotal: _effectiveCartTotal + currentIibb + currentShipping,
        isFiscalMode: _isFiscalMode,
        voucherType: _voucherType,
        fiscalDocType: _fiscalDocType,
        fiscalDocNumber: _fiscalDocNumberCtrl.text,
        fiscalReceiverName: _fiscalReceiverNameCtrl.text,
        fiscalReceiverAddress: _fiscalReceiverAddressCtrl.text,
        fiscalTaxCondition: _fiscalTaxCondition,
        requiresDispatch: _requiresDispatch,
        fulfillmentStatus: _fulfillmentStatus,
        shippingCostText: _shippingCostCtrl.text,
        deliveryAddress: _deliveryAddressCtrl.text,
        selectedCustomer: _selectedCustomer,
        supplierFreightCostText: _supplierFreightCtrl.text,
        supplierFreightPassToCustomer: _passSupplierFreightToCustomer,
      ));
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    final posProvider = context.read<PosProvider>();
    _posProviderRef = posProvider;
    _customIibbRateOverride =
        widget.saleId == null ? posProvider.overrideIibbPerceptionRate : null;

    // Limpiar datos fiscales residuales de ventas anteriores para evitar contaminación
    posProvider.setPendingFiscalInvoiceData(null);

    final draft = _getCheckoutDraft(posProvider);

    final settings = context.read<SettingsProvider>().settings;
    final issuerCond = (settings?.taxCondition ?? '').trim().toLowerCase();
    final isIssuerInscripto = issuerCond.contains('inscripto');
    final isIssuerMonotributo =
        issuerCond.contains('monotributo') || issuerCond.contains('exento');

    if (draft != null) {
      final currentCustomer =
          posProvider.selectedCustomer ?? widget.initialCustomer;
      final draftCustomer = draft.selectedCustomer;
      final customerChanged = currentCustomer?.id != draftCustomer?.id;
      final customerDataUpdated = !customerChanged &&
          currentCustomer != null &&
          draftCustomer != null &&
          (currentCustomer.name != draftCustomer.name ||
              currentCustomer.documentNumber != draftCustomer.documentNumber ||
              currentCustomer.documentType != draftCustomer.documentType ||
              currentCustomer.taxCondition != draftCustomer.taxCondition ||
              currentCustomer.fiscalAddress != draftCustomer.fiscalAddress ||
              currentCustomer.deliveryAddress != draftCustomer.deliveryAddress);

      _selectedCustomer = currentCustomer;
      _isFiscalMode = draft.isFiscalMode;
      _voucherType = draft.voucherType;
      if (isIssuerInscripto && _voucherType == 11) {
        _voucherType = 6;
      } else if (isIssuerMonotributo && _voucherType != 11) {
        _voucherType = 11;
      }
      _requiresDispatch = draft.requiresDispatch;
      _fulfillmentStatus = draft.fulfillmentStatus;
      _shippingCostCtrl = TextEditingController(text: draft.shippingCostText);
      _passSupplierFreightToCustomer = draft.supplierFreightPassToCustomer;
      final draftSupFreight =
          ArsThousandsInputFormatter.parse(draft.supplierFreightCostText);
      _expandSupplierFreight = draftSupFreight > 0.009;
      _supplierFreightCtrl = TextEditingController(
        text: draftSupFreight > 0.009 ? draftSupFreight.toArsInput() : '',
      );

      if (customerChanged || customerDataUpdated) {
        if (currentCustomer != null) {
          _deliveryAddressCtrl.text = currentCustomer.deliveryAddress ?? '';
          _syncCustomerWithFiscal(currentCustomer);
        } else {
          _deliveryAddressCtrl.clear();
          _fiscalDocType = _voucherType == 1 ? 80 : 99;
          _fiscalTaxCondition = _voucherType == 1
              ? 'responsable_inscripto'
              : 'consumidor_final';
          _fiscalDocNumberCtrl.clear();
          _fiscalReceiverNameCtrl.clear();
          _fiscalReceiverAddressCtrl.clear();
        }
      } else {
        _deliveryAddressCtrl.text = draft.deliveryAddress;
        _fiscalDocType = draft.fiscalDocType;
        _fiscalDocNumberCtrl.text = draft.fiscalDocNumber;
        _fiscalReceiverNameCtrl.text = draft.fiscalReceiverName;
        _fiscalReceiverAddressCtrl.text = draft.fiscalReceiverAddress;
        _fiscalTaxCondition = draft.fiscalTaxCondition;
        if (_voucherType == 1) {
          _fiscalDocType = 80;
          if (_fiscalTaxCondition != 'responsable_inscripto' &&
              _fiscalTaxCondition != 'monotributo') {
            _fiscalTaxCondition = 'responsable_inscripto';
          }
        } else if (_voucherType == 6 &&
            (_fiscalTaxCondition == 'responsable_inscripto' ||
                _fiscalTaxCondition == 'monotributo')) {
          _fiscalTaxCondition = 'consumidor_final';
        }
      }
    } else {
      if (isIssuerInscripto && _voucherType == 11) {
        _voucherType = 6;
      } else if (isIssuerMonotributo && _voucherType != 11) {
        _voucherType = 11;
      }
      // Auto-seleccionar el cliente asignado al ticket actual o el último usado en Cta Cte
      _selectedCustomer = widget.initialCustomer ??
          posProvider.selectedCustomer ??
          posProvider.lastSelectedCustomer;
      if (_selectedCustomer != null) {
        _deliveryAddressCtrl.text = _selectedCustomer!.deliveryAddress ?? '';
        _syncCustomerWithFiscal(_selectedCustomer);
      }

      // Recuperar estado persistente si existe, o usar la memoria del último flete
      _requiresDispatch = posProvider.currentRequiresDispatch;
      _fulfillmentStatus = posProvider.currentFulfillmentStatus;

      // Si la venta actual tiene 0 (porque acabamos de empezar o limpiar), sugerimos el último usado
      final initialShipping = posProvider.shippingCost > 0
          ? posProvider.shippingCost
          : posProvider.lastUsedShippingCost;

      _shippingCostCtrl = TextEditingController(
          text: initialShipping > 0 ? initialShipping.toArsInput() : '');
      final existingSupFreight =
          _getCheckoutSupplierFreightAmountSafe(posProvider);
      _passSupplierFreightToCustomer =
          _getCheckoutSupplierFreightPassSafe(posProvider);
      _expandSupplierFreight = existingSupFreight > 0.009;
      _supplierFreightCtrl = TextEditingController(
        text: existingSupFreight > 0.009 ? existingSupFreight.toArsInput() : '',
      );
    }

    // Sincronizar la memoria local del diálogo con el último flete usado
    // (No llamamos a setShippingCost del provider para no alterar el total del fondo prematuramente)
    _shippingCostCtrl.addListener(() {
      setState(() {});
      _syncPaymentsWithGrandTotal();
    });
    _loadPreferences();
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initFirstLine();
      try {
        final custProv = context.read<CustomerProvider>();
        if (custProv.customers.isEmpty && !custProv.isLoading) {
          custProv.fetchCustomers();
        }
      } catch (_) {}
    });
    _cashTenderedCtrl.addListener(() => setState(() {}));
  }

  KeyEvent? _lastHandledKeyEvent;

  bool _handleHardwareKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (!mounted) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    if (identical(event, _lastHandledKeyEvent)) return true;

    final provider = context.read<PosProvider>();
    final settings = context.read<SettingsProvider>().settings;
    final key = event.logicalKey;

    final isCtrl = HardwareKeyboard.instance.logicalKeysPressed
            .contains(LogicalKeyboardKey.controlLeft) ||
        HardwareKeyboard.instance.logicalKeysPressed
            .contains(LogicalKeyboardKey.controlRight);
    final isShift = HardwareKeyboard.instance.logicalKeysPressed
            .contains(LogicalKeyboardKey.shiftLeft) ||
        HardwareKeyboard.instance.logicalKeysPressed
            .contains(LogicalKeyboardKey.shiftRight);

    if (isCtrl && !isShift) {
      int? orderNum;
      if (key == LogicalKeyboardKey.digit1 ||
          key == LogicalKeyboardKey.numpad1) {
        orderNum = 1;
      } else if (key == LogicalKeyboardKey.digit2 ||
          key == LogicalKeyboardKey.numpad2) {
        orderNum = 2;
      } else if (key == LogicalKeyboardKey.digit3 ||
          key == LogicalKeyboardKey.numpad3) {
        orderNum = 3;
      } else if (key == LogicalKeyboardKey.digit4 ||
          key == LogicalKeyboardKey.numpad4) {
        orderNum = 4;
      } else if (key == LogicalKeyboardKey.digit5 ||
          key == LogicalKeyboardKey.numpad5) {
        orderNum = 5;
      } else if (key == LogicalKeyboardKey.digit6 ||
          key == LogicalKeyboardKey.numpad6) {
        orderNum = 6;
      } else if (key == LogicalKeyboardKey.digit7 ||
          key == LogicalKeyboardKey.numpad7) {
        orderNum = 7;
      } else if (key == LogicalKeyboardKey.digit8 ||
          key == LogicalKeyboardKey.numpad8) {
        orderNum = 8;
      }

      if (orderNum != null) {
        _lastHandledKeyEvent = event;
        _selectPaymentMethodByOrderIndex(orderNum);
        return true;
      }
      return false;
    }

    if (isCtrl) {
      return false;
    }

    if (key == LogicalKeyboardKey.escape) {
      if (!_isSubmitting &&
          !provider.isLoading &&
          !_lines.any((l) => l.mpPaid)) {
        _lastHandledKeyEvent = event;
        _saveDraftToProvider();
        Navigator.of(context).pop();
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (_canSubmit && !_isSubmitting && !provider.isLoading) {
        _lastHandledKeyEvent = event;
        _processCheckout();
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.f2) {
      if (!_isSubmitting &&
          !provider.isLoading &&
          _lines.any((l) => l.method?.isCash == true)) {
        _lastHandledKeyEvent = event;
        _syncCashField(autoFocus: true, forceExact: true);
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.f4) {
      if (!_isSubmitting &&
          !provider.isLoading &&
          (_pendingBalance > 0.01 || _lines.length == 1)) {
        _lastHandledKeyEvent = event;
        _addLine();
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.f6) {
      if (!_isSubmitting && !provider.isLoading) {
        _lastHandledKeyEvent = event;
        _openCustomerPicker();
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.f7) {
      if (!_isSubmitting && !provider.isLoading) {
        _lastHandledKeyEvent = event;
        setState(() => _printReceipt = !_printReceipt);
        SharedPreferences.getInstance().then((prefs) {
          prefs.setBool('auto_print_receipt', _printReceipt);
        });
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.f8) {
      if (!_isSubmitting && !provider.isLoading && _printReceipt) {
        _lastHandledKeyEvent = event;
        setState(() => _showPreview = !_showPreview);
        SharedPreferences.getInstance().then((prefs) {
          prefs.setBool('show_preview_receipt', _showPreview);
        });
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.f9) {
      if (!_isSubmitting &&
          !provider.isLoading &&
          settings?.afipEnabled == true) {
        _lastHandledKeyEvent = event;
        setState(() {
          _isFiscalMode = !_isFiscalMode;
          if (_isFiscalMode) {
            if (_selectedCustomer != null) {
              _syncCustomerWithFiscal(_selectedCustomer);
            }
            _syncFiscalDocTypeWithAmount();
          }
          _syncPaymentsWithGrandTotal();
        });
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.f10) {
      if (!_isSubmitting &&
          !provider.isLoading &&
          settings?.features.logistics == true &&
          widget.saleId == null) {
        _lastHandledKeyEvent = event;
        setState(() {
          if (!_requiresDispatch) {
            _requiresDispatch = true;
            _fulfillmentStatus = 'pending';
          } else if (_fulfillmentStatus == 'pending') {
            _requiresDispatch = true;
            _fulfillmentStatus = 'delivered';
          } else {
            _requiresDispatch = false;
            _fulfillmentStatus = 'pending';
          }
        });
        provider.setCurrentLogistics(_requiresDispatch, _fulfillmentStatus);
        _syncPaymentsWithGrandTotal();
        return true;
      }
      return false;
    }

    return false;
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      final hasDraft = widget.saleId == null && _getCheckoutDraft(_posProviderRef) != null;
      final settings = context.read<SettingsProvider>().settings;
      final issuerCond = (settings?.taxCondition ?? '').trim().toLowerCase();
      final isIssuerInscripto = issuerCond.contains('inscripto');
      final isIssuerMonotributo =
          issuerCond.contains('monotributo') || issuerCond.contains('exento');

      setState(() {
        _printReceipt = prefs.getBool('auto_print_receipt') ?? true;
        _showPreview = prefs.getBool('show_preview_receipt') ?? false;

        if (!hasDraft) {
          // Memoria del último comprobante usado (A=1, B=6, C=11), coherente con la condición IVA del negocio
          int? resolvedVoucher = prefs.getInt('last_voucher_type');
          if (resolvedVoucher != null && ![1, 6, 11].contains(resolvedVoucher)) {
            resolvedVoucher = null;
          }
          if (isIssuerInscripto && (resolvedVoucher == null || resolvedVoucher == 11)) {
            resolvedVoucher = 6; // Responsable Inscripto emite Factura B (o A) por defecto
          } else if (isIssuerMonotributo) {
            resolvedVoucher = 11; // Monotributo / Exento emite Factura C por defecto
          }

          if (resolvedVoucher != null) {
            _voucherType = resolvedVoucher;
            if (_selectedCustomer == null) {
              if (resolvedVoucher == 1) {
                _fiscalDocType = 80;
                _fiscalTaxCondition = 'responsable_inscripto';
              } else {
                _fiscalDocType = _exceedsAnonymousLimit ? 96 : 99;
                _fiscalTaxCondition = 'consumidor_final';
              }
            } else {
              // Si hay un cliente seleccionado, asegurar consistencia para Factura A
              if (resolvedVoucher == 1 && _fiscalDocType != 80) _fiscalDocType = 80;
              if (resolvedVoucher == 1 &&
                  _fiscalTaxCondition != 'responsable_inscripto' &&
                  _fiscalTaxCondition != 'monotributo') {
                _fiscalTaxCondition = 'responsable_inscripto';
              }
            }
          }
        }
      });
    }
  }

  void _initFirstLine() {
    final provider = context.read<PosProvider>();
    final settings = context.read<SettingsProvider>().settings;
    if (provider.paymentMethods.isEmpty) return;

    final defaultCash = provider.paymentMethods.firstWhere((p) => p.isCash,
        orElse: () => provider.paymentMethods.first);

    final draft = widget.saleId == null ? _getCheckoutDraft(provider) : null;

    if (draft != null && draft.lines.isNotEmpty) {
      final restoredLines = <PaymentLine>[];
      final restoredMethods = <PaymentMethod?>[];

      for (final dLine in draft.lines) {
        final matchedMethod = provider.paymentMethods.firstWhere(
          (m) =>
              (dLine.methodId != null && m.id == dLine.methodId) ||
              (dLine.methodCode != null && m.code == dLine.methodCode),
          orElse: () => defaultCash,
        );

        final line = PaymentLine(
          method: matchedMethod,
          initialAmount: dLine.amount,
          defaultCardSurcharge: settings?.globalCardPercentage,
          disableSurcharge: _isCartAlreadySurcharged,
          isAutoCalculated: dLine.isAutoCalculated,
        );
        if (!_isCartAlreadySurcharged && dLine.percentageText.isNotEmpty) {
          line.percentageController.text = dLine.percentageText;
        }
        line.mpPaid = dLine.mpPaid;
        line.mpPaymentId = dLine.mpPaymentId;
        line.mpOrderId = dLine.mpOrderId;
        line.mpExternalReference = dLine.mpExternalReference;
        line.checkBankController.text = dLine.checkBank;
        line.checkNumberController.text = dLine.checkNumber;
        line.checkIssuerCuitController.text = dLine.checkIssuerCuit;
        line.checkIssuerNameController.text = dLine.checkIssuerName;
        if (dLine.checkIssueDate.isNotEmpty) {
          line.checkIssueDateController.text = dLine.checkIssueDate;
        }
        if (dLine.checkPaymentDate.isNotEmpty) {
          line.checkPaymentDateController.text = dLine.checkPaymentDate;
        }
        if (dLine.transferAccountAlias != null) {
          line.transferAliasController.text = dLine.transferAccountAlias!;
        }
        line.transferSenderController.text = dLine.transferSenderName;
        line.controller.addListener(_onAmountChanged);
        line.percentageController.addListener(_onAmountChanged);
        restoredLines.add(line);
        restoredMethods.add(matchedMethod);
      }

      setState(() {
        _lines.addAll(restoredLines);
        _previousValidMethods.addAll(restoredMethods);
      });

      final currentTargetTotal = _baseTotal + _shippingCostToApply;
      final totalChanged =
          (currentTargetTotal - draft.lastTargetTotal).abs() > 0.01;

      if (draft.cashTenderedText.isNotEmpty) {
        _cashTenderedCtrl.text = draft.cashTenderedText;
      }

      if (_lines.length == 1 && !_lines[0].mpPaid) {
        // Si es pago único y cambió el carrito al salir y volver a entrar,
        // actualizar automáticamente el monto manteniendo el método elegido.
        if (totalChanged) {
          _syncPaymentsWithGrandTotal();
        }
        _syncCashField(autoFocus: _lines[0].method?.isCash == true);
        if (_lines[0].method?.isCash == true) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _cashTenderedFocus.requestFocus();
              _cashTenderedCtrl.selection = TextSelection(
                baseOffset: 0,
                extentOffset: _cashTenderedCtrl.text.length,
              );
            }
          });
        } else {
          _dialogFocusNode.requestFocus();
        }
      } else if (_lines.length >= 2) {
        // En Pago Mixto: si cambió el total del carrito, ajustar la última línea no acreditada
        if (totalChanged && !_lines.last.mpPaid) {
          final otherSum = _lines
              .take(_lines.length - 1)
              .fold(0.0, (double s, l) => s + l.amount);
          final rem =
              (currentTargetTotal - otherSum).clamp(0.0, double.infinity);
          _lines.last.controller.removeListener(_onAmountChanged);
          _lines.last.controller.text =
              rem > 0.009 ? rem.toArsInput() : '0';
          _lines.last.controller.addListener(_onAmountChanged);
        }
        _syncCashField(autoFocus: false);
        _dialogFocusNode.requestFocus();
      }
      setState(() {});
      return;
    }

    PaymentMethod defaultMethod = defaultCash;
    if (_selectedCustomer != null) {
      final ccMethod = provider.paymentMethods
          .where((p) => p.code == 'cuenta_corriente')
          .firstOrNull;
      if (ccMethod != null) {
        final settingsProv = context.read<SettingsProvider>();
        final isLocked = settingsProv.settings != null &&
            !settingsProv.features.currentAccounts;
        if (!isLocked) {
          defaultMethod = ccMethod;
        }
      }
    }

    final line = PaymentLine(
      method: defaultMethod,
      initialAmount:
          _baseTotal + (_requiresDispatch ? _shippingCostToApply : 0.0),
      defaultCardSurcharge: settings?.globalCardPercentage,
      disableSurcharge: _isCartAlreadySurcharged,
    );
    line.controller.addListener(_onAmountChanged);
    line.percentageController.addListener(_onAmountChanged);
    setState(() {
      _lines.add(line);
      _previousValidMethods.add(defaultMethod);
    });
    // Sincronizar el campo tendered con el efectivo requerido (con auto-focus en init)
    _syncCashField(autoFocus: defaultMethod.isCash);
    if (!defaultMethod.isCash) {
      _dialogFocusNode.requestFocus();
    }
  }

  @override
  void dispose() {
    _saveDraftToProvider();
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    for (var line in _lines) {
      line.dispose();
    }
    _cashTenderedCtrl.dispose();
    _shippingCostCtrl.dispose();
    _supplierFreightCtrl.dispose();
    _cashTenderedFocus.dispose();
    _dialogFocusNode.dispose();
    _deliveryAddressCtrl.dispose();
    _fiscalDocNumberCtrl.dispose();
    _fiscalReceiverNameCtrl.dispose();
    _fiscalReceiverAddressCtrl.dispose();
    super.dispose();
  }

  void _onAmountChanged() {
    if (_lines.length >= 2) {
      final lastLine = _lines.last;
      if (lastLine.amountFocus.hasFocus) {
        // Si el cajero edita manualmente el último medio de pago, desactivar auto-ajuste
        lastLine.isAutoCalculated = false;
      } else if (lastLine.isAutoCalculated && !lastLine.mpPaid) {
        final otherLinesSum = _lines
            .take(_lines.length - 1)
            .fold(0.0, (double s, l) => s + l.amount);
        final targetTotal = _baseTotal + _shippingCostToApply;
        final remaining =
            (targetTotal - otherLinesSum).clamp(0.0, double.infinity);
        final newText = remaining > 0.009 ? remaining.toArsInput() : '0';
        if (lastLine.controller.text != newText) {
          lastLine.controller.removeListener(_onAmountChanged);
          lastLine.controller.text = newText;
          lastLine.controller.selection = TextSelection.fromPosition(
            TextPosition(offset: lastLine.controller.text.length),
          );
          lastLine.controller.addListener(_onAmountChanged);
        }
      }
    }
    _syncCashField(forceExact: !_cashTenderedFocus.hasFocus);
    setState(() {});
  }

  /// Sincroniza el campo "Efectivo Recibido" con la porción en efectivo actual.
  /// Se llama en cada cambio estructural: agregar/quitar línea o cambiar método.
  /// [autoFocus] pone el cursor en el campo para que el cajero tipee el monto recibido.
  /// [forceExact] fuerza la nivelación al monto exacto requerido (ej. al presionar F2).
  void _syncCashField({bool autoFocus = false, bool forceExact = false}) {
    final req = _lines
        .where((l) => l.method?.isCash == true)
        .fold(0.0, (double sum, l) => sum + l.amount);

    // Actualizar el texto solo si el valor difiere (evita recursión del listener)
    // SOLO sobreescribir si forceExact es true, si no hay efectivo requerido (req <= 0),
    // si el campo está vacío o si el monto entregado es inferior al requerido
    final currentText = _cashTenderedCtrl.text.trim();
    final currentAmount = ArsThousandsInputFormatter.parse(currentText);
    final newText = req > 0 ? req.toArsInput() : '';

    if (forceExact || req <= 0 || currentText.isEmpty || currentAmount < req) {
      if (currentText != newText) {
        _cashTenderedCtrl.text = newText;
        // Mover cursor al final del texto
        _cashTenderedCtrl.selection = TextSelection.fromPosition(
          TextPosition(offset: _cashTenderedCtrl.text.length),
        );
      }
    }

    if (autoFocus && req > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _cashTenderedFocus.requestFocus();
          _cashTenderedCtrl.selection = TextSelection(
            baseOffset: 0,
            extentOffset: _cashTenderedCtrl.text.length,
          );
        }
      });
    } else if (req <= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final anyLineFocused = _lines
            .any((l) => l.amountFocus.hasFocus || l.percentageFocus.hasFocus);
        if (!anyLineFocused) {
          _dialogFocusNode.requestFocus();
        }
      });
    }
  }

  /// Cuando el flete cambia y hay UNA SOLA línea de pago, actualiza el
  /// monto automáticamente para que el Saldo Pendiente quede en $0.
  void _syncPaymentsWithGrandTotal() {
    if (_lines.length != 1) {
      if (_lines.length > 1 &&
          _lines.last.isAutoCalculated &&
          !_lines.last.mpPaid) {
        _onAmountChanged();
      }
      return;
    }
    final line = _lines[0];
    if (line.mpPaid) return; // No sobrescribir monto de un pago electrónico ya acreditado
    final newTotal = _baseTotal + _shippingCostToApply;
    // Actualizar el amount de la línea
    final newText = newTotal.toArsInput();
    if (line.controller.text != newText) {
      line.controller.text = newText;
      line.controller.selection = TextSelection.fromPosition(
        TextPosition(offset: line.controller.text.length),
      );
    }
    // Sincronizar el campo de efectivo recibido
    _syncCashField(forceExact: true);
  }

  void _addLine() {
    final provider = context.read<PosProvider>();
    final settings = context.read<SettingsProvider>().settings;
    if (provider.paymentMethods.isEmpty) return;

    final bool isSplitFromSingleFullLine =
        _pendingBalance <= 0.01 && _lines.length == 1;

    // Auto-fill available balance
    double left = _pendingBalance > 0 ? _pendingBalance : 0.0;

    final defaultMethod = provider.paymentMethods.firstWhere(
      (m) => m.code != 'cuenta_corriente',
      orElse: () => provider.paymentMethods.first,
    );

    final line = PaymentLine(
      method: defaultMethod,
      initialAmount: left,
      defaultCardSurcharge: settings?.globalCardPercentage,
      disableSurcharge: _isCartAlreadySurcharged,
      isAutoCalculated: true,
    );
    line.controller.addListener(_onAmountChanged);
    line.percentageController.addListener(_onAmountChanged);
    setState(() {
      _lines.add(line);
      _previousValidMethods.add(defaultMethod);
    });

    if (isSplitFromSingleFullLine && _lines.isNotEmpty) {
      // Si el cajero presionó F4 directo con el 100% en la Línea 1, enfocar y seleccionar
      // el Monto a Cubrir de la Línea 1 para que al tipear la entrega parcial, la Línea 2
      // calcule el saldo restante automáticamente en vivo.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _lines.isNotEmpty && !_lines[0].mpPaid) {
          _lines[0].amountFocus.requestFocus();
          _lines[0].controller.selection = TextSelection(
            baseOffset: 0,
            extentOffset: _lines[0].controller.text.length,
          );
        }
      });
      _syncCashField(autoFocus: false, forceExact: true);
    } else {
      // Sincronizar el efectivo y auto-enfocar: el cajero tiene que tipear cuánto le dan
      _syncCashField(autoFocus: defaultMethod.isCash, forceExact: true);
    }
  }

  void _removeLine(int index) {
    if (_lines.length > 1) {
      final line = _lines[index];
      if (line.mpPaid) return; // No permitir quitar un pago ya acreditado
      line.controller.removeListener(_onAmountChanged);
      line.percentageController.removeListener(_onAmountChanged);
      line.dispose();
      setState(() {
        _lines.removeAt(index);
        if (index < _previousValidMethods.length) {
          _previousValidMethods.removeAt(index);
        }
      });
      if (_lines.length == 1) {
        _syncPaymentsWithGrandTotal();
      } else {
        // Re-sincronizar al quitar una línea (puede cambiar el efectivo requerido)
        _syncCashField(forceExact: true);
      }
    }
  }

  double get _totalBaseAmount =>
      _lines.fold(0, (sum, line) => sum + line.amount);
  double get _totalSurcharge =>
      _lines.fold(0, (sum, line) => sum + line.surcharge);

  double get _shippingCostToApply {
    if (_requiresDispatch && _fulfillmentStatus == 'pending') {
      return ArsThousandsInputFormatter.parse(_shippingCostCtrl.text);
    }
    return 0.0;
  }

  double get _currentIibbAmount {
    if (_frozenIibbAmount != null) return _frozenIibbAmount!;
    if (_isFiscalMode &&
        IibbFiscalCalculator.normalizeTaxConditionKey(_fiscalTaxCondition) ==
            'consumidor_final') {
      return 0.0;
    }
    // FINDING-SALES-09: Si es una venta diferida cobrada desde la lista (widget.saleId != null)
    // o el carrito fue limpiado en fondo, usar overrideTotal: widget.total para no caer a $0.
    final posProvider = context.read<PosProvider>();
    final settings = context.read<SettingsProvider>().settings;
    final extra = _totalSurcharge + _shippingCostToApply;
    final effectiveRateOverride = _customIibbRateOverride ??
        ((_isFiscalCuitSubjectToIibb && (_effectiveIibbRate ?? 0.0) > 0)
            ? _effectiveIibbRate
            : null);
    final useOverrideTotal = widget.saleId != null || posProvider.cart.isEmpty;
    final effectiveSettings =
        (_isFiscalMode && _voucherType == 11 && settings != null)
            ? settings.copyWith(
                iibbCalculationBase: IibbFiscalCalculator.baseGrossWithVat,
              )
            : settings;
    return posProvider.calculateIibbPerceptionAmount(
      settings: effectiveSettings,
      customer: _effectiveIibbCustomer,
      extraAmount: extra,
      overrideTotal: useOverrideTotal ? widget.total : null,
      overrideRate: effectiveRateOverride,
    );
  }

  double get _effectiveCartTotal {
    if (_frozenCartTotal != null) return _frozenCartTotal!;
    if (widget.saleId != null) return widget.total;
    final posProvider = context.read<PosProvider>();
    return posProvider.cart.isNotEmpty ? posProvider.cartSubtotal : widget.total;
  }

  double get _baseTotal => _effectiveCartTotal + _currentIibbAmount;

  double get _grandTotal => _baseTotal + _totalSurcharge + _shippingCostToApply;

  double get _parsedCheckoutSupplierFreight =>
      ArsThousandsInputFormatter.parse(_supplierFreightCtrl.text);

  void _applyGlobalSupplierFreightState() {
    if (widget.saleId != null) return;
    final posProvider = context.read<PosProvider>();
    if (!_hasCartItemsSafe(posProvider)) return;
    final amount = _parsedCheckoutSupplierFreight;
    try {
      posProvider.applyCheckoutSupplierFreight(
        amount,
        passToCustomer: _passSupplierFreightToCustomer,
      );
    } catch (_) {}
    setState(() {});
    _syncPaymentsWithGrandTotal();
  }

  Widget _buildSupplierFreightCheckoutSection() {
    final amount = _parsedCheckoutSupplierFreight;
    final isActive = amount > 0.009;
    final hasPaidMp = _lines.any((l) => l.mpPaid);

    return Container(
      key: const ValueKey('checkout_supplier_freight_card'),
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: isActive ? const Color(0xFFFFFBEB) : Colors.grey.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isActive ? const Color(0xFFF59E0B) : Colors.grey.shade300,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const ValueKey('checkout_supplier_freight_header'),
            borderRadius: BorderRadius.circular(9),
            onTap: () => setState(
              () => _expandSupplierFreight = !_expandSupplierFreight,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  Icon(
                    Icons.inventory_2_outlined,
                    size: 17,
                    color: isActive
                        ? const Color(0xFFB45309)
                        : Colors.blueGrey.shade700,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Costo Flete Proveedor (del pedido)',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: isActive
                            ? const Color(0xFF78350F)
                            : Colors.blueGrey.shade800,
                      ),
                    ),
                  ),
                  if (isActive)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: _passSupplierFreightToCustomer
                            ? const Color(0xFFDBEAFE)
                            : const Color(0xFFFEF3C7),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        _passSupplierFreightToCustomer
                            ? '+\$${amount.toCurrency()} al cobro'
                            : '\$${amount.toCurrency()} en costo',
                        style: TextStyle(
                          fontSize: 10.8,
                          fontWeight: FontWeight.w800,
                          color: _passSupplierFreightToCustomer
                              ? const Color(0xFF1E40AF)
                              : const Color(0xFF92400E),
                        ),
                      ),
                    ),
                  const SizedBox(width: 4),
                  Icon(
                    _expandSupplierFreight
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 19,
                    color: Colors.blueGrey.shade600,
                  ),
                ],
              ),
            ),
          ),
          if (_expandSupplierFreight) ...[
            Divider(
              height: 1,
              color: isActive ? const Color(0xFFFDE68A) : Colors.grey.shade200,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Ajusta el costo y ganancia de este ticket (sin cambiar precios de catálogo ni efectivo de caja).',
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.blueGrey.shade700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 36,
                    child: TextField(
                      key: const ValueKey('checkout_supplier_freight_input'),
                      controller: _supplierFreightCtrl,
                      enabled: !hasPaidMp,
                      keyboardType: TextInputType.number,
                      inputFormatters: const [ArsThousandsInputFormatter()],
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Monto de flete del proveedor (\$)',
                        labelStyle: const TextStyle(fontSize: 11),
                        prefixText: '\$ ',
                        suffixIcon: _supplierFreightCtrl.text.trim().isNotEmpty
                            ? IconButton(
                                key: const ValueKey(
                                    'checkout_supplier_freight_clear_btn'),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 24,
                                  minHeight: 24,
                                ),
                                icon:
                                    const Icon(Icons.close_rounded, size: 14),
                                onPressed: hasPaidMp
                                    ? null
                                    : () {
                                        _supplierFreightCtrl.clear();
                                        _applyGlobalSupplierFreightState();
                                      },
                              )
                            : null,
                        filled: true,
                        fillColor: Colors.white,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 8,
                        ),
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (_) => _applyGlobalSupplierFreightState(),
                    ),
                  ),
                  const SizedBox(height: 7),
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          key: const ValueKey(
                              'checkout_supplier_freight_absorb'),
                          borderRadius: BorderRadius.circular(8),
                          onTap: hasPaidMp
                              ? null
                              : () {
                                  if (_passSupplierFreightToCustomer) {
                                    _passSupplierFreightToCustomer = false;
                                    _applyGlobalSupplierFreightState();
                                  }
                                },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 7),
                            decoration: BoxDecoration(
                              color: !_passSupplierFreightToCustomer
                                  ? const Color(0xFFFEF3C7)
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: !_passSupplierFreightToCustomer
                                    ? const Color(0xFFD97706)
                                    : Colors.grey.shade300,
                                width:
                                    !_passSupplierFreightToCustomer ? 1.4 : 1.0,
                              ),
                            ),
                            child: Text(
                              '🔒 No cobrar al cliente',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.2,
                                fontWeight: FontWeight.w700,
                                color: !_passSupplierFreightToCustomer
                                    ? const Color(0xFF92400E)
                                    : Colors.blueGrey.shade800,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: InkWell(
                          key: const ValueKey(
                              'checkout_supplier_freight_passthrough'),
                          borderRadius: BorderRadius.circular(8),
                          onTap: hasPaidMp
                              ? null
                              : () {
                                  if (!_passSupplierFreightToCustomer) {
                                    _passSupplierFreightToCustomer = true;
                                    _applyGlobalSupplierFreightState();
                                  }
                                },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 7),
                            decoration: BoxDecoration(
                              color: _passSupplierFreightToCustomer
                                  ? const Color(0xFFDBEAFE)
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: _passSupplierFreightToCustomer
                                    ? const Color(0xFF2563EB)
                                    : Colors.grey.shade300,
                                width:
                                    _passSupplierFreightToCustomer ? 1.4 : 1.0,
                              ),
                            ),
                            child: Text(
                              '➕ Sumarlo al total a cobrar',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.2,
                                fontWeight: FontWeight.w700,
                                color: _passSupplierFreightToCustomer
                                    ? const Color(0xFF1E40AF)
                                    : Colors.blueGrey.shade800,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (isActive) ...[
                    const SizedBox(height: 6),
                    Text(
                      _passSupplierFreightToCustomer
                          ? '➕ Se reparten \$${amount.toCurrency()} en los ítems y se actualiza el total a pagar.'
                          : '🔒 No se cobra al cliente: \$${amount.toCurrency()} solo descuentan de la ganancia de este ticket.',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: _passSupplierFreightToCustomer
                            ? const Color(0xFF1E40AF)
                            : const Color(0xFF92400E),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _openAgreedTotalRoundingDialog() async {
    if (widget.saleId != null) return;
    final posProvider = context.read<PosProvider>();
    if (posProvider.cart.isEmpty) return;

    final currentMerch = _effectiveCartTotal;
    if (currentMerch <= 0) return;

    final settings = context.read<SettingsProvider>().settings;
    final nonIibbExtras = _totalSurcharge + _shippingCostToApply;
    final currentIibb = _currentIibbAmount;
    final activeIibbRate =
        currentIibb > 0.009 ? (_effectiveIibbRate ?? 0.0) : 0.0;
    final hasActiveIibb = currentIibb > 0.009 && activeIibbRate > 0.0;
    final calcBase =
        settings?.iibbCalculationBase ?? IibbFiscalCalculator.baseNetWithoutVat;
    final isFacturaC = _isFiscalMode && _voucherType == 11;
    final cartLines = posProvider.cart
        .map((item) => IibbTaxableLine(
              subtotal: item.subtotal,
              ivaRate: item.product.ivaRate,
            ))
        .toList();

    List<double> buildQuickTargets(double referenceTotal) {
      final seenTargets = <int>{};
      final result = <double>[];
      for (final step in [100, 500, 1000]) {
        double candidate = ((referenceTotal / step).floor() * step).toDouble();
        if ((referenceTotal - candidate).abs() < 0.01) {
          candidate = (referenceTotal - step).floorToDouble();
        }
        if (candidate > 0 && candidate < referenceTotal - 0.01) {
          final centsKey = (candidate * 100).round();
          if (seenTargets.add(centsKey)) {
            result.add(candidate);
          }
        }
      }
      return result;
    }

    bool pactFinalWithIibb = hasActiveIibb;
    final ctrl = TextEditingController(
      text: (pactFinalWithIibb ? _grandTotal : currentMerch).toArsInput(),
    );
    final focusNode = FocusNode();

    final double? targetMerch = await showDialog<double>(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final parsed = ArsThousandsInputFormatter.parse(ctrl.text);
            final quickTargets =
                buildQuickTargets(pactFinalWithIibb ? _grandTotal : currentMerch);

            AgreedTotalSolution? inverseSolution;
            double resolvedMerch = parsed;
            double previewIibb = currentIibb;
            double estimatedGrand = _grandTotal;

            if (parsed > 0) {
              if (pactFinalWithIibb && hasActiveIibb) {
                inverseSolution = IibbFiscalCalculator.solveAgreedGrandTotal(
                  lines: cartLines,
                  targetGrandTotal: parsed,
                  extraAmount: nonIibbExtras,
                  iibbRate: activeIibbRate,
                  calculationBase: calcBase,
                  isFacturaC: isFacturaC,
                );
                resolvedMerch = inverseSolution.merchandiseTotal;
                previewIibb = inverseSolution.breakdown.iibbAmount;
                estimatedGrand = inverseSolution.breakdown.grandTotal;
              } else {
                resolvedMerch = parsed;
                final allocated =
                    IibbFiscalCalculator.allocateCentsProportionally(
                  cartLines.map((l) => l.subtotal).toList(),
                  (parsed * 100).round(),
                );
                final simulatedLines = <IibbTaxableLine>[
                  for (int i = 0; i < cartLines.length; i++)
                    IibbTaxableLine(
                      subtotal: allocated[i] / 100.0,
                      ivaRate: cartLines[i].ivaRate,
                    ),
                ];
                final simBreakdown = IibbFiscalCalculator.calculateBreakdown(
                  lines: simulatedLines,
                  extraAmount: nonIibbExtras,
                  iibbRate: activeIibbRate,
                  calculationBase: calcBase,
                  isFacturaC: isFacturaC,
                );
                previewIibb = simBreakdown.iibbAmount;
                estimatedGrand = simBreakdown.grandTotal;
              }
            }

            final diff = resolvedMerch > 0 ? resolvedMerch - currentMerch : 0.0;
            final canSubmit = parsed > 0 && resolvedMerch > 0;

            return AppModalShell(
              title: pactFinalWithIibb
                  ? 'Pactar / Absorber Total Final (c/ IIBB)'
                  : 'Pactar / Redondear Total de Mercadería',
              subtitle: 'Prorratea la diferencia para cierre fiscal exacto',
              icon: Icons.tune_rounded,
              accent: AppModalAccent.emerald,
              compact: true,
              maxWidth: 480,
              onClose: () => Navigator.of(dialogCtx).pop(),
              bodyPadding: const EdgeInsets.all(18),
              body: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    pactFinalWithIibb
                        ? 'Despeja inversamente el subtotal de mercadería para que Mercadería + IVA + Percepción IIBB cierren exactos al centavo en ARCA.'
                        : 'Prorratea la diferencia en cada línea del ticket para que el subtotal de ARCA y el comprobante cierren al centavo.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.blueGrey.shade700,
                    ),
                  ),
                  if (hasActiveIibb) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            key: const ValueKey('rounding_mode_final_with_iibb'),
                            label: const Text(
                              'Total Final (c/ IIBB)',
                              style: TextStyle(fontSize: 11.5),
                            ),
                            selected: pactFinalWithIibb,
                            onSelected: (selected) {
                              if (!selected || pactFinalWithIibb) return;
                              setDialogState(() {
                                pactFinalWithIibb = true;
                                ctrl.text = _grandTotal.toArsInput();
                                ctrl.selection = TextSelection.collapsed(
                                  offset: ctrl.text.length,
                                );
                              });
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ChoiceChip(
                            key: const ValueKey('rounding_mode_merchandise'),
                            label: const Text(
                              'Mercadería (s/ IIBB)',
                              style: TextStyle(fontSize: 11.5),
                            ),
                            selected: !pactFinalWithIibb,
                            onSelected: (selected) {
                              if (!selected || !pactFinalWithIibb) return;
                              setDialogState(() {
                                pactFinalWithIibb = false;
                                ctrl.text = currentMerch.toArsInput();
                                ctrl.selection = TextSelection.collapsed(
                                  offset: ctrl.text.length,
                                );
                              });
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceMuted,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Mercadería actual:',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '\$${currentMerch.toCurrency()}',
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                        if (hasActiveIibb) ...[
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Total actual (c/ IIBB ${activeIibbRate.toStringAsFixed(1)}%):',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.indigo.shade800,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                '\$${_grandTotal.toCurrency()}',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.indigo.shade900,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('agreed_total_input_field'),
                    controller: ctrl,
                    focusNode: focusNode,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    inputFormatters: const [ArsThousandsInputFormatter()],
                    onChanged: (_) => setDialogState(() {}),
                    onSubmitted: (_) {
                      if (canSubmit) Navigator.of(dialogCtx).pop(resolvedMerch);
                    },
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                    decoration: InputDecoration(
                      labelText: pactFinalWithIibb
                          ? 'Total Final Pactado a Cobrar (c/ IIBB)'
                          : 'Nuevo Subtotal de Mercadería Pactado',
                      prefixText: '\$ ',
                      filled: true,
                      fillColor: AppColors.surfaceMuted,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  if (quickTargets.isNotEmpty ||
                      (pactFinalWithIibb &&
                          hasActiveIibb &&
                          currentMerch < _grandTotal - 0.01)) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Redondeo rápido:',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.blueGrey.shade700,
                          ),
                        ),
                        if (pactFinalWithIibb &&
                            hasActiveIibb &&
                            currentMerch < _grandTotal - 0.01)
                          ActionChip(
                            key: const ValueKey('absorb_iibb_quick_chip'),
                            label: Text(
                              'Absorber IIBB (\$${currentMerch.toCurrency()})',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.teal.shade900,
                              ),
                            ),
                            backgroundColor: Colors.teal.shade50,
                            side: BorderSide(color: Colors.teal.shade200),
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              ctrl.text = currentMerch.toArsInput();
                              ctrl.selection = TextSelection.collapsed(
                                offset: ctrl.text.length,
                              );
                              setDialogState(() {});
                            },
                          ),
                        for (final t in quickTargets)
                          ActionChip(
                            label: Text(
                              '\$${t.toCurrency()}',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF1E40AF),
                              ),
                            ),
                            backgroundColor: AppColors.primarySoft,
                            side: const BorderSide(color: Color(0xFFBFDBFE)),
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              ctrl.text = t.toArsInput();
                              ctrl.selection = TextSelection.collapsed(
                                offset: ctrl.text.length,
                              );
                              setDialogState(() {});
                            },
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: diff < -0.01
                          ? Colors.green.shade50
                          : AppColors.surfaceMuted,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: diff < -0.01
                            ? Colors.green.shade200
                            : AppColors.border,
                      ),
                    ),
                    child: Column(
                      children: [
                        if (pactFinalWithIibb && hasActiveIibb) ...[
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Mercadería despejada:',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                '\$${resolvedMerch.toCurrency()}',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                        ],
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              diff < -0.01
                                  ? 'Bonificación por redondeo:'
                                  : 'Ajuste mercadería:',
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                            Text(
                              '${diff >= 0 ? '+' : '-'}\$${diff.abs().toCurrency()}',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: diff < -0.01
                                    ? Colors.green.shade800
                                    : AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                        if (previewIibb > 0.009) ...[
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Percepción IIBB (${activeIibbRate.toStringAsFixed(1)}%):',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              Text(
                                '+\$${previewIibb.toCurrency()}',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (nonIibbExtras.abs() > 0.01) ...[
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Envío / Recargo financiero:',
                                style: TextStyle(fontSize: 11.5),
                              ),
                              Text(
                                '+\$${nonIibbExtras.toCurrency()}',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (inverseSolution != null &&
                            !inverseSolution.isExactMatch) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Ajustado \$0,01 a favor del cliente para mantener cierre fiscal exacto en ARCA.',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: Colors.amber.shade900,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const Divider(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Total Final a Cobrar:',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '\$${estimatedGrand.toCurrency()}',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w900,
                                color: AppColors.primaryDark,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              footerActions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogCtx).pop(),
                  child: const Text('Cancelar'),
                ),
                ElevatedButton(
                  onPressed: canSubmit
                      ? () => Navigator.of(dialogCtx).pop(resolvedMerch)
                      : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Aplicar'),
                ),
              ],
            );
          },
        );
      },
    );

    ctrl.dispose();
    focusNode.dispose();

    if (!mounted || targetMerch == null || targetMerch <= 0) return;
    if ((targetMerch - currentMerch).abs() < 0.01) return;

    if (targetMerch < currentMerch - 0.01) {
      final pinResult = await AdminPinDialog.verifyAndGetPin(
        context,
        action:
            'Pactar / redondear mercadería de \$${currentMerch.toCurrency()} a \$${targetMerch.toCurrency()}',
        permissionKey: AppPermissions.applyDiscounts,
      );
      if (!mounted || pinResult == null) return;
      if (pinResult != 'ALREADY_AUTHORIZED') {
        posProvider.setAuthorizedDiscountPin(pinResult);
      }
    }

    posProvider.applyAgreedTotalRounding(targetMerch);
    setState(() {});
    _syncPaymentsWithGrandTotal();
    SnackBarService.success(
      context,
      '🎯 Mercadería pactada en \$${targetMerch.toCurrency()} (Total a cobrar: \$${_grandTotal.toCurrency()}).',
    );
  }
  double get _pendingBalance =>
      _baseTotal + _shippingCostToApply - _totalBaseAmount;

  double get _cashRequired {
    return _lines
        .where((l) => l.method?.isCash == true)
        .fold(0.0, (sum, l) => sum + l.total);
  }

  double get _actualTendered {
    if (_cashRequired == 0) return 0.0;
    final text = _cashTenderedCtrl.text.trim();
    if (text.isEmpty) return _cashRequired; // Campo vacío = pago exacto
    return ArsThousandsInputFormatter.parse(text);
  }

  double get _change {
    if (_cashRequired == 0) return 0.0;
    return _actualTendered - _cashRequired;
  }

  bool get _hasCuentaCorriente =>
      _lines.any((l) => l.method?.code == 'cuenta_corriente');

  double get _availableCredit {
    if (_selectedCustomer == null) return 0;
    return (_selectedCustomer!.creditLimit) - (_selectedCustomer!.balance);
  }

  double get _ccRequestedAmount => _lines
      .where((l) => l.method?.code == 'cuenta_corriente')
      .fold(0.0, (s, l) => s + l.total);

  bool get _exceedsCreditLimit =>
      _hasCuentaCorriente &&
      _selectedCustomer != null &&
      !_selectedCustomer!.isInternalAccount &&
      _selectedCustomer!.creditLimit > 0 &&
      _ccRequestedAmount > (_availableCredit + 0.01);

  bool get _canSubmit {
    // Bloquear si falta saldo O si hay sobrepago en las líneas
    if (_pendingBalance.abs() > 0.01) return false;
    // Bloquear si alguna línea tiene monto <= 0 o inválido
    if (_lines.any((l) => l.amount <= 0.001)) return false;
    if (_isFiscalMode && !_isFiscalValid) return false;
    // Validar efectivo recibido
    if (_cashRequired > 0) {
      final tendered = _actualTendered;
      final cashText = _cashTenderedCtrl.text.trim();
      // Bloquea si ingresó un monto menor al requerido (incluyendo 0 o negativos)
      if (cashText.isNotEmpty && tendered < (_cashRequired - 0.01)) {
        return false;
      }
    }
    if (_hasCuentaCorriente && _selectedCustomer == null) return false;

    final hasUnconfirmedMp = _lines.any((l) =>
        (l.method?.code == 'mercadopago_qr' ||
            l.method?.code == 'mercadopago_point') &&
        !l.mpPaid);
    if (hasUnconfirmedMp) return false;

    return true;
  }

  void _showProUpsellDialog([String? methodName]) {
    final isCheque = methodName?.toLowerCase().contains('cheque') == true;
    final title = isCheque ? 'Actualizá a Premium' : 'Actualizá a Premium';
    final content = isCheque
        ? 'El cobro con cheques de terceros es exclusivo del Plan Premium.\n\n¿Qué te permite?\n• Registrar cheques diferidos.\n• Visualizar la cartera en el dashboard.\n• Semáforo de pagos próximos.'
        : 'El módulo de Cuentas Corrientes es exclusivo para el Plan Premium.\n\n¿Qué te permite?\n• Fiar a tus clientes de confianza.\n• Controlar saldos deudores.\n• Armar estados de cuenta fiables.\n\nContatáte para subir al Plan Premium y desbloquearlo.';

    showDialog(
      context: context,
      builder: (ctx) => AppModalShell(
        title: title,
        subtitle: 'Función exclusiva del Plan Premium',
        icon: Icons.workspace_premium_rounded,
        accent: AppModalAccent.amber,
        compact: true,
        maxWidth: 420,
        useAlertDialogWrapper: true,
        onClose: () => Navigator.pop(ctx),
        bodyPadding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
        body: Text(
          content,
          style: const TextStyle(
            fontSize: 13.5,
            height: 1.45,
            color: AppColors.textPrimary,
          ),
        ),
        footerActions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Entendido'),
          ),
        ],
      ),
    );
  }

  Future<void> _openCustomerPicker() async {
    final settingsProv = context.read<SettingsProvider>();
    if (!(settingsProv.settings?.features.currentAccounts ?? false)) {
      _showProUpsellDialog('Cuenta Corriente');
      return;
    }
    final customerProvider = context.read<CustomerProvider>();
    if (customerProvider.customers.isEmpty && !customerProvider.isLoading) {
      try {
        await customerProvider.fetchCustomers();
      } catch (e) {
        if (mounted) {
          SnackBarService.error(
              context, 'No se pudo cargar la lista de clientes.');
        }
        return;
      }
    }

    if (!mounted) return;

    await showDialog<Customer>(
      context: context,
      builder: (ctx) => _CustomerPickerDialog(
        onSelected: (c) {
          context.read<PosProvider>().selectCustomer(c);
          final localTerminal = context.read<LocalTerminalProvider>();
          if (localTerminal.lockedPriceTier == 'none' &&
              c.defaultPriceTier != null &&
              c.defaultPriceTier!.isNotEmpty) {
            final appSettings = context.read<SettingsProvider>();
            if (appSettings.settings?.isPriceTierKeyAvailable(
                    c.defaultPriceTier!) ==
                true) {
              PriceTier tier;
              switch (c.defaultPriceTier) {
                case 'wholesale':
                  tier = PriceTier.wholesale;
                  break;
                case 'card':
                  tier = PriceTier.card;
                  break;
                default:
                  if (c.defaultPriceTier!.startsWith('custom_')) {
                    tier = PriceTier.custom;
                  } else {
                    tier = PriceTier.base;
                  }
              }
              final settings = appSettings.settings;

              if (tier == PriceTier.custom) {
                final customLabel = c.defaultPriceTier!.substring(7);
                final customTiers = settings?.customPriceTiers ?? [];
                final match = customTiers.firstWhere(
                    (t) => t['name'] == customLabel,
                    orElse: () => {});
                final mod = (match['modifier'] as num?)?.toDouble() ?? 0.0;
                context.read<PosProvider>().setPriceTier(
                      tier,
                      customFactor: 1 + (mod / 100),
                      customLabel: customLabel,
                    );
              } else {
                context.read<PosProvider>().setPriceTier(
                      tier,
                      wholesaleFactor: settings?.wholesalePriceFactor,
                      cardFactor: settings?.cardPriceFactor,
                    );
              }
            }
          }

          final provider = context.read<PosProvider>();
          final ccMethod = provider.paymentMethods
              .where((p) => p.code == 'cuenta_corriente')
              .firstOrNull;
          setState(() {
            _selectedCustomer = c;
            _customIibbRateOverride = null;
            _deliveryAddressCtrl.text = c.deliveryAddress ?? '';
            _syncCustomerWithFiscal(c);
            if (ccMethod != null &&
                !_hasCuentaCorriente &&
                _lines.isNotEmpty &&
                _lines.first.method?.isCash == true) {
              final sProv = context.read<SettingsProvider>();
              final isLocked = sProv.settings != null &&
                  !sProv.features.currentAccounts;
              if (!isLocked) {
                _lines.first.updateMethod(
                  ccMethod,
                  defaultCardSurcharge: sProv.settings?.globalCardPercentage,
                  disableSurcharge: _isCartAlreadySurcharged,
                );
                _previousValidMethods[0] = ccMethod;
              }
            }
            _syncPaymentsWithGrandTotal();
          });
          _syncCashField(autoFocus: false);
          Navigator.pop(ctx);
        },
      ),
    );
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _dialogFocusNode.requestFocus();
      });
    }
  }

  Future<void> _editCustomer(Customer customer) async {
    await showDialog(
      context: context,
      builder: (ctx) => CustomerFormDialog(customer: customer),
    );
    if (!mounted) return;
    final updated = context
        .read<CustomerProvider>()
        .customers
        .where((c) => c.id == customer.id)
        .firstOrNull;
    if (updated != null) {
      setState(() {
        _selectedCustomer = updated;
        _customIibbRateOverride = null;
        if (_deliveryAddressCtrl.text.trim().isEmpty &&
            updated.deliveryAddress != null &&
            updated.deliveryAddress!.isNotEmpty) {
          _deliveryAddressCtrl.text = updated.deliveryAddress!;
        }
        _syncCustomerWithFiscal(updated);
      });
      context.read<PosProvider>().selectCustomer(updated);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _dialogFocusNode.requestFocus();
    });
  }

  Future<void> _processCheckout() async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);
    try {
      String? creditLimitAdminPin;
      if (_hasCuentaCorriente) {
        if (_selectedCustomer == null) {
          SnackBarService.error(
              context, 'Debe seleccionar un cliente para fiar.');
          return;
        }
        // CC-08 / FINDING-CC-01: Si creditLimit > 0 y el cobro excede el disponible, exigir PIN de supervisor o rechazar.
        if (_exceedsCreditLimit) {
          SnackBarService.error(
              context,
              'El cliente no tiene límite de crédito suficiente. '
              'Disponible: \$${_availableCredit.toCurrency()}');
          final pinResult = await AdminPinDialog.verifyAndGetPin(
            context,
            action:
                'Exceder límite de crédito de ${_selectedCustomer!.name} (Disp: \$${_availableCredit.toCurrency()})',
          );
          if (!mounted || pinResult == null) {
            return;
          }
          if (pinResult != 'ALREADY_AUTHORIZED') {
            creditLimitAdminPin = pinResult;
          }
        }
      }

      final isPending = widget.saleId != null;
      final posProvider = context.read<PosProvider>();
      final currentUser = context.read<AuthProvider>().currentUser;
      final userName = currentUser?['name'] as String?;
      final settings = context.read<SettingsProvider>().settings;

      // Build Check Details Payload if a cheque is used
      dynamic checkDetailsPayload;
      final chequeLines =
          _lines.where((l) => l.method?.code == 'cheque').toList();
      if (chequeLines.isNotEmpty) {
        List<Map<String, dynamic>> checkList = [];
        for (var chequeLine in chequeLines) {
          if (chequeLine.checkBankController.text.trim().isEmpty ||
              chequeLine.checkNumberController.text.trim().isEmpty ||
              chequeLine.checkIssuerCuitController.text.trim().isEmpty ||
              chequeLine.checkIssuerNameController.text.trim().isEmpty) {
            SnackBarService.error(context,
                'Complete los datos obligatorios de todos los cheques (Banco, Número, CUIT, Firmante).');
            return;
          }
          checkList.add({
            'bank_name': chequeLine.checkBankController.text.trim(),
            'check_number': chequeLine.checkNumberController.text.trim(),
            'issuer_cuit': chequeLine.checkIssuerCuitController.text.trim(),
            'issuer_name': chequeLine.checkIssuerNameController.text.trim(),
            'issue_date': chequeLine.checkIssueDateController.text.trim(),
            'payment_date': chequeLine.checkPaymentDateController.text.trim(),
            'amount': chequeLine.total,
          });
        }
        checkDetailsPayload = checkList;
      }

      // Convert lines to payload
      List<Map<String, dynamic>> paymentsPayload = _lines
          .map((l) => {
                'payment_method_id': l.method!.id,
                'base_amount': l.amount,
                'surcharge_amount': l.surcharge,
                'total_amount': l.total,
                if (l.method!.code.toLowerCase().contains('transfer')) ...{
                  if (l.transferAliasController.text.trim().isNotEmpty)
                    'transfer_account_alias':
                        l.transferAliasController.text.trim(),
                  if (l.transferSenderController.text.trim().isNotEmpty)
                    'transfer_sender_name':
                        l.transferSenderController.text.trim(),
                },
                if (l.mpPaid) ...{
                  'mp_payment_id': l.mpPaymentId,
                  'mp_order_id': l.mpOrderId,
                  'reference_id': l.mpExternalReference,
                },
              })
          .toList();

      // Tanto A4 como Térmico 58mm/80mm muestran su Vista Previa dentro de PosProvider
      // DESPUÉS de registrar la venta y emitir el comprobante fiscal real en ARCA (con Nro, CAE y QR definitivos).
      final localTerminal =
          Provider.of<LocalTerminalProvider>(context, listen: false);

      context.read<PosProvider>().setShippingCost(
          ArsThousandsInputFormatter.parse(_shippingCostCtrl.text));

      bool success;

      final shiftId = context.read<CashRegisterProvider>().currentShift?.id;
      final userId = currentUser?['id'] as int?;

      if (shiftId == null) {
        SnackBarService.error(context, 'No hay turno de caja abierto');
        return;
      }

      Map<String, dynamic>? fiscalPayload;
      if (_isFiscalMode) {
        final cleanFiscalDoc = _fiscalDocNumberCtrl.text
            .trim()
            .replaceAll(RegExp(r'[^0-9]'), '');
        final int effectiveDocType;
        if (_voucherType == 1 || _fiscalTaxCondition != 'consumidor_final') {
          effectiveDocType = 80;
        } else if (cleanFiscalDoc.isEmpty) {
          effectiveDocType = _exceedsAnonymousLimit ? 96 : 99;
        } else if (_fiscalDocType == 99) {
          effectiveDocType = cleanFiscalDoc.length == 11 ? 80 : 96;
        } else {
          effectiveDocType = _fiscalDocType;
        }

        if ((effectiveDocType == 96 ||
                effectiveDocType == 80 ||
                effectiveDocType == 86 ||
                _exceedsAnonymousLimit) &&
            cleanFiscalDoc.isEmpty) {
          SnackBarService.error(context,
              'Debe ingresar el número de documento/CUIT para autorizar en ARCA.');
          return;
        }
        fiscalPayload = {
          'voucher_type': _voucherType,
          'doc_type': effectiveDocType,
          'doc_number': effectiveDocType == 99 ? '0' : cleanFiscalDoc,
          'receiver_name': _fiscalReceiverNameCtrl.text.trim().isNotEmpty
              ? _fiscalReceiverNameCtrl.text.trim()
              : (_selectedCustomer?.name ?? 'Consumidor Final'),
          'receiver_address': _fiscalReceiverAddressCtrl.text.trim().isNotEmpty
              ? _fiscalReceiverAddressCtrl.text.trim()
              : (_selectedCustomer?.fiscalAddress ??
                  _selectedCustomer?.deliveryAddress ??
                  ''),
          'receiver_tax_condition': _fiscalTaxCondition,
          // Percepción IIBB en caja (tanto por override manual como por alícuota general en Factura A):
          // se envía explícito para que el backend use exactamente el monto y tasa cobrados.
          if (_customIibbRateOverride != null || _currentIibbAmount > 0) ...{
            'iibb_perception_amount': _currentIibbAmount,
            'iibb_perception_rate':
                _currentIibbAmount > 0 ? (_effectiveIibbRate ?? 0.0) : 0.0,
          },
        };
      }

      posProvider.setPendingFiscalInvoiceData(
        (_isFiscalMode && fiscalPayload != null) ? fiscalPayload : null,
      );

      final explicitSaleIibbRate = _currentIibbAmount > 0
          ? _effectiveIibbRate
          : (_customIibbRateOverride != null ? 0.0 : null);

      // Congelar totales mostrados en el diálogo antes de enviar la venta y abrir Vista Previa:
      // PosProvider ejecuta clearCart() antes de mostrar AppPdfPreviewModal; sin este snapshot,
      // _currentIibbAmount caería a $0 y mostraría un parpadeo rojo en Saldo Pendiente al cerrar.
      _frozenCartTotal = _effectiveCartTotal;
      _frozenIibbAmount = _currentIibbAmount;

      Future<bool> executeCheckoutCall() async {
        if (isPending) {
          return await posProvider.payPendingSale(
            saleId: widget.saleId!,
            saleTotal: _grandTotal,
            totalSurcharge: _totalSurcharge,
            iibbPerceptionAmount:
                _currentIibbAmount > 0 ? _currentIibbAmount : null,
            iibbPerceptionRate: explicitSaleIibbRate,
            payments: paymentsPayload,
            tenderedAmount: _actualTendered,
            changeAmount: _change > 0 ? _change : 0.0,
            shiftId: shiftId,
            localTerminal: localTerminal,
            userName: userName,
            settings: _printReceipt ? settings : null,
            userId: userId,
            customerId: _selectedCustomer?.id ?? _matchedFiscalCustomer?.id,
            showPreview: _showPreview,
            shippingCost: _shippingCostToApply,
            checkDetails: checkDetailsPayload,
          );
        } else {
          return await posProvider.processCheckout(
            shiftId: shiftId,
            totalSurcharge: _totalSurcharge,
            iibbPerceptionAmount:
                _currentIibbAmount > 0 ? _currentIibbAmount : null,
            iibbPerceptionRate: explicitSaleIibbRate,
            payments: paymentsPayload,
            tenderedAmount: _actualTendered,
            changeAmount: _change > 0 ? _change : 0.0,
            printerFormat: localTerminal.printerFormat,
            localTerminal: localTerminal,
            userId: userId,
            customerId: _selectedCustomer?.id ?? _matchedFiscalCustomer?.id,
            userName: userName,
            settings: _printReceipt ? settings : null,
            showPreview: _showPreview,
            requiresDispatch: _requiresDispatch,
            fulfillmentStatus: _fulfillmentStatus,
            checkDetails: checkDetailsPayload,
            deliveryAddress: _deliveryAddressCtrl.text.trim().isEmpty
                ? null
                : _deliveryAddressCtrl.text.trim(),
            clientTransactionId: _clientTransactionId,
          );
        }
      }

      ApiClient? apiClient;
      try {
        apiClient = context.read<ApiClient>();
      } catch (_) {}

      final effectiveAdminPin = creditLimitAdminPin ??
          _getAuthorizedDiscountPinSafe(posProvider) ??
          _getAuthorizedExpiredBatchPinSafe(posProvider);
      if (effectiveAdminPin != null && apiClient != null) {
        success = await apiClient.withAdminPin(
          effectiveAdminPin,
          executeCheckoutCall,
        );
      } else {
        success = await executeCheckoutCall();
      }

      if (!success && mounted) {
        final firstErr = posProvider.errorMessage ?? '';
        if (firstErr.contains('lotes vencidos') ||
            firstErr.contains('PIN de supervisor')) {
          final pinResult = await AdminPinDialog.verifyAndGetPin(
            context,
            action: 'Autorizar venta con lote vencido',
          );
          if (mounted && pinResult != null && pinResult.isNotEmpty) {
            if (pinResult != 'ALREADY_AUTHORIZED') {
              posProvider.setAuthorizedExpiredBatchPin(pinResult);
              if (apiClient != null) {
                success = await apiClient.withAdminPin(
                  pinResult,
                  executeCheckoutCall,
                );
              } else {
                success = await executeCheckoutCall();
              }
            } else {
              success = await executeCheckoutCall();
            }
          }
        }
      }

      if (mounted) {
        if (success) {
          _saleCompleted = true;
          _clearCheckoutDraftSafe(posProvider);

          if (posProvider.printerWarning != null) {
            SnackBarService.warning(context, posProvider.printerWarning!);
          }

          // Quick Win: Refrescar alertas de stock al finalizar la venta
          try {
            context.read<CatalogProvider>().fetchCriticalAlerts();
          } catch (e) {
            debugPrint('Error refreshing stock alerts after sale: $e');
          }

          Navigator.of(context).pop(true);
        } else {
          final errMsg = posProvider.errorMessage ?? '';

          // FN-F3-04: Si la venta fue asentada y luego revertida (ej. rechazo fiscal AFIP o anulación en vista previa),
          // rotamos el UUID de transacción para que el próximo intento cree una venta nueva limpia.
          if (errMsg == 'ANNULLED' ||
              errMsg.contains('ARCA rechazó la factura') ||
              errMsg.contains('AFIP rechazó la factura')) {
            _clientTransactionId = _generateTransactionUuid();
          }

          if (errMsg == 'ANNULLED') {
            Navigator.of(context).pop(false);
            return;
          }

          // ──── Sesión Única: el error viene del ValidateSessionToken middleware ────
          // El dialog se cierra con false para devolver el control a _handleCheckout
          // en pos_screen, que es quien muestra el dialog de seguridad naranja y
          // fuerza el logout + navegación a /login.
          if (errMsg.contains('SESSION_EXPIRED') ||
              errMsg.contains('otro dispositivo')) {
            Navigator.of(context).pop(false);
            return;
          }

          SnackBarService.error(context,
              errMsg.isNotEmpty ? errMsg : 'Error al procesar el pago');
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          if (!_saleCompleted) {
            _frozenCartTotal = null;
            _frozenIibbAmount = null;
          }
        });
      }
    }
  }

  Future<void> _openMercadoPagoQrModal(PaymentLine line) async {
    final double chargeAmount = line.total > 0
        ? line.total
        : (line.amount > 0 ? line.amount : _baseTotal);

    if (chargeAmount <= 0) {
      SnackBarService.warning(
          context, 'El monto a cobrar debe ser mayor a cero');
      return;
    }

    String terminalId = 'caja-1';
    List<CartItem>? cart;
    try {
      final localTerminal =
          Provider.of<LocalTerminalProvider>(context, listen: false);
      if (localTerminal.terminalId.isNotEmpty) {
        terminalId = localTerminal.terminalId;
      }
    } catch (_) {}
    try {
      final posProvider = Provider.of<PosProvider>(context, listen: false);
      cart = posProvider.cart;
    } catch (_) {}

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => MercadoPagoQrDialog(
        amount: chargeAmount,
        terminalId: terminalId,
        cartItems: cart,
        externalReference: line.mpExternalReference,
      ),
    );

    if (result != null &&
        (result['status'] == 'approved' || result['approved'] == true) &&
        mounted) {
      setState(() {
        line.mpPaid = true;
        line.mpPaymentId = result['mp_payment_id']?.toString();
        line.mpOrderId = result['mp_order_id']?.toString();
        line.mpExternalReference = result['external_reference']?.toString();
      });
    }
  }

  Future<void> _sendToPosnetDevice(PaymentLine line) async {
    final double chargeAmount = line.total > 0
        ? line.total
        : (line.amount > 0 ? line.amount : _baseTotal);

    if (chargeAmount <= 0) {
      SnackBarService.warning(
          context, 'El monto a cobrar debe ser mayor a cero');
      return;
    }

    final localTerminal = context.read<LocalTerminalProvider>();
    final terminalDeviceId = localTerminal.mpPointDeviceId.trim();

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PosnetWaitingDialog(
        amount: chargeAmount,
        description: 'Venta POS',
        deviceId: terminalDeviceId.isNotEmpty ? terminalDeviceId : null,
        externalReference: line.mpExternalReference,
      ),
    );

    if (result != null &&
        (result['status'] == 'approved' || result['approved'] == true) &&
        mounted) {
      setState(() {
        line.mpPaid = true;
        line.mpPaymentId = result['mp_payment_id']?.toString();
        line.mpOrderId = result['mp_order_id']?.toString();
        line.mpExternalReference = result['external_reference']?.toString();
      });
    }
  }

  IconData _getIconForMethod(String code) {
    if (code == 'mercadopago_qr') return Icons.qr_code_scanner;
    if (code == 'mercadopago_point') return Icons.point_of_sale;
    if (code == 'cash' || code.contains('efectivo')) {
      return Icons.payments_outlined;
    }
    if (code.contains('debit') || code.contains('debito')) {
      return Icons.credit_card;
    }
    if (code.contains('credit') || code.contains('credito')) {
      return Icons.credit_score;
    }
    if (code.contains('transfer') || code.contains('transferencia')) {
      return Icons.account_balance_outlined;
    }
    if (code.contains('cuenta')) return Icons.book_outlined;
    return Icons.money;
  }

  Widget _buildFiscalInvoicingSection() {
    final settings = context.read<SettingsProvider>().settings;
    if (settings == null || !settings.afipEnabled) {
      return const SizedBox.shrink();
    }
    final issuerCond = (settings.taxCondition ?? '').trim().toLowerCase();
    final isIssuerInscripto = issuerCond.contains('inscripto');
    final isIssuerMonotributo =
        issuerCond.contains('monotributo') || issuerCond.contains('exento');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color:
            _isFiscalMode ? const Color(0xFFF0F4FF) : const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color:
              _isFiscalMode ? const Color(0xFF90CDF4) : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _isFiscalMode ? Icons.verified : Icons.receipt_long,
                    color:
                        _isFiscalMode ? Colors.indigo.shade700 : Colors.black54,
                    size: 18,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'Tipo de Comprobante:',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        letterSpacing: -0.2,
                        color: _isFiscalMode
                            ? Colors.indigo.shade900
                            : Colors.black87,
                      ),
                    ),
                  ),
                ],
              ),
              SegmentedButton<bool>(
                key: const Key('fiscal_mode_segmented_button'),
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF334155),
                  selectedBackgroundColor: _isFiscalMode
                      ? Colors.indigo.shade800
                      : const Color(0xFF334155),
                  selectedForegroundColor: Colors.white,
                  side: BorderSide(
                    color: _isFiscalMode
                        ? Colors.indigo.shade300
                        : const Color(0xFFCBD5E1),
                  ),
                ).copyWith(
                  textStyle: WidgetStateProperty.resolveWith((states) {
                    final isSelected = states.contains(WidgetState.selected);
                    return TextStyle(
                      fontSize: 11,
                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                    );
                  }),
                ),
                segments: const [
                  ButtonSegment<bool>(
                    value: false,
                    label: Text('Ticket Común'),
                  ),
                  ButtonSegment<bool>(
                    value: true,
                    label: Text('Factura Fiscal ARCA'),
                  ),
                ],
                selected: {_isFiscalMode},
                onSelectionChanged: (newSelection) {
                  setState(() {
                    _isFiscalMode = newSelection.first;
                    if (_isFiscalMode) {
                      if (_selectedCustomer != null) {
                        _syncCustomerWithFiscal(_selectedCustomer);
                      } else {
                        _syncFiscalDocTypeWithAmount();
                      }
                    }
                    _syncPaymentsWithGrandTotal();
                  });
                },
              ),
            ],
          ),
          if (_isFiscalMode) ...[
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 12),
            if (_exceedsAnonymousLimit &&
                _voucherType != 1 &&
                !_hasValidRecipientDoc) ...[
              Container(
                key: const Key('fiscal_anonymous_limit_banner'),
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amber.shade300),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline,
                        color: Colors.amber.shade900, size: 17),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Supera el tope anónimo (\$${_cfAnonymousLimit.toCurrency()}). '
                        'ARCA exige identificar al comprador con DNI o CUIT.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.amber.shade900,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                const Text(
                  'Comprobante:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                SegmentedButton<int>(
                  key: const Key('voucher_type_segmented_button'),
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF334155),
                    selectedBackgroundColor: Colors.indigo.shade800,
                    selectedForegroundColor: Colors.white,
                    disabledBackgroundColor: const Color(0xFFF1F5F9),
                    disabledForegroundColor: const Color(0xFF94A3B8),
                    side: BorderSide(color: Colors.indigo.shade300),
                  ).copyWith(
                    textStyle: WidgetStateProperty.resolveWith((states) {
                      final isSelected = states.contains(WidgetState.selected);
                      return TextStyle(
                        fontSize: 11,
                        fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                      );
                    }),
                  ),
                  segments: [
                    ButtonSegment<int>(
                      value: 1,
                      enabled: !isIssuerMonotributo,
                      label: const Text('Factura A'),
                    ),
                    ButtonSegment<int>(
                      value: 6,
                      enabled: !isIssuerMonotributo,
                      label: const Text('Factura B'),
                    ),
                    ButtonSegment<int>(
                      value: 11,
                      enabled: !isIssuerInscripto,
                      label: const Text('Factura C'),
                    ),
                  ],
                  selected: {_voucherType},
                  onSelectionChanged: (newVal) {
                    _onVoucherTypeChanged(newVal.first);
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: Text(
                    _selectedCustomer != null
                        ? 'Cliente: ${_selectedCustomer!.name}'
                        : (_matchedFiscalCustomer != null
                            ? '✓ Cliente registrado: ${_matchedFiscalCustomer!.name}'
                            : (_remoteMatchedName != null
                                ? (_remoteMatchedSource == 'arca_padron'
                                    ? '✓ Padrón ARCA: $_remoteMatchedName'
                                    : '✓ Cliente detectado: $_remoteMatchedName')
                                : 'Cliente no seleccionado (Consumidor Final)')),
                    key: const Key('fiscal_customer_status_label'),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: (_selectedCustomer != null ||
                              _matchedFiscalCustomer != null ||
                              _remoteMatchedName != null)
                          ? Colors.indigo.shade800
                          : Colors.grey.shade700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton.icon(
                      key: const Key('select_customer_fiscal_btn'),
                      icon: const Icon(Icons.person_search, size: 16),
                      label: Text(_selectedCustomer == null
                          ? 'Buscar Cliente'
                          : 'Cambiar'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                      ),
                      onPressed: _openCustomerPicker,
                    ),
                    if (_selectedCustomer != null) ...[
                      TextButton.icon(
                        icon: Icon(Icons.edit_outlined,
                            size: 16, color: Colors.indigo.shade700),
                        label: Text('Editar',
                            style: TextStyle(color: Colors.indigo.shade700)),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                        ),
                        onPressed: () => _editCustomer(_selectedCustomer!),
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.person_remove,
                            size: 16, color: Colors.red),
                        label: const Text('Quitar',
                            style: TextStyle(color: Colors.red)),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                        ),
                        onPressed: () {
                          setState(() {
                            _selectedCustomer = null;
                            _matchedFiscalCustomer = null;
                            _customIibbRateOverride = null;
                            _autoMatchedCustomerByDoc = false;
                            _fiscalDocType = _voucherType == 1
                                ? 80
                                : (_exceedsAnonymousLimit ? 96 : 99);
                            _fiscalDocNumberCtrl.clear();
                            _fiscalReceiverNameCtrl.clear();
                            _fiscalTaxCondition = _voucherType == 1
                                ? 'responsable_inscripto'
                                : 'consumidor_final';
                            _fiscalReceiverAddressCtrl.clear();
                            _deliveryAddressCtrl.clear();
                            _syncPaymentsWithGrandTotal();
                          });
                          context.read<PosProvider>().selectCustomer(null);
                        },
                      ),
                    ],
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) {
                final isNarrow = constraints.maxWidth < 360;
                final effectiveDocType =
                    (_exceedsAnonymousLimit && _fiscalDocType == 99)
                        ? 96
                        : _fiscalDocType;
                final docTypeItems = <DropdownMenuItem<int>>[
                  const DropdownMenuItem(
                      value: 80,
                      child:
                          Text('CUIT (80)', style: TextStyle(fontSize: 12))),
                  const DropdownMenuItem(
                      value: 86,
                      child:
                          Text('CUIL (86)', style: TextStyle(fontSize: 12))),
                  const DropdownMenuItem(
                      value: 96,
                      child:
                          Text('DNI (96)', style: TextStyle(fontSize: 12))),
                  if (!_exceedsAnonymousLimit)
                    const DropdownMenuItem(
                        value: 99,
                        child:
                            Text('S/D (99)', style: TextStyle(fontSize: 12))),
                ];
                if (isNarrow) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonFormField<int>(
                        key: ValueKey('fiscal_doc_type_narrow_$effectiveDocType'),
                        initialValue: effectiveDocType,
                        isExpanded: true,
                        isDense: true,
                        decoration: InputDecoration(
                          labelText: 'Tipo Doc',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 10),
                        ),
                        items: docTypeItems,
                        onChanged: _voucherType == 1
                            ? null
                            : (val) {
                                if (val != null) {
                                  setState(() {
                                    _fiscalDocType = val;
                                    if (val == 99) {
                                      _fiscalDocNumberCtrl.clear();
                                      _fiscalTaxCondition = 'consumidor_final';
                                    }
                                    _syncPaymentsWithGrandTotal();
                                  });
                                }
                              },
                      ),
                      const SizedBox(height: 8),
                      TextFormField(
                        key: const Key('fiscal_doc_number_field'),
                        controller: _fiscalDocNumberCtrl,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(11),
                        ],
                        decoration: InputDecoration(
                          labelText: 'N° Documento',
                          hintText: effectiveDocType == 80
                              ? '20-12345678-9'
                              : 'DNI / CUIT',
                          isDense: true,
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10),
                          suffixIcon: _buildDocValidationIcon(),
                        ),
                        onChanged: _onFiscalDocNumberChanged,
                      ),
                      _buildDocValidationFeedback(),
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 140,
                      child: DropdownButtonFormField<int>(
                        key: ValueKey('fiscal_doc_type_wide_$effectiveDocType'),
                        initialValue: effectiveDocType,
                        isExpanded: true,
                        isDense: true,
                        decoration: InputDecoration(
                          labelText: 'Tipo Doc',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 10),
                        ),
                        items: docTypeItems,
                        onChanged: _voucherType == 1
                            ? null
                            : (val) {
                                if (val != null) {
                                  setState(() {
                                    _fiscalDocType = val;
                                    if (val == 99) {
                                      _fiscalDocNumberCtrl.clear();
                                      _fiscalTaxCondition = 'consumidor_final';
                                    }
                                    _syncPaymentsWithGrandTotal();
                                  });
                                }
                              },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextFormField(
                            key: const Key('fiscal_doc_number_field'),
                            controller: _fiscalDocNumberCtrl,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(11),
                            ],
                            decoration: InputDecoration(
                              labelText: 'N° Documento',
                              hintText: effectiveDocType == 80
                                  ? '20-12345678-9'
                                  : 'DNI / CUIT',
                              isDense: true,
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8)),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 10),
                              suffixIcon: _buildDocValidationIcon(),
                            ),
                            onChanged: _onFiscalDocNumberChanged,
                          ),
                          _buildDocValidationFeedback(),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 8),
            TextFormField(
              key: const Key('fiscal_receiver_name_field'),
              controller: _fiscalReceiverNameCtrl,
              decoration: InputDecoration(
                labelText: 'Razón Social / Nombre Receptor',
                hintText: _voucherType == 1
                    ? 'Requerido para Factura A'
                    : 'Consumidor Final',
                isDense: true,
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              ),
              onChanged: (_) => setState(() {
                _autoMatchedCustomerByDoc = false;
              }),
            ),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) {
                final isNarrow = constraints.maxWidth < 400;
                if (isNarrow) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonFormField<String>(
                        key: ValueKey(
                            'fiscal_tax_condition_narrow_$_fiscalTaxCondition'),
                        initialValue: _fiscalTaxCondition,
                        isExpanded: true,
                        isDense: true,
                        decoration: InputDecoration(
                          labelText: 'Condición IVA',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 10),
                        ),
                        items: _voucherType == 1
                            ? const [
                                DropdownMenuItem(
                                    value: 'responsable_inscripto',
                                    child: Text('Resp. Inscripto',
                                        style: TextStyle(fontSize: 12))),
                                DropdownMenuItem(
                                    value: 'monotributo',
                                    child: Text('Monotributo',
                                        style: TextStyle(fontSize: 12))),
                              ]
                            : _voucherType == 6
                                ? const [
                                    DropdownMenuItem(
                                        value: 'consumidor_final',
                                        child: Text('Consumidor Final',
                                            style: TextStyle(fontSize: 12))),
                                    DropdownMenuItem(
                                        value: 'exento',
                                        child: Text('Exento',
                                            style: TextStyle(fontSize: 12))),
                                  ]
                                : const [
                                    DropdownMenuItem(
                                        value: 'consumidor_final',
                                        child: Text('Consumidor Final',
                                            style: TextStyle(fontSize: 12))),
                                    DropdownMenuItem(
                                        value: 'responsable_inscripto',
                                        child: Text('Resp. Inscripto',
                                            style: TextStyle(fontSize: 12))),
                                    DropdownMenuItem(
                                        value: 'monotributo',
                                        child: Text('Monotributo',
                                            style: TextStyle(fontSize: 12))),
                                    DropdownMenuItem(
                                        value: 'exento',
                                        child: Text('Exento',
                                            style: TextStyle(fontSize: 12))),
                                  ],
                        onChanged: (val) {
                          if (val != null) {
                            setState(() {
                              _fiscalTaxCondition = val;
                              if (val != 'consumidor_final') {
                                _fiscalDocType = 80;
                              }
                              _syncPaymentsWithGrandTotal();
                            });
                          }
                        },
                      ),
                      const SizedBox(height: 8),
                      TextFormField(
                        key: const Key('fiscal_receiver_address_field'),
                        controller: _fiscalReceiverAddressCtrl,
                        decoration: InputDecoration(
                          labelText: 'Domicilio Fiscal (Opcional)',
                          isDense: true,
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10),
                        ),
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: DropdownButtonFormField<String>(
                        key: ValueKey(
                            'fiscal_tax_condition_wide_$_fiscalTaxCondition'),
                        initialValue: _fiscalTaxCondition,
                        isExpanded: true,
                        isDense: true,
                        decoration: InputDecoration(
                          labelText: 'Condición IVA',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 10),
                        ),
                        items: _voucherType == 1
                            ? const [
                                DropdownMenuItem(
                                    value: 'responsable_inscripto',
                                    child: Text('Resp. Inscripto',
                                        style: TextStyle(fontSize: 12))),
                                DropdownMenuItem(
                                    value: 'monotributo',
                                    child: Text('Monotributo',
                                        style: TextStyle(fontSize: 12))),
                              ]
                            : _voucherType == 6
                                ? const [
                                    DropdownMenuItem(
                                        value: 'consumidor_final',
                                        child: Text('Consumidor Final',
                                            style: TextStyle(fontSize: 12))),
                                    DropdownMenuItem(
                                        value: 'exento',
                                        child: Text('Exento',
                                            style: TextStyle(fontSize: 12))),
                                  ]
                                : const [
                                    DropdownMenuItem(
                                        value: 'consumidor_final',
                                        child: Text('Consumidor Final',
                                            style: TextStyle(fontSize: 12))),
                                    DropdownMenuItem(
                                        value: 'responsable_inscripto',
                                        child: Text('Resp. Inscripto',
                                            style: TextStyle(fontSize: 12))),
                                    DropdownMenuItem(
                                        value: 'monotributo',
                                        child: Text('Monotributo',
                                            style: TextStyle(fontSize: 12))),
                                    DropdownMenuItem(
                                        value: 'exento',
                                        child: Text('Exento',
                                            style: TextStyle(fontSize: 12))),
                                  ],
                        onChanged: (val) {
                          if (val != null) {
                            setState(() {
                              _fiscalTaxCondition = val;
                              if (val != 'consumidor_final') {
                                _fiscalDocType = 80;
                              }
                              _syncPaymentsWithGrandTotal();
                            });
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 3,
                      child: TextFormField(
                        key: const Key('fiscal_receiver_address_field'),
                        controller: _fiscalReceiverAddressCtrl,
                        decoration: InputDecoration(
                          labelText: 'Domicilio Fiscal (Opcional)',
                          isDense: true,
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            _buildIibbPerceptionSelectorBar(),
          ],
        ],
      ),
    );
  }

  Widget? _buildDocValidationIcon() {
    final text = _fiscalDocNumberCtrl.text.trim();
    if (text.isEmpty) return null;

    if (_isLookingUpPadron) {
      return const Padding(
        padding: EdgeInsets.all(10.0),
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    if (_fiscalDocType == 80 || _fiscalDocType == 86) {
      final isValid = AfipModulo11.isValid(text);
      return Icon(
        isValid ? Icons.check_circle : Icons.error_outline,
        color: isValid ? Colors.green : Colors.red,
        size: 20,
      );
    } else if (_fiscalDocType == 96) {
      final isValid = AfipModulo11.validateDni(text);
      return Icon(
        isValid ? Icons.check_circle : Icons.error_outline,
        color: isValid ? Colors.green : Colors.red,
        size: 20,
      );
    }
    return null;
  }

  Widget _buildDocValidationFeedback() {
    final text = _fiscalDocNumberCtrl.text.trim();
    final digits = text.replaceAll(RegExp(r'\D'), '');
    final List<Widget> feedbackItems = [];

    if (_fiscalDocType == 80 || _fiscalDocType == 86) {
      if (text.isEmpty) {
        if (_voucherType == 1) {
          feedbackItems.add(
            const Padding(
              padding: EdgeInsets.only(top: 4, left: 4),
              child: Text(
                'Factura A requiere CUIT obligatorio',
                style: TextStyle(color: Colors.red, fontSize: 11),
              ),
            ),
          );
        }
      } else {
        final isValid = AfipModulo11.isValid(text);
        if (!isValid) {
          feedbackItems.add(
            const Padding(
              padding: EdgeInsets.only(top: 4, left: 4),
              child: Text(
                'CUIT/CUIL inválido (falla Módulo 11)',
                key: Key('cuit_invalid_feedback'),
                style: TextStyle(color: Colors.red, fontSize: 11),
              ),
            ),
          );
        } else {
          feedbackItems.add(
            const Padding(
              padding: EdgeInsets.only(top: 4, left: 4),
              child: Text(
                'CUIT/CUIL válido (Módulo 11 OK)',
                key: Key('cuit_valid_feedback'),
                style: TextStyle(color: Colors.green, fontSize: 11),
              ),
            ),
          );
        }
      }
    } else if (_fiscalDocType == 96) {
      if (text.isEmpty && _exceedsAnonymousLimit) {
        feedbackItems.add(
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 4),
            child: Text(
              'Ingrese DNI o CUIT (obligatorio desde \$${_cfAnonymousLimit.toCurrency()})',
              style: TextStyle(
                  color: Colors.amber.shade900,
                  fontSize: 11,
                  fontWeight: FontWeight.w600),
            ),
          ),
        );
      } else if (text.isNotEmpty && !AfipModulo11.validateDni(text)) {
        feedbackItems.add(
          const Padding(
            padding: EdgeInsets.only(top: 4, left: 4),
            child: Text(
              'El DNI debe tener 7 u 8 dígitos',
              style: TextStyle(color: Colors.red, fontSize: 11),
            ),
          ),
        );
      }
    }

    if (_isLookingUpPadron) {
      feedbackItems.add(
        Padding(
          padding: const EdgeInsets.only(top: 4, left: 4),
          child: Text(
            'Consultando Padrón ARCA...',
            style: TextStyle(
              color: Colors.indigo.shade700,
              fontSize: 11,
              fontStyle: FontStyle.italic,
            ),
          ),
        ),
      );
    } else if (_lastPadronNotFoundDoc != null &&
        _lastPadronNotFoundDoc == digits &&
        _matchedFiscalCustomer == null &&
        _remoteMatchedName == null) {
      feedbackItems.add(
        Padding(
          padding: const EdgeInsets.only(top: 4, left: 4),
          child: Text(
            'Sin datos en Padrón ARCA (en Homologación solo figuran CUITs de prueba; en Producción consulta DNI reales).',
            style: TextStyle(
              color: Colors.blueGrey.shade600,
              fontSize: 10.5,
            ),
          ),
        ),
      );
    }

    if (feedbackItems.isEmpty) return const SizedBox.shrink();
    if (feedbackItems.length == 1) return feedbackItems.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: feedbackItems,
    );
  }

  Widget _buildPaymentMethodDropdown(
    int idx,
    PaymentLine line,
    PosProvider provider,
    BusinessSettings? settings,
  ) {
    // Ordenar métodos de pago según prioridad comercial (1..8)
    final sortedMethods = List<PaymentMethod>.from(provider.paymentMethods);
    sortedMethods.sort((a, b) {
      final aOrder = _getMethodOrderNumber(a.code);
      final bOrder = _getMethodOrderNumber(b.code);
      if (aOrder != bOrder) return aOrder.compareTo(bOrder);
      return a.name.compareTo(b.name);
    });

    return DropdownButtonFormField<PaymentMethod>(
      key: ValueKey('dd_${idx}_${line.method?.id}'),
      isExpanded: true,
      icon: Icon(Icons.arrow_drop_down_rounded, color: Colors.blue.shade700),
      decoration: InputDecoration(
        labelText: 'Método',
        labelStyle: TextStyle(color: Colors.blue.shade700),
        filled: true,
        fillColor: Colors.blue.shade50,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: Colors.blue.shade200),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: Colors.blue.shade200),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: Colors.blue.shade500, width: 2),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      ),
      initialValue: sortedMethods.contains(line.method) ? line.method : null,
      items: sortedMethods.map((m) {
        final bool isCuentaCorriente = m.code == 'cuenta_corriente';
        final bool isCheque = m.code == 'cheque';
        final bool isLocked =
            (isCuentaCorriente && settings?.features.currentAccounts != true) ||
                (isCheque && settings?.features.checks != true);
        final String? badge = _getShortcutBadge(m);
        final screenWidth = MediaQuery.of(context).size.width;
        // FE-CRASH-01: En pantallas angostas (<900px) omitir atajos; en móviles (<600px) compactar íconos para evitar RenderFlex overflow
        final bool showBadge = screenWidth >= 900;
        final bool showLeadingIcon = screenWidth >= 600;
        final bool showLock = isLocked && screenWidth >= 600;

        return DropdownMenuItem<PaymentMethod>(
          value: m,
          enabled: true,
          child: Row(
            children: [
              if (showLeadingIcon) ...[
                Icon(
                  _getIconForMethod(m.code),
                  color: Colors.blue.shade700,
                  size: 18,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  m.name,
                  style: TextStyle(
                    color: Colors.blue.shade900,
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (showBadge && badge != null) ...[
                const SizedBox(width: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade100,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: Colors.blue.shade300, width: 0.5),
                    ),
                    child: Text(
                      badge,
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.blue.shade900,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
              if (showLock) ...[
                const SizedBox(width: 4),
                Tooltip(
                  message: 'Función Pro — Hacé clic para conocer más',
                  child: Icon(
                    Icons.workspace_premium,
                    size: 15,
                    color: Colors.orange.shade400,
                  ),
                ),
              ],
            ],
          ),
        );
      }).toList(),
      onChanged: line.mpPaid
          ? null
          : (val) {
              if (val == null) return;

              final bool isCuentaCorrienteSel = val.code == 'cuenta_corriente';
              final bool isChequeSel = val.code == 'cheque';
              final bool isLockedSel = (isCuentaCorrienteSel &&
                      settings?.features.currentAccounts != true) ||
                  (isChequeSel && settings?.features.checks != true);

              if (isLockedSel) {
                _showProUpsellDialog(val.name);

                final prev = (idx < _previousValidMethods.length)
                    ? _previousValidMethods[idx]
                    : line.method;

                setState(() => line.updateMethod(
                      val,
                      defaultCardSurcharge: settings?.globalCardPercentage,
                      disableSurcharge: _isCartAlreadySurcharged,
                    ));

                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    setState(() => line.updateMethod(
                          prev,
                          defaultCardSurcharge: settings?.globalCardPercentage,
                          disableSurcharge: _isCartAlreadySurcharged,
                        ));
                  }
                });
                return;
              }
              setState(() {
                if (idx < _previousValidMethods.length) {
                  _previousValidMethods[idx] = val;
                }
                line.updateMethod(
                  val,
                  defaultCardSurcharge: settings?.globalCardPercentage,
                  disableSurcharge: _isCartAlreadySurcharged,
                );
              });
              _syncCashField(autoFocus: val.isCash, forceExact: true);
            },
    );
  }

  Widget _buildAmountFormField(PaymentLine line) {
    return TextFormField(
      controller: line.controller,
      focusNode: line.amountFocus,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: TextInputAction.done,
      readOnly: line.mpPaid,
      canRequestFocus: !line.mpPaid,
      onTap: () {
        if (!line.mpPaid && line.controller.text.isNotEmpty) {
          line.controller.selection = TextSelection(
            baseOffset: 0,
            extentOffset: line.controller.text.length,
          );
        }
      },
      onFieldSubmitted: (_) {
        final provider = context.read<PosProvider>();
        if (_canSubmit && !_isSubmitting && !provider.isLoading) {
          _processCheckout();
        }
      },
      inputFormatters: [
        ArsThousandsInputFormatter(),
      ],
      decoration: InputDecoration(
        labelText: 'Monto a Cubrir',
        prefixText: '\$ ',
        filled: line.mpPaid,
        fillColor: line.mpPaid ? Colors.grey.shade100 : null,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  Widget _buildPercentageFormField(PaymentLine line, PosProvider provider) {
    final bool isLocked = _isCartAlreadySurcharged || line.mpPaid;
    return SizedBox(
      width: 76,
      child: Focus(
        focusNode: line.percentageFocus,
        canRequestFocus: !isLocked,
        descendantsAreFocusable: !isLocked,
        onFocusChange: (hasFocus) {
          if (isLocked) return;
          if (!hasFocus && line.method != null) {
            final text = line.percentageController.text.trim().replaceAll(',', '.');
            if (text.isEmpty) {
              line.percentageController.text = line.method!.surchargeValue.toStringAsFixed(1);
              return;
            }
            final newPct = double.tryParse(text) ?? 0.0;
            if (newPct < 0) {
              line.percentageController.text = '0.0';
              return;
            }
            if (newPct != line.method!.surchargeValue) {
              provider.updatePaymentMethodSurcharge(line.method!.id, newPct);
            }
          }
        },
        child: TextFormField(
          controller: line.percentageController,
          readOnly: isLocked,
          canRequestFocus: !isLocked,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) {
            if (_canSubmit && !_isSubmitting && !provider.isLoading) {
              _processCheckout();
            }
          },
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'^\d*[\.,]?\d*')),
          ],
          decoration: InputDecoration(
            labelText: '% Int.',
            labelStyle: TextStyle(fontSize: 12, color: Colors.orange.shade700),
            filled: isLocked,
            fillColor: isLocked ? Colors.grey.shade100 : null,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          ),
          textAlign: TextAlign.center,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget _buildExtraBadge(PaymentLine line) {
    return Container(
      width: 104,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.orange.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          const Text('Extra',
              style: TextStyle(fontSize: 10, color: Colors.orange)),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              '\$${line.surcharge.toCurrency()}',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: Colors.orange.shade800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTransferFields(PaymentLine line, BusinessSettings? settings) {
    final configuredAccounts = settings?.bankTransferAccounts ?? const [];
    final currentAlias = line.transferAliasController.text.trim();

    // Si hay cuentas configuradas y aún no se eligió ninguna, preseleccionar la primera
    if (currentAlias.isEmpty && configuredAccounts.isNotEmpty) {
      final firstAlias = configuredAccounts.first['alias']?.toString().trim() ??
          configuredAccounts.first['name']?.toString().trim() ??
          '';
      if (firstAlias.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && line.transferAliasController.text.trim().isEmpty) {
            setState(() {
              line.transferAliasController.text = firstAlias;
            });
          }
        });
      }
    }

    return Container(
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: Colors.teal.shade50.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.teal.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.account_balance_rounded,
                  size: 16, color: Colors.teal.shade800),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Datos de Transferencia / Alias Destino',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12.5,
                    color: Colors.teal.shade900,
                  ),
                ),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                ),
                icon: Icon(Icons.add_circle_outline,
                    size: 15, color: Colors.teal.shade800),
                label: Text(
                  'Guardar Alias frecuente',
                  style: TextStyle(fontSize: 11, color: Colors.teal.shade800),
                ),
                onPressed: () async {
                  final aliasText = line.transferAliasController.text.trim();
                  if (aliasText.isEmpty) {
                    SnackBarService.warning(
                      context,
                      'Escribe primero el Alias o Cuenta en el campo inferior para guardarlo como frecuente.',
                    );
                    return;
                  }
                  final settingsProv = context.read<SettingsProvider>();
                  final currentSettings = settingsProv.settings;
                  if (currentSettings == null) return;
                  final existing = List<Map<String, dynamic>>.from(
                    currentSettings.bankTransferAccounts,
                  );
                  final alreadyExists = existing.any(
                    (a) =>
                        (a['alias']?.toString().toLowerCase() ?? '') ==
                        aliasText.toLowerCase(),
                  );
                  if (alreadyExists) {
                    SnackBarService.info(
                      context,
                      'El alias "$aliasText" ya está en tus cuentas frecuentes.',
                    );
                    return;
                  }
                  existing.add({'alias': aliasText, 'label': aliasText});
                  await settingsProv.saveSettings({
                    'bank_transfer_accounts': existing,
                  });
                  if (mounted) {
                    setState(() {});
                    SnackBarService.success(
                      context,
                      'Alias "$aliasText" guardado para selección rápida.',
                    );
                  }
                },
              ),
            ],
          ),
          if (configuredAccounts.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: configuredAccounts.map((acc) {
                final alias = acc['alias']?.toString().trim() ??
                    acc['name']?.toString().trim() ??
                    '';
                final label = acc['label']?.toString().trim() ?? alias;
                if (alias.isEmpty) return const SizedBox.shrink();
                final isSelected =
                    currentAlias.toLowerCase() == alias.toLowerCase();
                return InputChip(
                  label: Text(
                    label == alias ? alias : '$label ($alias)',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight:
                          isSelected ? FontWeight.bold : FontWeight.normal,
                      color: isSelected
                          ? Colors.teal.shade900
                          : Colors.blueGrey.shade800,
                    ),
                  ),
                  selected: isSelected,
                  selectedColor: Colors.teal.shade100,
                  backgroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    setState(() {
                      line.transferAliasController.text = alias;
                    });
                  },
                  onDeleted: () async {
                    final settingsProv = context.read<SettingsProvider>();
                    final currentSettings = settingsProv.settings;
                    if (currentSettings == null) return;
                    final updated = currentSettings.bankTransferAccounts
                        .where((a) =>
                            (a['alias']?.toString().toLowerCase() ?? '') !=
                            alias.toLowerCase())
                        .toList();
                    await settingsProv.saveSettings({
                      'bank_transfer_accounts': updated,
                    });
                    if (mounted) setState(() {});
                  },
                  deleteButtonTooltipMessage: 'Quitar de frecuentes',
                );
              }).toList(),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: line.transferAliasController,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Alias / Cuenta Destino (Ej: MP, Banco Galicia)',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    filled: true,
                    fillColor: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: line.transferSenderController,
                  decoration: InputDecoration(
                    labelText: 'Emisor / N° Operación (Opcional)',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    filled: true,
                    fillColor: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRemoveButton(int idx) {
    final line = _lines[idx];
    return IconButton(
      tooltip: line.mpPaid
          ? 'No se puede quitar un pago ya acreditado'
          : 'Quitar método de pago',
      icon: const Icon(Icons.remove_circle_outline, color: Colors.red),
      onPressed: line.mpPaid ? null : () => _removeLine(idx),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<PosProvider>();
    final settings = context.watch<SettingsProvider>().settings;
    final isPending = widget.saleId != null;

    final isShortScreen = MediaQuery.of(context).size.height < 640;

    if (provider.paymentMethods.isEmpty) {
      return AppModalShell(
        title: isPending ? 'Cobrar Orden #${widget.saleId}' : 'Desglose de Pago',
        subtitle: 'Inicializando medios de pago',
        icon: isPending
            ? Icons.receipt_long_outlined
            : Icons.point_of_sale_rounded,
        accent: AppModalAccent.emerald,
        compact: true,
        maxWidth: 400,
        showCloseButton: false,
        bodyPadding: const EdgeInsets.all(24),
        body: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Cargando métodos de pago...'),
          ],
        ),
        footerActions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cerrar'),
          ),
          ElevatedButton.icon(
            onPressed: () async {
              await provider.loadPaymentMethods();
              if (mounted &&
                  provider.paymentMethods.isNotEmpty &&
                  _lines.isEmpty) {
                setState(() => _initFirstLine());
              }
            },
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Reintentar'),
          ),
        ],
      );
    }

    if (_lines.isEmpty && provider.paymentMethods.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _lines.isEmpty && provider.paymentMethods.isNotEmpty) {
          setState(() => _initFirstLine());
        }
      });
    }

    return PopScope(
      canPop: !_isSubmitting && !provider.isLoading && !_lines.any((l) => l.mpPaid),
      child: Focus(
        focusNode: _dialogFocusNode,
        autofocus: true,
        onKeyEvent: (node, event) => _handleHardwareKey(event)
            ? KeyEventResult.handled
            : KeyEventResult.ignored,
        child: Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            clipBehavior: Clip.antiAlias,
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () {
                final primary = FocusManager.instance.primaryFocus;
                if (primary == null ||
                    primary.context?.findAncestorWidgetOfExactType<EditableText>() ==
                        null) {
                  _dialogFocusNode.requestFocus();
                }
              },
              child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960, maxHeight: 800),
              child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
              // ──── Cabecera unificada Dark Navy
              AppModalHeader(
                title: isPending
                    ? 'Cobrar Orden #${widget.saleId}'
                    : 'Desglose de Pago',
                subtitle: isShortScreen
                    ? null
                    : (isPending
                        ? 'Confirmar cobro de orden pendiente'
                        : 'F2 pago exacto · F4 mixto · F6 cliente · Enter confirmar'),
                icon: isPending
                    ? Icons.receipt_long_outlined
                    : Icons.point_of_sale_rounded,
                accent: AppModalAccent.emerald,
                compact: isShortScreen,
                showCloseButton: !(_isSubmitting ||
                    provider.isLoading ||
                    _lines.any((l) => l.mpPaid)),
                onClose: () {
                  _saveDraftToProvider();
                  Navigator.pop(context);
                },
              ),

              Flexible(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    isShortScreen ? 10 : 14,
                    20,
                    isShortScreen ? 8 : 12,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                    Expanded(
                      flex: 5,
                      child: SingleChildScrollView(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    vertical: 20, horizontal: 16),
                                decoration: BoxDecoration(
                                  color: Colors.blue.shade50,
                                  borderRadius: BorderRadius.circular(12),
                                  border:
                                      Border.all(color: Colors.blue.shade200),
                                ),
                                // Mostrar el desglose completo SOLO si hay recargos,
                                // si no, mostrar solo el total para evitar confusión con "$0.00 Recargo"
                                child: (_totalSurcharge > 0 ||
                                        _currentIibbAmount > 0)
                                    ? FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceAround,
                                          children: [
                                            Column(
                                              children: [
                                                const Text('Subtotal',
                                                    style: TextStyle(
                                                        fontSize: 14,
                                                        color: Colors.black54)),
                                                Text(
                                                    '\$${_effectiveCartTotal.toCurrency()}',
                                                    style: const TextStyle(
                                                        fontSize: 24,
                                                        fontWeight:
                                                            FontWeight.bold)),
                                              ],
                                            ),
                                            if (_currentIibbAmount > 0) ...[
                                              const Text('+',
                                                  style: TextStyle(
                                                      fontSize: 24,
                                                      color: Colors.black26)),
                                              Column(
                                                children: [
                                                  const Text('Perc. IIBB',
                                                      style: TextStyle(
                                                          fontSize: 14,
                                                          color: Colors.black54,
                                                          fontWeight:
                                                              FontWeight.bold)),
                                                  Text(
                                                      '\$${_currentIibbAmount.toCurrency()}',
                                                      style: const TextStyle(
                                                          fontSize: 24,
                                                          fontWeight:
                                                              FontWeight.bold,
                                                          color:
                                                              Colors.black87)),
                                                ],
                                              ),
                                            ],
                                            if (_totalSurcharge > 0) ...[
                                              const Text('+',
                                                  style: TextStyle(
                                                      fontSize: 24,
                                                      color: Colors.black26)),
                                              Column(
                                                children: [
                                                  Text('Recargos',
                                                      style: TextStyle(
                                                          fontSize: 14,
                                                          color: Colors
                                                              .orange.shade700,
                                                          fontWeight:
                                                              FontWeight.bold)),
                                                  Text(
                                                      '\$${_totalSurcharge.toCurrency()}',
                                                      style: TextStyle(
                                                          fontSize: 24,
                                                          fontWeight:
                                                              FontWeight.bold,
                                                          color: Colors.orange
                                                              .shade700)),
                                                ],
                                              ),
                                            ],
                                            const Text('=',
                                                style: TextStyle(
                                                    fontSize: 24,
                                                    color: Colors.black26)),
                                            Column(
                                              children: [
                                                const Text('Gran Total',
                                                    style: TextStyle(
                                                        fontSize: 14,
                                                        color: Colors.black54,
                                                        fontWeight:
                                                            FontWeight.bold)),
                                                Text(
                                                    '\$${_grandTotal.toCurrency()}',
                                                    style: TextStyle(
                                                        fontSize: 28,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: Colors
                                                            .blue.shade800)),
                                              ],
                                            ),
                                          ],
                                        ),
                                      )
                                    : Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Flexible(
                                            child: Column(
                                              children: [
                                                const Text('Total a Cobrar',
                                                    style: TextStyle(
                                                        fontSize: 14,
                                                        color: Colors.black54,
                                                        fontWeight:
                                                            FontWeight.bold)),
                                                FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  child: Text(
                                                      '\$${_grandTotal.toCurrency()}',
                                                      style: TextStyle(
                                                          fontSize: 32,
                                                          fontWeight:
                                                              FontWeight.bold,
                                                          color: Colors
                                                              .blue.shade800)),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                              ),

                              if (widget.saleId == null &&
                                  context.read<PosProvider>().cart.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: Align(
                                    alignment: Alignment.center,
                                    child: ActionChip(
                                      avatar: const Text('🎯',
                                          style: TextStyle(fontSize: 13)),
                                      label: const Text(
                                        'Pactar / Redondear Mercadería',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF1E40AF),
                                        ),
                                      ),
                                      backgroundColor: const Color(0xFFEFF6FF),
                                      side: const BorderSide(
                                          color: Color(0xFFBFDBFE)),
                                      visualDensity: VisualDensity.compact,
                                      onPressed: _lines.any((l) => l.mpPaid)
                                          ? null
                                          : _openAgreedTotalRoundingDialog,
                                    ),
                                  ),
                                ),

                              SizedBox(
                                  height:
                                      _shouldShowCardTierHybridBanner ? 14 : 24),

                              if (_shouldShowCardTierHybridBanner)
                                _buildCardTierHybridBanner(provider),

                              // ──── Líneas de Pago
                              Column(
                                children: _lines.asMap().entries.map((entry) {
                                  int idx = entry.key;
                                  PaymentLine line = entry.value;

                                  final bool isMultiRow = line.method != null &&
                                      !line.method!.isCash;

                                  return Padding(
                                    padding:
                                        const EdgeInsets.only(bottom: 12.0),
                                    child: Column(
                                      children: [
                                        if (!isMultiRow)
                                          // Modo compacto inteligente para Efectivo (1 sola fila horizontal)
                                          Row(
                                            children: [
                                              Expanded(
                                                flex: 5,
                                                child:
                                                    _buildPaymentMethodDropdown(
                                                        idx,
                                                        line,
                                                        provider,
                                                        settings),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                flex: 5,
                                                child:
                                                    _buildAmountFormField(line),
                                              ),
                                              if (_lines.length > 1) ...[
                                                const SizedBox(width: 4),
                                                _buildRemoveButton(idx),
                                              ],
                                            ],
                                          )
                                        else ...[
                                          // Modo detallado para Métodos con recargo/interés (Cuenta Corriente, Tarjetas, etc.)
                                          // Fila 1: Selector a ancho completo + botón quitar
                                          Row(
                                            children: [
                                              Expanded(
                                                child:
                                                    _buildPaymentMethodDropdown(
                                                        idx,
                                                        line,
                                                        provider,
                                                        settings),
                                              ),
                                              if (_lines.length > 1) ...[
                                                const SizedBox(width: 4),
                                                _buildRemoveButton(idx),
                                              ],
                                            ],
                                          ),
                                          const SizedBox(height: 10),
                                          // Fila 2: Monto a Cubrir + % Int. + Extra
                                          Row(
                                            children: [
                                              Expanded(
                                                child:
                                                    _buildAmountFormField(line),
                                              ),
                                              const SizedBox(width: 8),
                                              _buildPercentageFormField(
                                                  line, provider),
                                              const SizedBox(width: 8),
                                              _buildExtraBadge(line),
                                            ],
                                          ),
                                        ],
                                        // ── Formulario de Transferencia Bancaria / Alias ──
                                        if (line.method != null &&
                                            line.method!.code
                                                .toLowerCase()
                                                .contains('transfer'))
                                          _buildTransferFields(line, settings),
                                        // ── Formulario de cheque (se despliega cuando code == 'cheque') ──
                                        if (line.method?.code == 'cheque')
                                          Container(
                                            padding: const EdgeInsets.all(12),
                                            margin:
                                                const EdgeInsets.only(top: 8),
                                            decoration: BoxDecoration(
                                              color: Colors.blue.shade50,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: Border.all(
                                                  color: Colors.blue.shade200),
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                const Text(
                                                    'Detalles del Cheque',
                                                    style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 13,
                                                        color: Colors.blue)),
                                                const SizedBox(height: 8),
                                                Row(
                                                  children: [
                                                    Expanded(
                                                        child: TextField(
                                                            controller: line
                                                                .checkBankController,
                                                            decoration: InputDecoration(
                                                                labelText:
                                                                    'Banco',
                                                                isDense: true,
                                                                border: OutlineInputBorder(
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                            8)),
                                                                filled: true,
                                                                fillColor: Colors
                                                                    .white))),
                                                    const SizedBox(width: 8),
                                                    Expanded(
                                                        child: TextField(
                                                            controller: line
                                                                .checkNumberController,
                                                            decoration: InputDecoration(
                                                                labelText:
                                                                    'Nro Cheque',
                                                                isDense: true,
                                                                border: OutlineInputBorder(
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                            8)),
                                                                filled: true,
                                                                fillColor: Colors
                                                                    .white))),
                                                  ],
                                                ),
                                                const SizedBox(height: 8),
                                                Row(
                                                  children: [
                                                    Expanded(
                                                        child: TextField(
                                                            controller: line
                                                                .checkIssuerCuitController,
                                                            decoration: InputDecoration(
                                                                labelText:
                                                                    'CUIT Firmante',
                                                                isDense: true,
                                                                border: OutlineInputBorder(
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                            8)),
                                                                filled: true,
                                                                fillColor: Colors
                                                                    .white))),
                                                    const SizedBox(width: 8),
                                                    Expanded(
                                                        child: TextField(
                                                            controller: line
                                                                .checkIssuerNameController,
                                                            decoration: InputDecoration(
                                                                labelText:
                                                                    'Nombre Firmante',
                                                                isDense: true,
                                                                border: OutlineInputBorder(
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                            8)),
                                                                filled: true,
                                                                fillColor: Colors
                                                                    .white))),
                                                  ],
                                                ),
                                                const SizedBox(height: 8),
                                                Row(
                                                  children: [
                                                    Expanded(
                                                        child: TextField(
                                                            controller: line
                                                                .checkIssueDateController,
                                                            decoration: InputDecoration(
                                                                labelText:
                                                                    'Emisión (YYYY-MM-DD)',
                                                                isDense: true,
                                                                border: OutlineInputBorder(
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                            8)),
                                                                filled: true,
                                                                fillColor: Colors
                                                                    .white))),
                                                    const SizedBox(width: 8),
                                                    Expanded(
                                                        child: TextField(
                                                            controller: line
                                                                .checkPaymentDateController,
                                                            decoration: InputDecoration(
                                                                labelText:
                                                                    'Cobro (YYYY-MM-DD)',
                                                                isDense: true,
                                                                border: OutlineInputBorder(
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                            8)),
                                                                filled: true,
                                                                fillColor: Colors
                                                                    .white))),
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),

                                        // ── Acciones Mercado Pago QR ──
                                        if (line.method?.code ==
                                            'mercadopago_qr')
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 8.0),
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: !line.mpPaid
                                                  ? FittedBox(
                                                      fit: BoxFit.scaleDown,
                                                      alignment:
                                                          Alignment.centerLeft,
                                                      child: FilledButton.icon(
                                                        icon: const Icon(
                                                            Icons
                                                                .qr_code_scanner,
                                                            size: 18),
                                                        label: const Text(
                                                            'Generar QR Mercado Pago'),
                                                        style: FilledButton
                                                            .styleFrom(
                                                          backgroundColor:
                                                              const Color(
                                                                  0xFF009EE3),
                                                        ),
                                                        onPressed: () =>
                                                            _openMercadoPagoQrModal(
                                                                line),
                                                      ),
                                                    )
                                                  : Container(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 12,
                                                          vertical: 8),
                                                      decoration: BoxDecoration(
                                                        color: const Color(
                                                            0xFFE8F5E9),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(8),
                                                        border: Border.all(
                                                            color: const Color(
                                                                0xFF2E7D32)),
                                                      ),
                                                      child: Row(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: [
                                                          const Icon(
                                                              Icons
                                                                  .check_circle,
                                                              color: Color(
                                                                  0xFF2E7D32),
                                                              size: 18),
                                                          const SizedBox(
                                                              width: 8),
                                                          Flexible(
                                                            child: Text(
                                                              'Pago Aprobado (ID: ${line.mpPaymentId ?? line.mpExternalReference})',
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style:
                                                                  const TextStyle(
                                                                color: Color(
                                                                    0xFF2E7D32),
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                            ),
                                          ),

                                        // ── Acciones Mercado Pago Point ──
                                        if (line.method?.code ==
                                            'mercadopago_point')
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 8.0),
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: !line.mpPaid
                                                  ? FittedBox(
                                                      fit: BoxFit.scaleDown,
                                                      alignment:
                                                          Alignment.centerLeft,
                                                      child: FilledButton.icon(
                                                        icon: const Icon(
                                                            Icons.point_of_sale,
                                                            size: 18),
                                                        label: const Text(
                                                            'Enviar a Posnet Físico'),
                                                        style: FilledButton
                                                            .styleFrom(
                                                          backgroundColor:
                                                              const Color(
                                                                  0xFF009EE3),
                                                        ),
                                                        onPressed: () =>
                                                            _sendToPosnetDevice(
                                                                line),
                                                      ),
                                                    )
                                                  : Container(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 12,
                                                          vertical: 8),
                                                      decoration: BoxDecoration(
                                                        color: const Color(
                                                            0xFFE8F5E9),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(8),
                                                        border: Border.all(
                                                            color: const Color(
                                                                0xFF2E7D32)),
                                                      ),
                                                      child: Row(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: [
                                                          const Icon(
                                                              Icons
                                                                  .check_circle,
                                                              color: Color(
                                                                  0xFF2E7D32),
                                                              size: 18),
                                                          const SizedBox(
                                                              width: 8),
                                                          Flexible(
                                                            child: Text(
                                                              'Pago Aprobado (ID: ${line.mpPaymentId ?? line.mpExternalReference})',
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style:
                                                                  const TextStyle(
                                                                color: Color(
                                                                    0xFF2E7D32),
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  );
                                }).toList(),
                              ),

                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  icon: const Icon(Icons.add),
                                  label: const Text(
                                      'Completar con otro método (F4)'),
                                  onPressed: (_pendingBalance > 0.01 ||
                                          _lines.length == 1)
                                      ? _addLine
                                      : null,
                                ),
                              ),

                              const Divider(height: 32),

                              Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  Text(
                                    _pendingBalance < -0.01
                                        ? 'Monto Excedido:'
                                        : 'Saldo Pendiente a Cubrir:',
                                    style: const TextStyle(fontSize: 16),
                                  ),
                                  Text(
                                    _pendingBalance.abs() > 0.01
                                        ? '\$${_pendingBalance.abs().toCurrency()}'
                                        : '\$0',
                                    style: TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.bold,
                                        color: _pendingBalance.abs() > 0.01
                                            ? Colors.red.shade700
                                            : Colors.green.shade700),
                                  ),
                                ],
                              ),

                              const SizedBox(height: 24),

                              // Efectivo Recibido y Vuelto
                              if (_cashRequired > 0) ...[
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _cashTenderedCtrl,
                                        focusNode: _cashTenderedFocus,
                                        keyboardType: const TextInputType
                                            .numberWithOptions(decimal: true),
                                        inputFormatters: [
                                          ArsThousandsInputFormatter(),
                                        ],
                                        textInputAction: TextInputAction.done,
                                        onTap: () {
                                          // Selecciona todo el texto pre-cargado para sobreescribirlo rápido
                                          _cashTenderedCtrl.selection =
                                              TextSelection(
                                            baseOffset: 0,
                                            extentOffset:
                                                _cashTenderedCtrl.text.length,
                                          );
                                        },
                                        onSubmitted: (_) {
                                          if (_canSubmit && !_isSubmitting && !provider.isLoading) {
                                            _processCheckout();
                                          }
                                        },
                                        decoration: InputDecoration(
                                          labelText: 'Efectivo Recibido',
                                          hintText: 'Ej: 10.000',
                                          prefixText: '\$ ',
                                          filled: true,
                                          fillColor: Colors.green.shade50,
                                          border: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8)),
                                          focusedBorder: OutlineInputBorder(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            borderSide: BorderSide(
                                                color: Colors.green.shade600,
                                                width: 2),
                                          ),
                                          helperText:
                                              'Ingresá el monto que entrega el cliente',
                                          helperStyle: TextStyle(
                                              fontSize: 11,
                                              color: Colors.green.shade700),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 16),
                                    Expanded(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 16, vertical: 12),
                                        decoration: BoxDecoration(
                                          color: _change >= 0
                                              ? Colors.green.shade50
                                              : Colors.red.shade50,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                              color: _change >= 0
                                                  ? Colors.green.shade200
                                                  : Colors.red.shade200),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: [
                                            Text(
                                                _change >= 0
                                                    ? 'Vuelto'
                                                    : 'Faltante',
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: _change >= 0
                                                        ? Colors.green.shade700
                                                        : Colors.red.shade700)),
                                            Text(
                                              _change >= 0
                                                  ? '\$${_change.toCurrency()}'
                                                  : '-\$${_change.abs().toCurrency()}',
                                              style: TextStyle(
                                                  fontSize: 20,
                                                  fontWeight: FontWeight.bold,
                                                  color: _change >= 0
                                                      ? Colors.green.shade700
                                                      : Colors.red.shade700),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 24),
                              ],

                              const SizedBox(height: 24),

                              // ── Toggle Logística a Demanda ──────────────────────────
                              // Solo visible si el plan tiene la feature 'logistics' habilitada
                              if (settings?.features.logistics == true &&
                                  !isPending) ...[
                                const Divider(),
                                Material(
                                  color: _requiresDispatch
                                      ? Colors.orange.shade50
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(10),
                                    onTap: () {
                                      setState(() {
                                        _requiresDispatch = !_requiresDispatch;
                                        context
                                            .read<PosProvider>()
                                            .setCurrentLogistics(
                                                _requiresDispatch,
                                                _fulfillmentStatus);
                                        _syncPaymentsWithGrandTotal();
                                      });
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 4, vertical: 6),
                                      child: Row(
                                        children: [
                                          AnimatedContainer(
                                            duration: const Duration(
                                                milliseconds: 200),
                                            width: 44,
                                            height: 24,
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              color: _requiresDispatch
                                                  ? Colors.orange.shade600
                                                  : Colors.grey.shade300,
                                            ),
                                            child: AnimatedAlign(
                                              duration: const Duration(
                                                  milliseconds: 200),
                                              alignment: _requiresDispatch
                                                  ? Alignment.centerRight
                                                  : Alignment.centerLeft,
                                              child: Container(
                                                margin: const EdgeInsets.all(3),
                                                width: 18,
                                                height: 18,
                                                decoration: const BoxDecoration(
                                                  color: Colors.white,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          const Icon(
                                              Icons.local_shipping_outlined,
                                              size: 18,
                                              color: Colors.black54),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  'Enviar a Logística (Armar Pedido)',
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 13,
                                                    color: _requiresDispatch
                                                        ? Colors.orange.shade800
                                                        : Colors.black87,
                                                  ),
                                                ),
                                                Text(
                                                  _requiresDispatch
                                                      ? 'Se creará un remito automáticamente al confirmar'
                                                      : 'Se entrega en el momento (sin remito)',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: _requiresDispatch
                                                        ? Colors.orange.shade600
                                                        : Colors.grey.shade500,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                if (_requiresDispatch) ...[
                                  const SizedBox(height: 12),
                                  Container(
                                    margin: const EdgeInsets.only(
                                        left:
                                            48), // Indentar a la altura del texto
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                      color: Colors.orange.shade50,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                          color: Colors.orange.shade200),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'Estado de Entrega:',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 12),
                                        ),
                                        const SizedBox(height: 4),
                                        Material(
                                          type: MaterialType.transparency,
                                          child: RadioGroup<String>(
                                            groupValue: _fulfillmentStatus,
                                            onChanged: (val) {
                                              if (val != null) {
                                                setState(() {
                                                  _fulfillmentStatus = val;
                                                  context
                                                      .read<PosProvider>()
                                                      .setCurrentLogistics(
                                                          _requiresDispatch,
                                                          _fulfillmentStatus);
                                                  _syncPaymentsWithGrandTotal();
                                                });
                                              }
                                            },
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  child: RadioListTile<String>(
                                                    title: const Text(
                                                        'A Preparar (Pendiente)',
                                                        style: TextStyle(
                                                            fontSize: 12)),
                                                    value: 'pending',
                                                    activeColor:
                                                        Colors.orange.shade700,
                                                    contentPadding:
                                                        EdgeInsets.zero,
                                                    dense: true,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                  ),
                                                ),
                                                Expanded(
                                                  child: RadioListTile<String>(
                                                    title: const Text(
                                                        'Se lo lleva AHORA',
                                                        style: TextStyle(
                                                            fontSize: 12,
                                                            color: Colors.green,
                                                            fontWeight:
                                                                FontWeight
                                                                    .bold)),
                                                    value: 'delivered',
                                                    activeColor: Colors.green,
                                                    contentPadding:
                                                        EdgeInsets.zero,
                                                    dense: true,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (_requiresDispatch &&
                                      _fulfillmentStatus == 'pending') ...[
                                    const SizedBox(height: 12),
                                    Container(
                                      margin: EdgeInsets.only(
                                          left: MediaQuery.of(context).size.width < 1024 ? 12 : 32),
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: Colors.blueGrey.shade50,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Column(
                                        children: [
                                          Row(
                                            children: [
                                              const Icon(
                                                  Icons.local_shipping_outlined,
                                                  size: 18,
                                                  color: Colors.blueGrey),
                                              const SizedBox(width: 8),
                                              const Text('Flete / Envío:',
                                                  style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      fontSize: 13)),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Align(
                                                  alignment: Alignment.centerRight,
                                                  child: ConstrainedBox(
                                                    constraints: const BoxConstraints(
                                                        maxWidth: 120, minWidth: 60),
                                                    child: SizedBox(
                                                      height: 36,
                                                      child: TextField(
                                                        controller: _shippingCostCtrl,
                                                        keyboardType:
                                                            const TextInputType
                                                                .numberWithOptions(
                                                                decimal: true),
                                                        inputFormatters: [
                                                          ArsThousandsInputFormatter(),
                                                        ],
                                                        textAlign: TextAlign.right,
                                                        decoration:
                                                            const InputDecoration(
                                                          prefixText: '\$ ',
                                                          isDense: true,
                                                          contentPadding:
                                                              EdgeInsets.symmetric(
                                                                  horizontal: 8,
                                                                  vertical: 8),
                                                          border:
                                                              OutlineInputBorder(),
                                                        ),
                                                        onChanged: (val) {
                                                          // El listener de _shippingCostCtrl ya dispara setState() y _syncPaymentsWithGrandTotal()
                                                        },
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 12),
                                          Row(
                                            children: [
                                              const Icon(
                                                  Icons.location_on_outlined,
                                                  size: 18,
                                                  color: Colors.blueGrey),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: TextField(
                                                  controller:
                                                      _deliveryAddressCtrl,
                                                  decoration:
                                                      const InputDecoration(
                                                    labelText:
                                                        'Dirección de Entrega (Opcional)',
                                                    isDense: true,
                                                    contentPadding:
                                                        EdgeInsets.symmetric(
                                                            horizontal: 8,
                                                            vertical: 8),
                                                    border:
                                                        OutlineInputBorder(),
                                                    filled: true,
                                                    fillColor: Colors.white,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                                const SizedBox(height: 8),
                              ],

                              if (widget.saleId == null &&
                                  _hasCartItemsSafe(
                                      context.watch<PosProvider>()))
                                _buildSupplierFreightCheckoutSection(),

                              const SizedBox(height: 24),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(width: 1, color: Colors.grey.shade300),
                    const SizedBox(width: 24),
                    Expanded(
                      flex: 5,
                      child: SingleChildScrollView(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Selector compacto de cliente en modo no-fiscal
                              if (!_isFiscalMode && !_hasCuentaCorriente) ...[
                                InkWell(
                                  onTap: _openCustomerPicker,
                                  borderRadius: BorderRadius.circular(8),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: Colors.grey.shade50,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: Colors.grey.shade200),
                                    ),
                                    child: Wrap(
                                      alignment: WrapAlignment.spaceBetween,
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      spacing: 8,
                                      runSpacing: 4,
                                      children: [
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.person_outline, size: 16, color: Colors.grey.shade600),
                                            const SizedBox(width: 6),
                                            Flexible(
                                              child: Text(
                                                _selectedCustomer != null
                                                    ? 'Cliente: ${_selectedCustomer!.name}'
                                                    : 'Cliente: Consumidor Final',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: Colors.grey.shade800,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                        Text(
                                          '[Buscar (F6)]',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: Colors.blue.shade700,
                                            fontWeight: FontWeight.bold,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                              ],

                              // Cliente Selector / Asignado al ticket o para Cta Corriente
                              if (_hasCuentaCorriente ||
                                  _selectedCustomer != null) ...[
                                Container(
                                  decoration: BoxDecoration(
                                    color: _selectedCustomer != null
                                        ? Colors.purple.shade50
                                        : Colors.orange.shade50,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                        color: _selectedCustomer != null
                                            ? Colors.purple.shade300
                                            : Colors.orange.shade400),
                                  ),
                                  child: Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: _openCustomerPicker,
                                      borderRadius: BorderRadius.circular(8),
                                      child: Padding(
                                        padding: const EdgeInsets.all(12),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            Row(
                                              children: [
                                                Icon(Icons.person,
                                                    color: _selectedCustomer !=
                                                            null
                                                        ? Colors.purple
                                                        : Colors.orange),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: _selectedCustomer ==
                                                          null
                                                      ? Text(
                                                          'Seleccionar Cliente (Cta. Cte.)',
                                                          style: TextStyle(
                                                              color: Colors
                                                                  .orange
                                                                  .shade700,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold),
                                                        )
                                                      : Column(
                                                          crossAxisAlignment:
                                                              CrossAxisAlignment
                                                                  .start,
                                                          children: [
                                                            Text(
                                                              _selectedCustomer!
                                                                  .name,
                                                              style: TextStyle(
                                                                  color: Colors
                                                                      .purple
                                                                      .shade700,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  fontSize: 14),
                                                            ),
                                                            const SizedBox(
                                                                height: 2),
                                                            Text(
                                                              '${_selectedCustomer!.displayDocumentSummary} • ${(_selectedCustomer!.isInternalAccount || _selectedCustomer!.creditLimit <= 0) ? "Crédito disp: Sin límite" : "Crédito disp: \$${_availableCredit.toCurrency()}"}',
                                                              style: TextStyle(
                                                                  fontSize: 12,
                                                                  color: Colors
                                                                      .purple
                                                                      .shade900),
                                                            ),
                                                            if (_exceedsCreditLimit) ...[
                                                              const SizedBox(height: 2),
                                                              Text(
                                                                '⚠️ Excede cupo por \$${(_ccRequestedAmount - _availableCredit).toCurrency()} (requiere PIN supervisor)',
                                                                style: TextStyle(
                                                                  fontSize: 11,
                                                                  fontWeight: FontWeight.bold,
                                                                  color: Colors.red.shade700,
                                                                ),
                                                              ),
                                                            ],
                                                          ],
                                                        ),
                                                ),
                                                if (_selectedCustomer !=
                                                    null) ...[
                                                  IconButton(
                                                    icon: Icon(
                                                        Icons.edit_outlined,
                                                        size: 18,
                                                        color: Colors
                                                            .purple.shade700),
                                                    tooltip: 'Editar cliente',
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                        horizontal: 4),
                                                    constraints:
                                                        const BoxConstraints(),
                                                    onPressed: () =>
                                                        _editCustomer(
                                                            _selectedCustomer!),
                                                  ),
                                                  const SizedBox(width: 4),
                                                  IconButton(
                                                    icon: const Icon(
                                                        Icons.close,
                                                        size: 18,
                                                        color: Colors.grey),
                                                    tooltip:
                                                        'Quitar cliente asignado',
                                                    padding: EdgeInsets.zero,
                                                    constraints:
                                                        const BoxConstraints(),
                                                    onPressed: () {
                                                      setState(() {
                                                        _selectedCustomer =
                                                            null;
                                                        _matchedFiscalCustomer =
                                                            null;
                                                        _customIibbRateOverride =
                                                            null;
                                                        _fiscalDocType =
                                                            _voucherType == 1
                                                                ? 80
                                                                : 99;
                                                        _fiscalDocNumberCtrl
                                                            .clear();
                                                        _fiscalReceiverNameCtrl
                                                            .clear();
                                                        _fiscalTaxCondition =
                                                            _voucherType == 1
                                                                ? 'responsable_inscripto'
                                                                : 'consumidor_final';
                                                        _fiscalReceiverAddressCtrl
                                                            .clear();
                                                        _deliveryAddressCtrl
                                                            .clear();
                                                        _syncPaymentsWithGrandTotal();
                                                      });
                                                      context
                                                          .read<PosProvider>()
                                                          .selectCustomer(null);
                                                    },
                                                  ),
                                                ],
                                              ],
                                            ),
                                            if (!_isFiscalMode ||
                                                settings?.afipEnabled != true)
                                              _buildIibbPerceptionSelectorBar(),
                                            if (_selectedCustomer != null &&
                                                !_hasCuentaCorriente) ...[
                                              const SizedBox(height: 8),
                                              OutlinedButton.icon(
                                                style: OutlinedButton.styleFrom(
                                                  foregroundColor:
                                                      Colors.purple.shade700,
                                                  side: BorderSide(
                                                      color: Colors
                                                          .purple.shade300),
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 10,
                                                      vertical: 4),
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                ),
                                                icon: const Icon(
                                                    Icons
                                                        .account_balance_wallet_outlined,
                                                    size: 15),
                                                label: const Text(
                                                    'Asignar pago a Cuenta Corriente',
                                                    style: TextStyle(
                                                        fontSize: 12)),
                                                onPressed: () {
                                                  final settingsProv = context.read<SettingsProvider>();
                                                  if ((settingsProv.settings?.features.currentAccounts ?? false) == false) {
                                                    _showProUpsellDialog('Cuenta Corriente');
                                                    return;
                                                  }
                                                  final prov = context
                                                      .read<PosProvider>();
                                                  final ccMethod = prov
                                                      .paymentMethods
                                                      .where((p) =>
                                                          p.code ==
                                                          'cuenta_corriente')
                                                      .firstOrNull;
                                                  if (ccMethod != null &&
                                                      _lines.isNotEmpty) {
                                                    setState(() {
                                                      _lines.first.updateMethod(
                                                        ccMethod,
                                                        defaultCardSurcharge: settingsProv.settings?.globalCardPercentage,
                                                        disableSurcharge: _isCartAlreadySurcharged,
                                                      );
                                                      _previousValidMethods[0] =
                                                          ccMethod;
                                                      _syncPaymentsWithGrandTotal();
                                                    });
                                                    _syncCashField(autoFocus: false);
                                                  }
                                                },
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 24),
                              ],

                              // ── Facturación Fiscal (ARCA / AFIP) ──
                              _buildFiscalInvoicingSection(),
                              const SizedBox(height: 16),

                              // Options: Imprimir + Vista Previa
                              Wrap(
                                crossAxisAlignment: WrapCrossAlignment.center,
                                alignment: WrapAlignment.spaceBetween,
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                        minWidth: 160, maxWidth: 320),
                                    child: CheckboxListTile(
                                      title: const Text('Imprimir Comprobante',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      value: _printReceipt,
                                      activeColor: Colors.blue.shade600,
                                      contentPadding: EdgeInsets.zero,
                                      controlAffinity:
                                          ListTileControlAffinity.leading,
                                      onChanged: (val) async {
                                        if (val != null) {
                                          setState(() => _printReceipt = val);
                                          final prefs = await SharedPreferences
                                              .getInstance();
                                          await prefs.setBool(
                                              'auto_print_receipt', val);
                                        }
                                      },
                                    ),
                                  ),
                                  if (_printReceipt)
                                    Tooltip(
                                      message: 'Ver previa antes de imprimir',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Checkbox(
                                            value: _showPreview,
                                            activeColor: Colors.orange,
                                            onChanged: (val) async {
                                              if (val != null) {
                                                setState(
                                                    () => _showPreview = val);
                                                final prefs =
                                                    await SharedPreferences
                                                        .getInstance();
                                                await prefs.setBool(
                                                    'show_preview_receipt',
                                                    val);
                                              }
                                            },
                                          ),
                                          Flexible(
                                            child: const Text('Vista Previa',
                                                style: TextStyle(fontSize: 12),
                                                overflow:
                                                    TextOverflow.ellipsis),
                                          ),
                                          const SizedBox(width: 4),
                                        ],
                                      ),
                                    ),
                                ],
                              ),

                              const SizedBox(height: 16),

                              // Tarjeta compacta de ayuda de atajos
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.grey.shade50,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: Colors.grey.shade200),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(Icons.keyboard_rounded, size: 16, color: Colors.grey.shade700),
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            'Atajos de Cobro',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.bold,
                                              color: Colors.grey.shade800,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 4,
                                      children: [
                                        _shortcutChip('Ctrl+1..8', 'Medios de pago'),
                                        _shortcutChip('F2', 'Pago exacto'),
                                        _shortcutChip('F4', 'Pago mixto'),
                                        _shortcutChip('F6', 'Cliente'),
                                        _shortcutChip('F7', 'Imprimir'),
                                        if (_printReceipt)
                                          _shortcutChip('F8', 'Previa'),
                                        if (settings?.afipEnabled == true)
                                          _shortcutChip('F9', 'ARCA'),
                                        if (settings?.features.logistics == true && widget.saleId == null)
                                          _shortcutChip('F10', 'Logística'),
                                        _shortcutChip('Enter', 'Cobrar'),
                                        _shortcutChip('Esc', 'Salir'),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                ),
              ),
              // Footer Sticky Unificado
              Container(
                padding: EdgeInsets.fromLTRB(
                  20,
                  isShortScreen ? 10 : 12,
                  20,
                  isShortScreen ? 10 : 14,
                ),
                decoration: const BoxDecoration(
                  color: AppColors.surfaceMuted,
                  border: Border(top: BorderSide(color: AppColors.border)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: EdgeInsets.symmetric(
                            vertical: isShortScreen ? 13 : 16,
                          ),
                        ),
                        onPressed: (_isSubmitting ||
                                provider.isLoading ||
                                _lines.any((l) => l.mpPaid))
                            ? null
                            : () {
                                _saveDraftToProvider();
                                Navigator.pop(context);
                              },
                        child: const Text(
                          'Cancelar',
                          style: TextStyle(fontSize: 16),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green.shade600,
                          padding: EdgeInsets.symmetric(
                            vertical: isShortScreen ? 13 : 16,
                          ),
                          disabledBackgroundColor: Colors.grey.shade300,
                        ),
                        onPressed: (_canSubmit &&
                                !provider.isLoading &&
                                !_isSubmitting)
                            ? _processCheckout
                            : null,
                        child: (provider.isLoading || _isSubmitting)
                            ? FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 2.2,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Text(
                                      provider.checkoutStageLabel ??
                                          'Registrando cobro...',
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : Text(
                                isPending
                                    ? 'CONFIRMAR COBRO'
                                    : 'CONFIRMAR PAGO',
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      ),
        ),
    );
  }

  Widget _buildIibbPerceptionSelectorBar() {
    if (!_canBusinessApplyIibb) return const SizedBox.shrink();
    final settings = context.read<SettingsProvider>().settings;
    final targetCustomer = _effectiveIibbCustomer;
    final customerCondKey = targetCustomer != null
        ? IibbFiscalCalculator.normalizeTaxConditionKey(
            targetCustomer.taxCondition)
        : 'consumidor_final';
    final qualifiesByCustomer = targetCustomer != null &&
        customerCondKey != 'consumidor_final' &&
        (targetCustomer.appliesIibbPerception ||
            (targetCustomer.documentType == 80 &&
                (settings?.isTaxConditionSubjectToIibb(customerCondKey) ??
                    customerCondKey == 'responsable_inscripto')));
    final hasActivePerception = _currentIibbAmount > 0.009;
    final hasCustomOverride = _customIibbRateOverride != null;
    if (!hasActivePerception &&
        !hasCustomOverride &&
        !qualifiesByCustomer &&
        !_isFiscalCuitSubjectToIibb) {
      return const SizedBox.shrink();
    }

    final effectiveRate = _effectiveIibbRate ?? 0.0;
    final isGrossBase = settings?.isIibbGrossBase == true &&
        !(_isFiscalMode && _voucherType == 11);
    final baseBadgeLabel = isGrossBase ? 'Base: Subt. c/IVA' : 'Base: Neto s/IVA';
    final sourceLabel = _customIibbRateOverride != null
        ? 'Manual'
        : (targetCustomer?.appliesIibbPerception == true
            ? 'Ficha cliente'
            : 'Regla general');

    return Container(
      margin: const EdgeInsets.only(top: 10, bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.indigo.shade50.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.indigo.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.tune_rounded, size: 16, color: Colors.indigo.shade800),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Percepción IIBB (Rentas):',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.indigo.shade900,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.indigo.shade200),
                ),
                child: Text(
                  '$baseBadgeLabel · $sourceLabel',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: Colors.indigo.shade800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _buildIibbOverrideChip(
                label: 'Sin perc. (0%)',
                rate: 0.0,
                isSelected: effectiveRate == 0.0,
              ),
              _buildIibbOverrideChip(
                label: '1.5%',
                rate: 1.5,
                isSelected: (effectiveRate - 1.5).abs() < 0.01,
              ),
              _buildIibbOverrideChip(
                label: '3.0%',
                rate: 3.0,
                isSelected: (effectiveRate - 3.0).abs() < 0.01,
              ),
              _buildIibbOverrideChip(
                label: '6.0%',
                rate: 6.0,
                isSelected: (effectiveRate - 6.0).abs() < 0.01,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildIibbOverrideChip({
    required String label,
    required double rate,
    required bool isSelected,
  }) {
    return InkWell(
      onTap: () {
        setState(() {
          _customIibbRateOverride = rate;
          // Solo persistir en el carrito activo; una venta pendiente cobrada desde la lista
          // no debe contaminar el override del carrito en segundo plano.
          if (widget.saleId == null) {
            context.read<PosProvider>().setOverrideIibbPerceptionRate(rate);
          }
          _syncPaymentsWithGrandTotal();
        });
      },
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected ? Colors.indigo.shade700 : Colors.white,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: isSelected ? Colors.indigo.shade800 : Colors.indigo.shade200,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            color: isSelected ? Colors.white : Colors.indigo.shade900,
          ),
        ),
      ),
    );
  }
}

class _CustomerPickerDialog extends StatefulWidget {
  final Function(Customer) onSelected;
  const _CustomerPickerDialog({required this.onSelected});

  @override
  State<_CustomerPickerDialog> createState() => _CustomerPickerDialogState();
}

class _CustomerPickerDialogState extends State<_CustomerPickerDialog> {
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppModalShell(
      title: 'Seleccionar Cliente',
      subtitle: 'Asociar cliente al cobro actual',
      icon: Icons.people_outline_rounded,
      accent: AppModalAccent.blue,
      maxWidth: 480,
      maxHeight: 600,
      expandBody: true,
      topBar: Container(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(bottom: BorderSide(color: AppColors.border)),
        ),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                decoration: InputDecoration(
                  hintText: 'Buscar por nombre, DNI o Tel...',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.person_add, size: 17),
              label: const Text('Nuevo'),
              onPressed: () {
                showDialog(
                  context: context,
                  builder: (ctx) => const CustomerFormDialog(),
                );
              },
            ),
          ],
        ),
      ),
      bodyPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      body: Consumer<CustomerProvider>(
        builder: (ctx, provider, _) {
          if (provider.isLoading && provider.customers.isEmpty) {
            return const Center(child: CircularProgressIndicator());
          }

          final query = _searchCtrl.text.toLowerCase();
          final list = provider.customers.where((c) {
            return c.name.toLowerCase().contains(query) ||
                (c.documentNumber.contains(query)) ||
                (c.phone != null && c.phone!.contains(query));
          }).toList();

          if (list.isEmpty) {
            return const Center(
              child: Text(
                'No se encontraron clientes.',
                style: TextStyle(color: AppColors.textMuted),
              ),
            );
          }

          return ListView.separated(
            itemCount: list.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (ctx, i) {
              final c = list[i];
              final creditInfo = (c.isInternalAccount || c.creditLimit <= 0)
                  ? 'Sin límite'
                  : '\$${(c.creditLimit - c.balance).toCurrency()}';
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: AppColors.primarySoft,
                  child: Text(
                    c.name.trim().isNotEmpty
                        ? c.name.trim()[0].toUpperCase()
                        : '?',
                    style: const TextStyle(
                      color: AppColors.primaryDark,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                title: Text(
                  c.name,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  '${c.displayDocumentSummary} • Tel: ${(c.phone != null && c.phone!.trim().isNotEmpty) ? c.phone : '-'} • Disp: $creditInfo',
                ),
                trailing: IconButton(
                  icon: Icon(
                    Icons.edit_outlined,
                    size: 20,
                    color: Colors.blueGrey.shade600,
                  ),
                  tooltip: 'Editar cliente',
                  onPressed: () {
                    showDialog(
                      context: context,
                      builder: (dialogCtx) => CustomerFormDialog(customer: c),
                    );
                  },
                ),
                onTap: () => widget.onSelected(c),
              );
            },
          );
        },
      ),
      footerActions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    );
  }
}
