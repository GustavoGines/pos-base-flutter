import 'package:frontend_desktop/core/utils/currency_formatter.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:frontend_desktop/core/providers/local_terminal_provider.dart';
import 'package:flutter_pos_printer_platform_image_3/flutter_pos_printer_platform_image_3.dart';
import 'package:printing/printing.dart';
import '../../../features/cash_register/domain/entities/cash_register_shift.dart';
import '../../../features/pos/domain/entities/cart_item.dart';
import '../../../features/settings/domain/entities/business_settings.dart';
import '../../../features/quotes/data/quote_repository.dart';
import '../../../features/catalog/domain/entities/product.dart';
import 'package:frontend_desktop/features/logistics/services/delivery_note_pdf_service.dart';

/// Tipo de conexión con la impresora térmica
enum PrinterConnectionType {
  tcp, // Red (IP + Puerto) — la mayoría de impresoras WiFi y LAN
  usb, // Puerto COM/USB vía libserialport (Windows/Linux)
  none,
}

/// Configuración de la impresora
class PrinterConfig {
  final PrinterConnectionType connectionType;
  final String? tcpHost; // IP de la impresora (solo TCP)
  final int? tcpPort; // Puerto TCP (normalmente 9100)
  final String? comPort; // Puerto COM (solo USB, ej: "COM3")
  final int baudRate; // Velocidad del puerto serie (default: 115200)
  final PaperSize paperSize; // Tamaño del papel.

  const PrinterConfig({
    required this.connectionType,
    this.tcpHost,
    this.tcpPort = 9100,
    this.comPort,
    this.baudRate = 115200,
    this.paperSize = PaperSize.mm80,
  });

  /// Configuración de red por defecto (para impresoras IP)
  factory PrinterConfig.defaultTcp() => const PrinterConfig(
    connectionType: PrinterConnectionType.tcp,
    tcpHost: '192.168.1.100',
    tcpPort: 9100,
    paperSize: PaperSize.mm80,
  );

  /// Configuración USB/COM por defecto (Windows)
  factory PrinterConfig.defaultUsb() => const PrinterConfig(
    connectionType: PrinterConnectionType.usb,
    comPort: 'COM3',
    baudRate: 115200,
    paperSize: PaperSize.mm58,
  );
}

/// Servicio de impresión térmica ESC/POS para Flutter Desktop Windows
///
/// Soporta dos modos de conexión:
/// - [PrinterConnectionType.tcp]: Impresoras de red (WiFi / LAN) vía socket TCP.
/// - [PrinterConnectionType.usb]: Impresoras USB/COM via driver nativo de Windows.
///
/// Uso básico:
/// ```dart
/// final printer = ReceiptPrinterService(config: PrinterConfig.defaultTcp());
/// await printer.printSaleTicket(cartItems, total, settings);
/// ```
class ReceiptPrinterService {
  PrinterConfig config;
  Map<String, dynamic>? electronicInvoice;

  // Singleton pattern
  static final ReceiptPrinterService _instance =
      ReceiptPrinterService._internal(config: PrinterConfig.defaultUsb());
  static ReceiptPrinterService get instance => _instance;

  // Cache para el perfil de capacidad (evita recargas constantes de assets que crashean en Windows)
  CapabilityProfile? _cachedProfile;

  ReceiptPrinterService._internal({required this.config});

  /// Inicializa los recursos pesados (como el perfil de capacidades) al arranque.
  /// Esto previene el error "Unable to load asset: AssetManifest.json" en medio de una venta.
  Future<void> initialize() async {
    try {
      _cachedProfile = await CapabilityProfile.load();
    } catch (e) {
      debugPrint('ReceiptPrinterService: Error al pre-cargar perfil, usando default: $e');
      _cachedProfile = null; // Forzará el uso de fallback
    }
  }

  /// Obtiene el perfil cargado o uno por defecto si falló la carga de assets.
  Future<CapabilityProfile> _getProfile() async {
    if (_cachedProfile != null) return _cachedProfile!;
    try {
      return await CapabilityProfile.load();
    } catch (_) {
      // Fallback definitivo para evitar crash
      return CapabilityProfile.load(); // Si esto también falla, esc_pos levantará su propia excepción manejable
    }
  }

  /// Permite reconfigurar el hardware en caliente
  Future<void> reconfigure(LocalTerminalProvider localTerminal) async {
    debugPrint('=== PrinterService: reconfigure() ===');
    debugPrint('  printerConnection: ${localTerminal.printerConnection}');
    debugPrint('  printerNameOrIp: ${localTerminal.printerNameOrIp}');
    debugPrint('  printerFormat: ${localTerminal.printerFormat}');

    PrinterConnectionType type;
    switch (localTerminal.printerConnection.toLowerCase()) {
      case 'network':
        type = PrinterConnectionType.tcp;
        break;
      case 'usb':
        type = PrinterConnectionType.usb;
        break;
      default:
        type = PrinterConnectionType.none;
    }

    // El formato 'a4_split' o 'a4_standard' no usa este servicio, pero por defecto
    // dejamos el parser en 58mm si no es térmica.
    final paperSize = (localTerminal.printerFormat == 'thermal_80') ? PaperSize.mm80 : PaperSize.mm58;

    config = PrinterConfig(
      connectionType: type,
      tcpHost: localTerminal.printerNameOrIp,
      tcpPort: 9100, // Hardcoded standard ESC/POS port
      comPort: localTerminal.printerNameOrIp, // En USB, el nombre de la impresora o COM
      paperSize: paperSize,
    );
  }

  /// Lista las impresoras instaladas en el Spooler de Windows (USB / Virtuales)
  Future<List<String>> getAvailableUsbPrinters() async {
    final Set<String> names = {};

    try {
      final subCompleter = Completer<void>();
      StreamSubscription<PrinterDevice>? sub;
      sub = PrinterManager.instance
          .discovery(type: PrinterType.usb)
          .listen((device) {
        final name = device.name.trim();
        if (name.isNotEmpty) {
          names.add(name);
        }
      }, onDone: () {
        if (!subCompleter.isCompleted) subCompleter.complete();
      }, onError: (_) {
        if (!subCompleter.isCompleted) subCompleter.complete();
      });

      await subCompleter.future.timeout(
        const Duration(milliseconds: 600),
        onTimeout: () {},
      );
      await sub.cancel();
    } catch (e) {
      debugPrint('PrinterService: Error en discovery USB primario: $e');
    }

    if (names.isEmpty) {
      try {
        final printers = await Printing.listPrinters();
        for (final p in printers) {
          final name = p.name.trim();
          if (name.isNotEmpty) {
            names.add(name);
          }
        }
      } catch (e) {
        debugPrint('PrinterService: Error listando impresoras via Printing: $e');
      }
    }

    final result = names.toList()..sort();
    return result;
  }

  /// Dispara el pulso eléctrico RJ-11 (Pin 2 y Pin 5) hacia la gaveta portamonedas
  Future<void> openCashDrawer(
    LocalTerminalProvider localTerminal, {
    bool throwOnError = false,
  }) async {
    if (!throwOnError && !localTerminal.autoOpenCashDrawer) {
      return;
    }
    await reconfigure(localTerminal);
    if (localTerminal.printerConnection.toLowerCase() == 'none') {
      if (throwOnError) {
        throw Exception(
          'La impresora está desactivada. Seleccione conexión USB o Red primero.',
        );
      }
      return;
    }
    if (localTerminal.printerNameOrIp.trim().isEmpty) {
      if (throwOnError) {
        throw Exception(
          'Debe seleccionar el nombre de la impresora o IP para enviar el pulso al cajón.',
        );
      }
      return;
    }

    final profile = await _getProfile();
    final generator = Generator(config.paperSize, profile);
    final bytes = _drawerKickBytes(generator);
    await _send(Uint8List.fromList(bytes));
  }

  /// Imprime un ticket corto de diagnóstico para verificar conexión y formato
  Future<void> printTestTicket(LocalTerminalProvider localTerminal) async {
    await reconfigure(localTerminal);
    if (localTerminal.printerConnection.toLowerCase() == 'none') {
      throw Exception('Seleccione un tipo de conexión (USB o Red) antes de probar.');
    }
    if (localTerminal.printerNameOrIp.trim().isEmpty) {
      throw Exception('Seleccione o ingrese el nombre de la impresora o IP.');
    }

    final profile = await _getProfile();
    final generator = Generator(config.paperSize, profile);
    List<int> bytes = [];

    bytes += generator.reset();
    bytes += generator.text(
      'PRUEBA DE IMPRESION',
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    );
    bytes += generator.hr(ch: '=');
    bytes += _labelValue(
      generator,
      'Terminal:',
      _cleanText(localTerminal.terminalId.toUpperCase()),
    );
    bytes += _labelValue(
      generator,
      'Formato:',
      localTerminal.printerFormat == 'thermal_80' ? 'Termica 80mm' : 'Termica 58mm',
    );
    bytes += _labelValue(
      generator,
      'Conexion:',
      localTerminal.printerConnection.toUpperCase(),
    );
    bytes += generator.text(
      'Destino: ${_cleanText(localTerminal.printerNameOrIp)}',
      styles: const PosStyles(align: PosAlign.left),
    );
    bytes += generator.text(
      'Fecha: ${_formatDate(DateTime.now())}',
      styles: const PosStyles(align: PosAlign.left),
    );
    bytes += generator.hr(ch: '-');
    bytes += generator.text(
      'CONEXION CORRECTA',
      styles: const PosStyles(bold: true, align: PosAlign.center),
    );
    bytes += generator.feed(3);
    bytes += generator.cut();

    await _send(Uint8List.fromList(bytes));
  }

  // ─────────────────────────────────────────────────────────────────────────────
  // API PÚBLICA
  // ─────────────────────────────────────────────────────────────────────────────

  /// Genera los bytes ESC/POS de un presupuesto para impresora térmica (58mm u 80mm)
  /// con diseño unificado estilo ARCA / Comprobante Comercial (Letra X - No Fiscal).
  Future<Uint8List> buildQuoteTicketBytes({
    required Quote quote,
    required BusinessSettings settings,
    required String vendorName,
    PaperSize? paperSizeOverride,
  }) async {
    final profile = await _getProfile();
    final targetPaperSize = paperSizeOverride ?? config.paperSize;
    final is58mm = targetPaperSize == PaperSize.mm58;
    final generator = Generator(targetPaperSize, profile);
    List<int> bytes = [];

    // ── Encabezado Comercial / Fiscal del Emisor ──────────────────────────
    bytes += generator.reset();
    bytes += generator.text(
      _cleanText(settings.companyName?.toUpperCase() ?? 'MI NEGOCIO'),
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    );
    bytes += generator.feed(1);

    if (settings.address != null && settings.address!.trim().isNotEmpty) {
      bytes += generator.text(
        _cleanText(settings.address!.trim()),
        styles: const PosStyles(align: PosAlign.center),
      );
    }
    if (settings.taxId != null && settings.taxId!.trim().isNotEmpty) {
      bytes += generator.text(
        'CUIT: ${_formatCuit(settings.taxId!)}',
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }
    if (settings.iibb != null && settings.iibb!.trim().isNotEmpty) {
      bytes += generator.text(
        _cleanText('Ing. Brutos: ${_formatCuit(settings.iibb!)}'),
        styles: const PosStyles(align: PosAlign.center),
      );
    }
    if (settings.activityStartDate != null &&
        settings.activityStartDate!.trim().isNotEmpty) {
      bytes += generator.text(
        _cleanText('Inicio Act.: ${settings.activityStartDate!.trim()}'),
        styles: const PosStyles(align: PosAlign.center),
      );
    }
    if (settings.phone != null && settings.phone!.trim().isNotEmpty) {
      bytes += generator.text(
        'Tel: ${_cleanText(settings.phone!.trim())}',
        styles: const PosStyles(align: PosAlign.center),
      );
    }
    if (settings.taxCondition != null &&
        settings.taxCondition!.trim().isNotEmpty) {
      bytes += generator.text(
        _resolveIssuerTaxCondition(settings, 'X'),
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }
    bytes += generator.hr(ch: '=');

    // ── Bloque Central Tipo de Comprobante (Letra X - Presupuesto) ────────
    bytes += generator.text(
      'PRESUPUESTO (X)',
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
        height: PosTextSize.size2,
        width: PosTextSize.size1,
      ),
    );
    bytes += generator.text(
      'Nro: ${_cleanText(quote.quoteNumber)}',
      styles: const PosStyles(align: PosAlign.center, bold: true),
    );
    bytes += generator.text(
      '*** NO VALIDO COMO FACTURA ***',
      styles: const PosStyles(align: PosAlign.center, bold: true),
    );
    bytes += generator.hr(ch: '-');

    // ── Datos de Emisión, Validez, Vendedor y Cliente ─────────────────────
    final emissionDate = quote.createdAt != null
        ? (DateTime.tryParse(quote.createdAt!)?.toLocal() ?? DateTime.now())
        : DateTime.now();
    bytes += _labelValue(generator, 'FECHA:', _formatDate(emissionDate));

    String validUntilFormatted = '7 DIAS';
    if (quote.validUntil != null && quote.validUntil!.trim().isNotEmpty) {
      final parsedValid = DateTime.tryParse(quote.validUntil!.trim());
      validUntilFormatted = parsedValid != null
          ? '${parsedValid.day.toString().padLeft(2, '0')}/${parsedValid.month.toString().padLeft(2, '0')}/${parsedValid.year}'
          : _cleanText(quote.validUntil!.trim());
    }
    bytes += _labelValue(generator, 'VALIDO HASTA:', validUntilFormatted);
    bytes += _labelValue(
      generator,
      'VENDEDOR:',
      _cleanText(vendorName).toUpperCase(),
    );

    final resolvedCust =
        (quote.customerName != null && quote.customerName!.trim().isNotEmpty)
            ? _cleanText(quote.customerName!.trim()).toUpperCase()
            : 'CONSUMIDOR FINAL';
    if (is58mm || resolvedCust.length > 16) {
      bytes += generator.text(
        'CLIENTE: $resolvedCust',
        styles: PosStyles(
          align: PosAlign.left,
          bold: resolvedCust != 'CONSUMIDOR FINAL',
        ),
      );
    } else {
      bytes += _labelValue(generator, 'CLIENTE:', resolvedCust);
    }

    if (quote.customerPhone != null &&
        quote.customerPhone!.trim().isNotEmpty) {
      bytes += _labelValue(
        generator,
        'TEL CLIENTE:',
        _cleanText(quote.customerPhone!.trim()),
      );
    }

    final condVenta = _cleanText(quote.priceListLabel).toUpperCase();
    if (is58mm && condVenta.length > 14) {
      bytes += generator.text(
        'COND. VENTA: $condVenta',
        styles: const PosStyles(align: PosAlign.left, bold: true),
      );
    } else {
      bytes += _labelValue(generator, 'COND. VENTA:', condVenta);
    }

    bytes += generator.hr(ch: '-');

    // ── Detalle de Artículos (Formato 2 líneas POS unificado) ─────────────
    int totalItemsQty = 0;
    for (final item in quote.items) {
      final isWeight = item.product?.isSoldByWeight == true;
      final weightSuffix = item.product?.effectiveAsciiReceiptUnitSuffix ?? 'kg';
      final cantStr = isWeight
          ? '${item.quantity.toQty()} $weightSuffix'
          : (item.quantity % 1 == 0
              ? '${item.quantity.toInt()}'
              : item.quantity.toQty());

      if (!isWeight && item.quantity % 1 == 0) {
        totalItemsQty += item.quantity.toInt();
      } else {
        totalItemsQty += 1;
      }

      final rawCode = item.product?.internalCode.trim() ?? '';
      final codePrefix = rawCode.isNotEmpty ? '[$rawCode] ' : '';
      final productName =
          _cleanText('$codePrefix${item.productName}'.toUpperCase());

      // Línea 1: Código + Nombre del producto en negrita
      bytes += generator.text(
        productName,
        styles: const PosStyles(bold: true),
      );
      final quoteDetails = Product.resolveEffectiveReceiptDetails(
        displayName: item.productName,
        technicalSpec: item.product?.technicalSpec,
        customDetails: item.customDetails,
        asciiOnly: true,
      );
      if (quoteDetails != null && quoteDetails.isNotEmpty) {
        bytes += generator.text(
          _cleanText('  * $quoteDetails'),
          styles: const PosStyles(align: PosAlign.left),
        );
      }

      // Línea 2: [CANT x $PRECIO_UNIT] a la izquierda y [$SUBTOTAL] a la derecha
      bytes += generator.row([
        PosColumn(
          text: '$cantStr x \$${_formatPrice(item.unitPrice)}',
          width: 8,
          styles: const PosStyles(align: PosAlign.left),
        ),
        PosColumn(
          text: '\$${_formatPrice(item.subtotal)}',
          width: 4,
          styles: const PosStyles(align: PosAlign.right, bold: true),
        ),
      ]);
    }

    bytes += generator.hr(ch: '=');

    // ── Totales y Resumen de Unidades ─────────────────────────────────────
    bytes += _labelValue(
      generator,
      'SUBTOTAL:',
      '\$${_formatPrice(quote.subtotal)}',
    );
    bytes += generator.hr(ch: '-');
    bytes += _labelValue(
      generator,
      is58mm ? 'TOTAL:' : 'TOTAL PRESUPUESTO:',
      '\$${_formatPrice(quote.total)}',
    );
    bytes += generator.feed(1);

    bytes += generator.row([
      PosColumn(
        text: is58mm ? 'UNIDADES:' : 'UNIDADES COTIZADAS:',
        width: 9,
        styles: const PosStyles(bold: true),
      ),
      PosColumn(
        text: '$totalItemsQty',
        width: 3,
        styles: const PosStyles(align: PosAlign.right, bold: true),
      ),
    ]);
    bytes += generator.hr(ch: '-');

    // ── Observaciones / Notas (si existen) ────────────────────────────────
    final sanitizedNotes = quote.notes
        ?.replaceAll(
          RegExp(
            r'\s*-\s*V[aá]lido\s+\d+\s+d[ií]as\s+con\s+precio\s+congelado\.?',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(r'\s*con\s+precio\s+congelado\.?', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'\s*precio\s+congelado\.?', caseSensitive: false),
          '',
        )
        .trim();

    if (sanitizedNotes != null && sanitizedNotes.isNotEmpty) {
      bytes += generator.text(
        'OBSERVACIONES:',
        styles: const PosStyles(align: PosAlign.left, bold: true),
      );
      bytes += generator.text(
        _cleanText(sanitizedNotes),
        styles: const PosStyles(align: PosAlign.left),
      );
      bytes += generator.hr(ch: '-');
    }

    // ── Código de Barras del Presupuesto (Code 39 para lector de caja) ───
    final cleanStringForBarcode = quote.quoteNumber
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z0-9\-\.\ \$\/\+\%]'), '');
    if (cleanStringForBarcode.isNotEmpty) {
      try {
        bytes += generator.barcode(
          Barcode.code39(cleanStringForBarcode.split('')),
          width: 2,
          height: 60,
          textPos: BarcodeText.none,
        );
        bytes += generator.text(
          cleanStringForBarcode,
          styles: const PosStyles(align: PosAlign.center, bold: true),
        );
      } catch (e) {
        debugPrint('Error generando barcode para Quote: $e');
      }
      bytes += generator.feed(1);
    }

    // ── Leyenda de Validez y Pie Legal ────────────────────────────────────
    bytes += generator.text(
      'Precios sujetos a variacion sin previo aviso.',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.text(
      '*** NO VALIDO COMO FACTURA ***',
      styles: const PosStyles(align: PosAlign.center, bold: true),
    );

    bytes += generator.feed(4);
    bytes += generator.cut();

    return Uint8List.fromList(bytes);
  }

  /// Imprime el ticket de un presupuesto (NO VÁLIDO COMO FACTURA) en 58mm u 80mm.
  Future<void> printQuoteTicket({
    required Quote quote,
    required BusinessSettings settings,
    required LocalTerminalProvider localTerminal,
    required String vendorName,
    PaperSize? paperSizeOverride,
  }) async {
    await reconfigure(localTerminal);
    if (localTerminal.printerConnection.toLowerCase() == 'none') return;
    if (config.connectionType == PrinterConnectionType.usb &&
        (config.comPort == null || config.comPort!.trim().isEmpty)) {
      return;
    }
    if (config.connectionType == PrinterConnectionType.tcp &&
        (config.tcpHost == null || config.tcpHost!.trim().isEmpty)) {
      return;
    }

    final ticketBytes = await buildQuoteTicketBytes(
      quote: quote,
      settings: settings,
      vendorName: vendorName,
      paperSizeOverride: paperSizeOverride ?? config.paperSize,
    );

    await _send(ticketBytes);
  }

  double _resolvePerceptionAmount(double passedAmount, Map<String, dynamic>? invoice) {
    if (passedAmount > 0.01) return passedAmount;
    if (invoice != null) {
      final fromInv = double.tryParse((invoice['tribute_amount'] ??
                  invoice['iibb_perception_amount'] ??
                  0)
              .toString()) ??
          0.0;
      if (fromInv > 0.01) return fromInv;
    }
    return 0.0;
  }

  double _resolvePerceptionRate(double passedRate, Map<String, dynamic>? invoice) {
    if (passedRate > 0.01) return passedRate;
    if (invoice != null) {
      final explicitRate =
          double.tryParse((invoice['iibb_perception_rate'] ?? 0).toString()) ?? 0.0;
      if (explicitRate > 0.01) return explicitRate;
      final tributes = invoice['tributes_breakdown'];
      if (tributes is List && tributes.isNotEmpty) {
        final first = tributes.first;
        if (first is Map) {
          final alic =
              double.tryParse((first['Alic'] ?? first['alic'] ?? 0).toString()) ?? 0.0;
          if (alic > 0.01) return alic;
        }
      }
    }
    return 0.0;
  }

  String _resolveConceptLabel(Map<String, dynamic>? invoice, List<CartItem> items) {
    final explicitConcept =
        int.tryParse(invoice?['concept']?.toString() ?? '0') ?? 0;
    if (explicitConcept == 2) return '2 - SERVICIOS';
    if (explicitConcept == 3) return '3 - PROD. Y SERVICIOS';
    if (explicitConcept == 1) return '1 - PRODUCTOS';

    bool hasProducts = false;
    bool hasServices = false;
    for (final it in items) {
      if (it.product.isService) {
        hasServices = true;
      } else {
        hasProducts = true;
      }
    }
    if (hasProducts && hasServices) return '3 - PROD. Y SERVICIOS';
    if (hasServices && !hasProducts) return '2 - SERVICIOS';
    return '1 - PRODUCTOS';
  }

  DateTime _resolveEffectiveDate(DateTime? saleDate, Map<String, dynamic>? invoice) {
    final rawIssued = invoice?['issued_at']?.toString().trim() ?? '';
    if (rawIssued.isNotEmpty) {
      final parsed = DateTime.tryParse(rawIssued);
      if (parsed != null) {
        final localIssued = parsed.toLocal();
        // Si issued_at solo traía fecha (00:00:00) y tenemos saleDate del mismo día, preservar la hora real
        if (!rawIssued.contains(':') && saleDate != null) {
          return DateTime(
            localIssued.year,
            localIssued.month,
            localIssued.day,
            saleDate.hour,
            saleDate.minute,
            saleDate.second,
          );
        }
        return localIssued;
      }
    }
    return saleDate ?? DateTime.now();
  }


  /// Imprime el ticket de una venta.
  ///
  /// Incluye: nombre del negocio, items, total, mensaje de pie de página
  /// y ejecuta el "Drawer Kick" (apertura de gaveta portamonedas).
  Future<void> printSaleTicket({
    required List<CartItem> items,
    required double total,
    required BusinessSettings settings, // Solo para nombre empresa, etc.
    required LocalTerminalProvider localTerminal,
    String paymentMethod = 'EFECTIVO',
    List<Map<String, dynamic>> paymentDetails = const [], // [{name, amount}]
    String? receiptNumber,
    String? userName,
    String? cashierName,
    String? customerName,
    String? customerDoc,
    String? customerAddress,
    double surchargeAmount = 0.0,
    double discountAmount = 0.0,
    String? discountLabel,
    double tenderedAmount = 0.0,
    double changeAmount = 0.0,
    double shippingCost = 0.0,
    double iibbPerceptionAmount = 0.0,
    double iibbPerceptionRate = 0.0,
    DateTime? saleDate,
    String? paperSizeOverride,
    Map<String, dynamic>? electronicInvoice,
  }) async {
    final resolvedInvoice = electronicInvoice ?? this.electronicInvoice;
    try {
      // Guardia: si la impresora está desactivada, no hacer nada
      if (localTerminal.printerConnection.toLowerCase() == 'none') {
        debugPrint('=== PrinterService: connection=none, saltando impresión ===');
        return;
      }
      // Guardia: si el comPort está vacío en modo USB, no hacer nada
      if (config.connectionType == PrinterConnectionType.usb &&
          (config.comPort == null || config.comPort!.trim().isEmpty)) {
        debugPrint('=== PrinterService: comPort vacío — configure el puerto en Ajustes > Hardware ===');
        return;
      }

      debugPrint('=== PrinterService: Iniciando impresión ===');
      debugPrint('  comPort: ${config.comPort}  paperSize: ${config.paperSize}  type: ${config.connectionType}');
      debugPrint('  receiptNumber: $receiptNumber  items: ${items.length}');

      final profile = await _getProfile();
    
    // Calcular el tamaño de papel final
    PaperSize targetPaperSize = config.paperSize;
    if (paperSizeOverride != null) {
      if (paperSizeOverride == '80' || paperSizeOverride == '80mm') {
        targetPaperSize = PaperSize.mm80;
      } else if (paperSizeOverride == '58' || paperSizeOverride == '58mm') {
        targetPaperSize = PaperSize.mm58;
      }
    }

    final generator = Generator(targetPaperSize, profile);
    List<int> bytes = [];


    // ── Encabezado ──────────────────────────────────────────────
    bytes += generator.reset();
    bytes += generator.text(
      _cleanText(settings.companyName?.toUpperCase() ?? 'MI NEGOCIO'),
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    );
    bytes += generator.feed(1);

    if (settings.address != null && settings.address!.isNotEmpty) {
      bytes += generator.text(
        _cleanText(settings.address!),
        styles: const PosStyles(align: PosAlign.center),
      );
    }
    if (settings.taxId != null && settings.taxId!.isNotEmpty) {
      bytes += generator.text(
        'CUIT: ${_formatCuit(settings.taxId!)}',
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }
    final invoice = resolvedInvoice;
    if (invoice != null) {
      final iibbStr = (settings.iibb != null && settings.iibb!.trim().isNotEmpty)
          ? settings.iibb!.trim()
          : 'Exento';
      final startDateStr = (settings.activityStartDate != null && settings.activityStartDate!.trim().isNotEmpty)
          ? settings.activityStartDate!.trim()
          : '';
      bytes += generator.text(
        _cleanText('Ing. Brutos: $iibbStr'),
        styles: const PosStyles(align: PosAlign.center),
      );
      if (startDateStr.isNotEmpty) {
        bytes += generator.text(
          _cleanText('Inicio Act.: $startDateStr'),
          styles: const PosStyles(align: PosAlign.center),
        );
      }
    }
    if (settings.phone != null && settings.phone!.isNotEmpty) {
      bytes += generator.text(
        'Tel: ${settings.phone}',
        styles: const PosStyles(align: PosAlign.center),
      );
    }
    if (invoice != null) {
      final letter = invoice['voucher_letter']?.toString().toUpperCase() ?? 'B';
      bytes += generator.text(
        _resolveIssuerTaxCondition(settings, letter),
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }
    bytes += generator.hr(ch: '=');

    if (invoice != null) {
      final letter = invoice['voucher_letter']?.toString().toUpperCase() ?? 'B';
      final defaultCode = letter == 'A' ? 1 : (letter == 'C' ? 11 : 6);
      final type = int.tryParse(invoice['voucher_type']?.toString() ?? '') ?? defaultCode;
      String voucherTitle = 'FACTURA';
      if (<int>[3, 8, 13].contains(type)) {
        voucherTitle = 'NOTA DE CREDITO';
      } else if (<int>[2, 7, 12].contains(type)) {
        voucherTitle = 'NOTA DE DEBITO';
      }
      final nro = _resolveCleanVoucherNumber(invoice, receiptNumber);
      bytes += generator.text(
        '$voucherTitle $letter N° $nro',
        styles: const PosStyles(
          align: PosAlign.center,
          bold: true,
          height: PosTextSize.size1,
          width: PosTextSize.size1,
        ),
      );
      bytes += generator.text(
        'COD. ${type.toString().padLeft(3, '0')}',
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
      final pv = invoice['point_of_sale']?.toString().padLeft(5, '0') ?? '00001';
      bytes += generator.text('PUNTO DE VENTA: $pv', styles: const PosStyles(align: PosAlign.center));
      if (<int>[3, 8, 13, 113].contains(type)) {
        final assocLabel = invoice['associated_voucher_label']?.toString() ??
            (invoice['associated_formatted_number'] != null
                ? 'Factura $letter Nro ${invoice['associated_formatted_number']}'
                : null);
        if (assocLabel != null && assocLabel.trim().isNotEmpty) {
          bytes += generator.text(
            'COMP. ASOC: ${_cleanText(assocLabel)}',
            styles: const PosStyles(align: PosAlign.center, bold: true),
          );
        }
      }
      final recName = (invoice['receiver_name']?.toString().trim().isNotEmpty == true)
          ? invoice['receiver_name'].toString()
          : (customerName?.trim().isNotEmpty == true ? customerName! : 'CONSUMIDOR FINAL');
      final recDoc = _resolveFiscalDoc(invoice, customerDoc);
      final recCond = _formatReceiverTaxCondition(invoice['receiver_tax_condition']?.toString(), letter);
      final recAddress = (invoice['receiver_address']?.toString() ?? customerAddress ?? '').trim();
      bytes += generator.text('CLIENTE: ${_cleanText(recName).toUpperCase()}', styles: const PosStyles(align: PosAlign.left));
      if (targetPaperSize == PaperSize.mm58) {
        bytes += generator.text('DOC: $recDoc', styles: const PosStyles(align: PosAlign.left));
        bytes += generator.text('IVA: ${_cleanText(recCond)}', styles: const PosStyles(align: PosAlign.left));
      } else {
        bytes += generator.text('DOC: $recDoc | IVA: ${_cleanText(recCond)}', styles: const PosStyles(align: PosAlign.left));
      }
      if (recAddress.isNotEmpty && recAddress != '---' && recAddress != '-') {
        bytes += generator.text('DOMICILIO: ${_cleanText(recAddress).toUpperCase()}', styles: const PosStyles(align: PosAlign.left));
      }
    } else {
      bytes += generator.text(
        _cleanText('COMPROBANTE DE VENTA'),
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
      bytes += generator.text(
        '*** NO VALIDO COMO FACTURA ***',
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }
    bytes += generator.hr(ch: '-');

    // ── Fecha y número de comprobante ────────────────────────────
    final effectiveDate = _resolveEffectiveDate(saleDate, invoice);
    bytes += _labelValue(generator, 'FECHA:', _formatDate(effectiveDate));
    if (invoice != null) {
      bytes += _labelValue(generator, 'CONCEPTO:', _resolveConceptLabel(invoice, items));
    }
    if (receiptNumber != null) {
      bytes += _labelValue(generator, 'TICKET Nro:', receiptNumber.padLeft(6, '0'));
    }
    if (userName != null) {
      if (cashierName == null || userName == cashierName) {
        bytes += _labelValue(generator, 'CAJERO:', _cleanText(userName).toUpperCase());
      } else {
        bytes += generator.text(
          'GENERO: ${_cleanText(userName).toUpperCase()} | COBRO: ${_cleanText(cashierName).toUpperCase()}',
          styles: const PosStyles(align: PosAlign.left),
        );
      }
    }
    if (invoice == null) {
      final resolvedCust = (customerName != null && customerName.trim().isNotEmpty)
          ? _cleanText(customerName.trim()).toUpperCase()
          : 'CONSUMIDOR FINAL';
      if (resolvedCust.length > 16) {
        bytes += generator.text('CLIENTE: $resolvedCust',
            styles: PosStyles(
                align: PosAlign.left,
                bold: resolvedCust != 'CONSUMIDOR FINAL'));
      } else {
        bytes += _labelValue(generator, 'CLIENTE:', resolvedCust);
      }
      if (customerDoc != null &&
          customerDoc.trim().isNotEmpty &&
          customerDoc.trim() != '---') {
        bytes += _labelValue(generator, 'DOC/CUIT:', _cleanText(customerDoc).trim());
      }
      if (customerAddress != null &&
          customerAddress.trim().isNotEmpty &&
          customerAddress.trim() != '---') {
        bytes += generator.text(
          'DOMICILIO: ${_cleanText(customerAddress).toUpperCase()}',
          styles: const PosStyles(align: PosAlign.left),
        );
      }
    }
    // ── Items ─────────────────────────────────────────────────────
    // Formato profesional estilo POS moderno:
    // Línea 1: [CANT x $PRECIO_UNIT]    [$SUBTOTAL]   (columnas izq/der)
    // Línea 2: NOMBRE DEL PRODUCTO      (nombre completo abajo, bold)
    bytes += generator.hr(ch: '-');

    int totalItemsQty = 0;
    final letterForItems = invoice?['voucher_letter']?.toString().toUpperCase() ?? 'B';
    final showIvaAliquot = invoice != null && (letterForItems == 'A' || letterForItems == 'B');

    double totalSavings = discountAmount;
    double totalTierSurcharge = 0.0;
    for (final item in items) {
      if (discountAmount <= 0.01) {
        totalSavings += item.discountSavings;
      }
      totalTierSurcharge += item.surchargeAmount;
      final isWeight = item.product.isSoldByWeight;
      final weightSuffix = item.product.effectiveAsciiReceiptUnitSuffix;
      final cantStr = isWeight
          ? '${item.quantity.toQty()} $weightSuffix'
          : (item.quantity % 1 == 0 ? '${item.quantity.toInt()}' : item.quantity.toQty());

      if (!isWeight) {
        totalItemsQty +=
            (item.quantity % 1 != 0) ? 1 : item.quantity.toInt();
      }

      final double price = item.unitPrice;
      final double subtotal = item.subtotal;

      final productName = _cleanText(item.effectiveDisplayName.toUpperCase());
      final customDetailsText = item.effectiveReceiptDetails(asciiOnly: true);
      final ivaRateVal = item.product.ivaRate;
      final ivaRateFormatted = ivaRateVal.truncateToDouble() == ivaRateVal
          ? ivaRateVal.toInt().toString()
          : ivaRateVal.toStringAsFixed(1);
      final aliquotTag = showIvaAliquot ? ' ($ivaRateFormatted)' : '';
      final unitPriceStr = '$cantStr x \$${_formatPrice(price)}$aliquotTag';
      final subtotalStr = '\$${_formatPrice(subtotal)}';

      // Línea 1: NOMBRE DEL PRODUCTO en negrita
      bytes += generator.text(
        productName,
        styles: const PosStyles(bold: true),
      );
      if (customDetailsText != null && customDetailsText.isNotEmpty) {
        bytes += generator.text(
          _cleanText('  * $customDetailsText'),
          styles: const PosStyles(align: PosAlign.left),
        );
      }
      if (item.hasDiscount) {
        final tag = item.hasActiveOffer
            ? item.offerBadgeLabel
            : (item.promotionalLabel != null &&
                    item.promotionalLabel!.trim().isNotEmpty
                ? item.promotionalLabel!.trim()
                : 'Descuento');
        final regPrice = item.effectiveRegularUnitPrice;
        final itemSav = item.discountSavings;
        final discLine = (regPrice > price + 0.01 && itemSav > 0.01)
            ? '($tag) Lista: \$${_formatPrice(regPrice)} (-\$${_formatPrice(itemSav)})'
            : '($tag)';
        bytes += generator.text(
          _cleanText(discLine),
          styles: const PosStyles(align: PosAlign.left),
        );
      }
      // Línea 2: [3 un x $1500    LEFT] [$4500 RIGHT]
      bytes += generator.row([
        PosColumn(
          text: unitPriceStr,
          width: 8,
          styles: const PosStyles(align: PosAlign.left),
        ),
        PosColumn(
          text: subtotalStr,
          width: 4,
          styles: const PosStyles(align: PosAlign.right, bold: true),
        ),
      ]);
    }
    bytes += generator.hr(ch: '=');

    // ── Resumen de Pago (Anti-Redundancia) ──────────────────────────
    final hasSavings = totalSavings > 0.01;
    final hasSurcharge = surchargeAmount > 0.01;
    final hasShipping = shippingCost > 0.01;
    final grandTotal = total + surchargeAmount;
    final hasTendered = tenderedAmount > 0.01;

    final effectivePerceptionAmount =
        _resolvePerceptionAmount(iibbPerceptionAmount, invoice);
    final effectivePerceptionRate =
        _resolvePerceptionRate(iibbPerceptionRate, invoice);
    final hasPerception = effectivePerceptionAmount > 0.01;
    final voucherLetter = invoice?['voucher_letter']?.toString().toUpperCase();
    final vType = int.tryParse(invoice?['voucher_type']?.toString() ?? '0') ?? 0;
    final isFacturaA = invoice != null &&
        (voucherLetter == 'A' || vType == 1 || vType == 2 || vType == 3);
    final isFacturaB = invoice != null &&
        (voucherLetter == 'B' || vType == 6 || vType == 7 || vType == 8);
    final bool isComplexPayment = paymentDetails.length > 1 ||
        hasSurcharge ||
        hasShipping ||
        hasPerception ||
        hasSavings ||
        isFacturaA;

    if (isComplexPayment) {
      // Caso 3: Venta Compleja (Múltiples métodos, Envío, Recargos, Ahorro, Percepciones o Factura A)
      if (hasSavings) {
        bytes += _labelValue(
            generator,
            'SUBTOTAL LISTA:',
            '\$${_formatPrice(total + totalSavings - totalTierSurcharge - shippingCost - effectivePerceptionAmount)}');
        final discTitle = (discountLabel != null && discountLabel.trim().isNotEmpty)
            ? '${discountLabel.replaceAll(RegExp(r'[^\w\s\/\-]'), '').trim().toUpperCase()}:'
            : 'AHORRO / DESCUENTO:';
        bytes += _labelValue(generator, discTitle, '-\$${_formatPrice(totalSavings)}');
        if (totalTierSurcharge > 0.01) {
          bytes += _labelValue(
              generator, 'RECARGO LISTA:', '+\$${_formatPrice(totalTierSurcharge)}');
        }
      } else if (!isFacturaA) {
        bytes += _labelValue(generator, 'SUBTOTAL:', '\$${_formatPrice(total - shippingCost - effectivePerceptionAmount)}');
      }

      if (isFacturaA) {
        final netAmount = invoice['net_amount'];
        final ivaAmount = invoice['iva_amount'];
        final net = double.tryParse(netAmount?.toString() ?? '') ?? 0.0;
        final iva = double.tryParse(ivaAmount?.toString() ?? '') ?? 0.0;
        double iva21 = 0.0;
        double iva105 = 0.0;
        double iva27 = 0.0;
        final rawBreakdown = invoice['iva_breakdown'];
        if (rawBreakdown is List && rawBreakdown.isNotEmpty) {
          for (final b in rawBreakdown) {
            if (b is Map) {
              final rawId = b['Id'] ?? b['id'] ?? b['iva_id'];
              final id = rawId is int ? rawId : int.tryParse(rawId?.toString() ?? '0') ?? 0;
              final imp = double.tryParse((b['Importe'] ?? b['importe'] ?? b['amount'] ?? 0).toString()) ?? 0.0;
              if (id == 4) {
                iva105 += imp;
              } else if (id == 5) {
                iva21 += imp;
              } else if (id == 6) {
                iva27 += imp;
              }
            }
          }
        } else if (items.isNotEmpty) {
          for (final it in items) {
            final sub = it.subtotal;
            final rate = it.product.ivaRate;
            if (sub > 0 && rate > 0) {
              final itemIva = sub - (sub / (1 + (rate / 100.0)));
              if ((rate - 10.5).abs() < 0.1) {
                iva105 += itemIva;
              } else if ((rate - 27.0).abs() < 0.1) {
                iva27 += itemIva;
              } else {
                iva21 += itemIva;
              }
            }
          }
        }
        final effectiveNet = net > 0
            ? net
            : (total - shippingCost - effectivePerceptionAmount - (iva > 0 ? iva : (iva21 + iva105 + iva27))).clamp(0.0, double.infinity);
        final effectiveIva = iva > 0 ? iva : (iva21 + iva105 + iva27);
        bytes += _labelValue(generator, 'Neto Gravado:', '\$${_formatPrice(effectiveNet)}');
        if (iva105 > 0 || iva27 > 0) {
          if (iva21 > 0) {
            bytes += _labelValue(generator, 'IVA 21%:', '\$${_formatPrice(iva21)}');
          }
          if (iva105 > 0) {
            bytes += _labelValue(generator, 'IVA 10.5%:', '\$${_formatPrice(iva105)}');
          }
          if (iva27 > 0) {
            bytes += _labelValue(generator, 'IVA 27%:', '\$${_formatPrice(iva27)}');
          }
        } else {
          bytes += _labelValue(generator, 'IVA 21%:', '\$${_formatPrice(effectiveIva)}');
        }
        final exemptAmt = double.tryParse(invoice['exempt_amount']?.toString() ?? '0') ?? 0.0;
        if (exemptAmt > 0) {
          bytes += _labelValue(generator, 'Importe Exento:', '\$${_formatPrice(exemptAmt)}');
        }
        if (hasPerception || settings.isIibbPerceptionAgent == true) {
          final pRateStr = (hasPerception && effectivePerceptionRate > 0)
              ? effectivePerceptionRate.toStringAsFixed(1)
              : '0.0';
          bytes += _labelValue(generator, 'PERCEPCION IIBB ($pRateStr%):', '\$${_formatPrice(effectivePerceptionAmount)}');
        }
      } else if (hasPerception) {
        final rateStr = effectivePerceptionRate > 0.01
            ? ' (${effectivePerceptionRate.toStringAsFixed(1)}%)'
            : '';
        bytes += _labelValue(generator, 'PERCEPCION IIBB$rateStr:', '\$${_formatPrice(effectivePerceptionAmount)}');
      }

      if (hasShipping) {
        bytes += _labelValue(generator, 'FLETE / ENVIO:', '\$${_formatPrice(shippingCost)}');
      }

      if (hasSurcharge) {
        bytes += _labelValue(generator, 'RECARGO BANCARIO:', '\$${_formatPrice(surchargeAmount)}');
      }

      bytes += generator.hr(ch: '-');
      bytes += _labelValue(generator, 'TOTAL COBRADO:', '\$${_formatPrice(grandTotal)}');
      bytes += generator.hr(ch: '-');

      if (paymentDetails.isNotEmpty) {
        for (final pd in paymentDetails) {
          final methodName = _cleanText((pd['name'] as String? ?? 'PAGO').toUpperCase());
          final methodAmt = (pd['amount'] as num?)?.toDouble() ?? 0.0;
          bytes += _labelValue(generator, methodName, '\$${_formatPrice(methodAmt)}');
        }
      } else {
        bytes += _labelValue(generator, _cleanText(paymentMethod.toUpperCase()), '\$${_formatPrice(grandTotal)}');
      }

      if (hasTendered && (paymentDetails.length <= 1 || changeAmount > 0.01)) {
        bytes += _labelValue(generator, 'EFECTIVO RECIBIDO:', '\$${_formatPrice(tenderedAmount)}');
        bytes += _labelValue(generator, 'SU VUELTO:', '\$${_formatPrice(changeAmount)}');
      }
    } else {
      // Casos 1 y 2: Venta Simple (Un solo pago, sin recargos)
      bytes += _labelValue(generator, 'TOTAL GENERAL:', '\$${_formatPrice(grandTotal)}');
      bytes += generator.hr(ch: '-');

      final singlePaymentName = paymentDetails.isNotEmpty
          ? _cleanText((paymentDetails.first['name'] as String? ?? 'PAGO').toUpperCase())
          : _cleanText(paymentMethod.toUpperCase());

      bytes += _labelValue(generator, 'PAGO EN:', singlePaymentName);

      // Si pagó con efectivo, mostramos siempre con cuánto abonó para control de caja.
      if (hasTendered && (paymentDetails.length <= 1 || changeAmount > 0.01)) {
        bytes += _labelValue(generator, 'EFECTIVO RECIBIDO:', '\$${_formatPrice(tenderedAmount)}');
        bytes += _labelValue(generator, 'SU VUELTO:', '\$${_formatPrice(changeAmount)}');
      }
    }

    bytes += generator.feed(1);

    if (invoice == null) {
      bytes += generator.row([
        PosColumn(
          text: 'UNIDADES VENDIDAS:',
          width: 9,
          styles: const PosStyles(bold: true),
        ),
        PosColumn(
          text: '$totalItemsQty',
          width: 3,
          styles: const PosStyles(align: PosAlign.right, bold: true),
        ),
      ]);
      bytes += generator.hr(ch: '-');

      // ── Código de barras del comprobante (sin número duplicado) ──
      if (receiptNumber != null && receiptNumber.isNotEmpty) {
        try {
          final cleanStringForBarcode = receiptNumber.replaceAll(RegExp(r'[^A-Z0-9\-\.\ \$\/\+\%]'), '');
          if (cleanStringForBarcode.isNotEmpty) {
            bytes += generator.barcode(
              Barcode.code39(cleanStringForBarcode.split('')),
              width: 2,
              height: 60,
              textPos: BarcodeText.none, // Suprime el *47* del hardware
            );
            // Texto legible limpio, sin asteriscos
            bytes += generator.text(
              cleanStringForBarcode,
              styles: const PosStyles(align: PosAlign.center),
            );
          }
        } catch (e) {
          debugPrint("Error imprimiendo Code39 barcode: $e");
        }
        bytes += generator.feed(1);
      }

      // ── Pie de ticket ──
      if (hasSavings) {
        bytes += generator.text(
          _cleanText('*** ¡USTED AHORRO: \$${_formatPrice(totalSavings)}! ***'),
          styles: const PosStyles(align: PosAlign.center, bold: true),
        );
        bytes += generator.feed(1);
      }

      final footerText = (settings.receiptFooterMessage != null &&
              settings.receiptFooterMessage!.trim().isNotEmpty)
          ? settings.receiptFooterMessage!.trim()
          : 'Gracias por su compra!';
      if (footerText.isNotEmpty) {
        bytes += generator.text(
          _cleanText(footerText),
          styles: const PosStyles(align: PosAlign.center, bold: true),
        );
        bytes += generator.feed(1);
      }
    } else {
      // FINDING-SALES-05: Transparencia Fiscal (RG 5614 Ley 27.743) para Factura B
      // Nota: El desglose de IVA e IIBB de Factura A ya se imprime en el bloque de cálculo superior antes de TOTAL COBRADO.
      final netAmount = invoice['net_amount'];
      final ivaAmount = invoice['iva_amount'];
      if (isFacturaB) {
        final explicitNet = double.tryParse(netAmount?.toString() ?? '') ?? 0.0;
        final explicitIva = double.tryParse(ivaAmount?.toString() ?? '') ?? 0.0;
        final baseTotal = total - shippingCost - effectivePerceptionAmount;
        double itemsIva = 0.0;
        bool hasItemsSub = false;
        for (final it in items) {
          if (it.subtotal > 0) {
            hasItemsSub = true;
            if (it.product.ivaRate > 0) {
              itemsIva += it.subtotal - (it.subtotal / (1 + (it.product.ivaRate / 100.0)));
            }
          }
        }
        final containedIva = explicitIva > 0
            ? explicitIva
            : (hasItemsSub ? itemsIva : (baseTotal > 0 ? (baseTotal - (baseTotal / 1.21)) : 0.0));
        final containedNet = explicitNet > 0
            ? explicitNet
            : (baseTotal - containedIva).clamp(0.0, double.infinity);
        bytes += generator.hr(ch: '-');
        bytes += generator.text(
          'Regimen Trans. Fiscal al Consumidor (Ley 27.743)',
          styles: const PosStyles(align: PosAlign.center, bold: true),
        );
        bytes += generator.text(
          'Precio s/imp: \$${_formatPrice(containedNet)} - IVA Contenido: \$${_formatPrice(containedIva)}',
          styles: PosStyles(
            align: PosAlign.center,
            fontType: targetPaperSize == PaperSize.mm58
                ? PosFontType.fontB
                : PosFontType.fontA,
          ),
        );
        bytes += _labelValue(generator, 'Otros Imp. Nac. Ind.:', '\$0');
        bytes += generator.hr(ch: '-');
      } else {
        bytes += generator.hr(ch: '-');
      }

      final cae = invoice['cae']?.toString() ?? '';
      final caeVto = _formatCaeExpiration(invoice['cae_expiration']);
      if (cae.isNotEmpty) {
        bytes += generator.text('CAE: $cae', styles: const PosStyles(align: PosAlign.center, bold: true));
        bytes += generator.text('VTO. CAE: $caeVto', styles: const PosStyles(align: PosAlign.center, bold: true));
        bytes += generator.feed(1);
      }

      final qrData = invoice['qr_data']?.toString();
      if (qrData != null && qrData.isNotEmpty) {
        try {
          bytes += generator.qrcode(
            qrData,
            size: targetPaperSize == PaperSize.mm58 ? QRSize.size3 : QRSize.size4,
            align: PosAlign.center,
          );
          bytes += generator.feed(1);
        } catch (e) {
          debugPrint('Error imprimiendo QR fiscal térmico: $e');
        }
      }
      bytes += generator.text(
        'Comprobante Autorizado por ARCA',
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }

    bytes += generator.feed(3);
    bytes += generator.cut();

    // ── Drawer Kick (apertura de gaveta si está habilitada en la terminal) ──
    if (localTerminal.autoOpenCashDrawer) {
      bytes += _drawerKickBytes(generator);
    }

      await _send(Uint8List.fromList(bytes));
    } finally {
      this.electronicInvoice = null;
    }
  }

  /// Imprime el SPLIT TICKET completo en el rollo térmico:
  /// Parte 1 → Comprobante de Venta (con flete)
  /// [corte parcial]
  /// Parte 2 → Orden de Retiro (lista de ítems sin precios + firmas)
  ///
  /// Equivalente térmico del "A4 Split" para usarse cuando
  /// el formato de impresora es 58mm o 80mm y se envía a logística.
  Future<void> printSplitTicket({
    required List<CartItem> items,
    required double total,
    required double shippingCost,
    required BusinessSettings settings,
    required LocalTerminalProvider localTerminal,
    required Map<String, dynamic> deliveryNote,
    List<Map<String, dynamic>> paymentDetails = const [],
    String? receiptNumber,
    String? deliveryNoteNumber,
    String? userName,
    String? cashierName,
    double surchargeAmount = 0.0,
    double discountAmount = 0.0,
    String? discountLabel,
    double tenderedAmount = 0.0,
    double changeAmount = 0.0,
    double iibbPerceptionAmount = 0.0,
    double iibbPerceptionRate = 0.0,
    DateTime? saleDate,
    String? customerName,
    String? customerDoc,
    String? customerAddress,
    String? paperSizeOverride,
    Map<String, dynamic>? electronicInvoice,
  }) async {
    final resolvedInvoice = electronicInvoice ?? this.electronicInvoice;
    try {
      if (localTerminal.printerConnection.toLowerCase() == 'none') return;
      if (config.connectionType == PrinterConnectionType.usb &&
          (config.comPort == null || config.comPort!.trim().isEmpty)) {
        return;
      }

      final profile = await _getProfile();
    PaperSize targetPaperSize = config.paperSize;
    if (paperSizeOverride != null) {
      if (paperSizeOverride == '80' || paperSizeOverride == '80mm') targetPaperSize = PaperSize.mm80;
      if (paperSizeOverride == '58' || paperSizeOverride == '58mm') targetPaperSize = PaperSize.mm58;
    }
    final generator = Generator(targetPaperSize, profile);
    List<int> bytes = [];

    // ═══════════════════════════════════════════════════════
    // PARTE 1: COMPROBANTE DE VENTA
    // ═══════════════════════════════════════════════════════
    bytes += generator.reset();
    bytes += generator.text(
      _cleanText(settings.companyName?.toUpperCase() ?? 'MI NEGOCIO'),
      styles: const PosStyles(bold: true, align: PosAlign.center, height: PosTextSize.size2, width: PosTextSize.size2),
    );
    bytes += generator.feed(1);
    if (settings.address != null && settings.address!.isNotEmpty) {
      bytes += generator.text(_cleanText(settings.address!), styles: const PosStyles(align: PosAlign.center));
    }
    if (settings.taxId != null && settings.taxId!.isNotEmpty) {
      bytes += generator.text('CUIT: ${_formatCuit(settings.taxId!)}', styles: const PosStyles(align: PosAlign.center, bold: true));
    }
    final invoice = resolvedInvoice;
    if (invoice != null) {
      final iibbStr = (settings.iibb != null && settings.iibb!.trim().isNotEmpty)
          ? settings.iibb!.trim()
          : 'Exento';
      final startDateStr = (settings.activityStartDate != null && settings.activityStartDate!.trim().isNotEmpty)
          ? settings.activityStartDate!.trim()
          : '';
      bytes += generator.text(_cleanText('Ing. Brutos: $iibbStr'), styles: const PosStyles(align: PosAlign.center));
      if (startDateStr.isNotEmpty) {
        bytes += generator.text(_cleanText('Inicio Act.: $startDateStr'), styles: const PosStyles(align: PosAlign.center));
      }
      final letter = invoice['voucher_letter']?.toString().toUpperCase() ?? 'B';
      bytes += generator.text(_resolveIssuerTaxCondition(settings, letter), styles: const PosStyles(align: PosAlign.center, bold: true));
    }
    bytes += generator.hr(ch: '=');
    if (invoice != null) {
      final letter = invoice['voucher_letter']?.toString().toUpperCase() ?? 'B';
      final defaultCode = letter == 'A' ? 1 : (letter == 'C' ? 11 : 6);
      final type = int.tryParse(invoice['voucher_type']?.toString() ?? '') ?? defaultCode;
      String voucherTitle = 'FACTURA';
      if (<int>[3, 8, 13].contains(type)) {
        voucherTitle = 'NOTA DE CREDITO';
      } else if (<int>[2, 7, 12].contains(type)) {
        voucherTitle = 'NOTA DE DEBITO';
      }
      final nro = _resolveCleanVoucherNumber(invoice, receiptNumber);
      bytes += generator.text(
        '$voucherTitle $letter N° $nro',
        styles: const PosStyles(
          align: PosAlign.center,
          bold: true,
          height: PosTextSize.size1,
          width: PosTextSize.size1,
        ),
      );
      bytes += generator.text('COD. ${type.toString().padLeft(3, '0')}', styles: const PosStyles(align: PosAlign.center, bold: true));
      final pv = invoice['point_of_sale']?.toString().padLeft(5, '0') ?? '00001';
      bytes += generator.text('PUNTO DE VENTA: $pv', styles: const PosStyles(align: PosAlign.center));
      if (<int>[3, 8, 13, 113].contains(type)) {
        final assocLabel = invoice['associated_voucher_label']?.toString() ??
            (invoice['associated_formatted_number'] != null
                ? 'Factura $letter Nro ${invoice['associated_formatted_number']}'
                : null);
        if (assocLabel != null && assocLabel.trim().isNotEmpty) {
          bytes += generator.text(
            'COMP. ASOC: ${_cleanText(assocLabel)}',
            styles: const PosStyles(align: PosAlign.center, bold: true),
          );
        }
      }
      final recName = (invoice['receiver_name']?.toString().trim().isNotEmpty == true)
          ? invoice['receiver_name'].toString()
          : (customerName?.trim().isNotEmpty == true ? customerName! : 'CONSUMIDOR FINAL');
      final recDoc = _resolveFiscalDoc(invoice, customerDoc);
      final recCond = _formatReceiverTaxCondition(invoice['receiver_tax_condition']?.toString(), letter);
      final recAddress = (invoice['receiver_address']?.toString() ?? customerAddress ?? '').trim();
      bytes += generator.text('CLIENTE: ${_cleanText(recName).toUpperCase()}', styles: const PosStyles(align: PosAlign.left));
      if (targetPaperSize == PaperSize.mm58) {
        bytes += generator.text('DOC: $recDoc', styles: const PosStyles(align: PosAlign.left));
        bytes += generator.text('IVA: ${_cleanText(recCond)}', styles: const PosStyles(align: PosAlign.left));
      } else {
        bytes += generator.text('DOC: $recDoc | IVA: ${_cleanText(recCond)}', styles: const PosStyles(align: PosAlign.left));
      }
      if (recAddress.isNotEmpty && recAddress != '---' && recAddress != '-') {
        bytes += generator.text('DOMICILIO: ${_cleanText(recAddress).toUpperCase()}', styles: const PosStyles(align: PosAlign.left));
      }
    } else {
      bytes += generator.text('COMPROBANTE DE VENTA', styles: const PosStyles(align: PosAlign.center, bold: true));
      bytes += generator.text('*** NO VALIDO COMO FACTURA ***', styles: const PosStyles(align: PosAlign.center, bold: true));
    }
    bytes += generator.hr(ch: '-');

    final effectiveDate = _resolveEffectiveDate(saleDate, invoice);
    bytes += _labelValue(generator, 'FECHA:', _formatDate(effectiveDate));
    if (invoice != null) {
      bytes += _labelValue(generator, 'CONCEPTO:', _resolveConceptLabel(invoice, items));
    }
    if (receiptNumber != null) {
      bytes += _labelValue(generator, 'TICKET Nro:', receiptNumber.padLeft(6, '0'));
    }
    if (userName != null) {
      bytes += _labelValue(generator, 'CAJERO:', _cleanText(userName).toUpperCase());
    }
    if (invoice == null) {
      final resolvedCust = (customerName != null && customerName.trim().isNotEmpty)
          ? _cleanText(customerName.trim()).toUpperCase()
          : 'CONSUMIDOR FINAL';
      if (resolvedCust.length > 16) {
        bytes += generator.text('CLIENTE: $resolvedCust',
            styles: PosStyles(
                align: PosAlign.left,
                bold: resolvedCust != 'CONSUMIDOR FINAL'));
      } else {
        bytes += _labelValue(generator, 'CLIENTE:', resolvedCust);
      }
      if (customerDoc != null &&
          customerDoc.trim().isNotEmpty &&
          customerDoc.trim() != '---') {
        bytes += _labelValue(generator, 'DOC/CUIT:', _cleanText(customerDoc).trim());
      }
      if (customerAddress != null &&
          customerAddress.trim().isNotEmpty &&
          customerAddress.trim() != '---') {
        bytes += generator.text(
          'DOMICILIO: ${_cleanText(customerAddress).toUpperCase()}',
          styles: const PosStyles(align: PosAlign.left),
        );
      }
    }
    bytes += generator.hr(ch: '-');

    int totalItemsQty = 0;
    final splitLetterForItems = invoice?['voucher_letter']?.toString().toUpperCase() ?? 'B';
    final splitShowIvaAliquot = invoice != null && (splitLetterForItems == 'A' || splitLetterForItems == 'B');
    double splitTotalSavings = discountAmount;
    double splitTotalTierSurcharge = 0.0;

    for (final item in items) {
      if (discountAmount <= 0.01) {
        splitTotalSavings += item.discountSavings;
      }
      splitTotalTierSurcharge += item.surchargeAmount;
      final isWeight = item.product.isSoldByWeight;
      final weightSuffix = item.product.effectiveAsciiReceiptUnitSuffix;
      final cantStr = isWeight
          ? '${item.quantity.toQty()} $weightSuffix'
          : (item.quantity % 1 == 0 ? '${item.quantity.toInt()}' : item.quantity.toQty());
      if (!isWeight) {
        totalItemsQty +=
            (item.quantity % 1 != 0) ? 1 : item.quantity.toInt();
      }

      final ivaRateVal = item.product.ivaRate;
      final ivaRateFormatted = ivaRateVal.truncateToDouble() == ivaRateVal
          ? ivaRateVal.toInt().toString()
          : ivaRateVal.toStringAsFixed(1);
      final aliquotTag = splitShowIvaAliquot ? ' ($ivaRateFormatted)' : '';
      bytes += generator.text(_cleanText(item.effectiveDisplayName.toUpperCase()), styles: const PosStyles(bold: true));
      final splitDetails = item.effectiveReceiptDetails(asciiOnly: true);
      if (splitDetails != null && splitDetails.isNotEmpty) {
        bytes += generator.text(
          _cleanText('  * $splitDetails'),
          styles: const PosStyles(align: PosAlign.left),
        );
      }
      if (item.hasDiscount) {
        final tag = item.hasActiveOffer
            ? item.offerBadgeLabel
            : (item.promotionalLabel != null &&
                    item.promotionalLabel!.trim().isNotEmpty
                ? item.promotionalLabel!.trim()
                : 'Descuento');
        final regPrice = item.effectiveRegularUnitPrice;
        final itemSav = item.discountSavings;
        final discLine = (regPrice > item.unitPrice + 0.01 && itemSav > 0.01)
            ? '($tag) Lista: \$${_formatPrice(regPrice)} (-\$${_formatPrice(itemSav)})'
            : '($tag)';
        bytes += generator.text(
          _cleanText(discLine),
          styles: const PosStyles(align: PosAlign.left),
        );
      }
      bytes += generator.row([
        PosColumn(text: '$cantStr x \$${_formatPrice(item.unitPrice)}$aliquotTag', width: 8),
        PosColumn(text: '\$${_formatPrice(item.subtotal)}', width: 4, styles: const PosStyles(align: PosAlign.right, bold: true)),
      ]);
    }
    bytes += generator.hr(ch: '=');

    final hasSplitSavings = splitTotalSavings > 0.01;
    final hasSurcharge = surchargeAmount > 0.01;
    final hasShipping = shippingCost > 0.01;
    final grandTotal = total + surchargeAmount;

    final effectivePerceptionAmount = _resolveEffectivePerceptionAmount(
      iibbPerceptionAmount,
      electronicInvoice,
    );
    final effectivePerceptionRate = _resolveEffectivePerceptionRate(
      iibbPerceptionRate,
      electronicInvoice,
    );
    final hasPerception = effectivePerceptionAmount > 0.01;
    final voucherLetter = invoice?['voucher_letter']?.toString().toUpperCase();
    final vType = int.tryParse(invoice?['voucher_type']?.toString() ?? '0') ?? 0;
    final isFacturaA = invoice != null &&
        (voucherLetter == 'A' || vType == 1 || vType == 2 || vType == 3);
    final isFacturaB = invoice != null &&
        (voucherLetter == 'B' || vType == 6 || vType == 7 || vType == 8);
    if (paymentDetails.length > 1 || hasSurcharge || hasShipping || hasPerception || hasSplitSavings || isFacturaA) {
      if (hasSplitSavings) {
        bytes += _labelValue(generator, 'SUBTOTAL LISTA:', '\$${_formatPrice(total + splitTotalSavings - splitTotalTierSurcharge - shippingCost - effectivePerceptionAmount)}');
        final discTitle = (discountLabel != null && discountLabel.trim().isNotEmpty)
            ? '${discountLabel.replaceAll(RegExp(r'[^\w\s\/\-]'), '').trim().toUpperCase()}:'
            : 'AHORRO / DESCUENTO:';
        bytes += _labelValue(generator, discTitle, '-\$${_formatPrice(splitTotalSavings)}');
        if (splitTotalTierSurcharge > 0.01) {
          bytes += _labelValue(generator, 'RECARGO LISTA:', '+\$${_formatPrice(splitTotalTierSurcharge)}');
        }
      } else if (!isFacturaA) {
        bytes += _labelValue(generator, 'SUBTOTAL:', '\$${_formatPrice(total - shippingCost - effectivePerceptionAmount)}');
      }
      if (isFacturaA) {
        final netAmount = invoice['net_amount'];
        final ivaAmount = invoice['iva_amount'];
        final net = double.tryParse(netAmount?.toString() ?? '') ?? 0.0;
        final iva = double.tryParse(ivaAmount?.toString() ?? '') ?? 0.0;
        double iva21 = 0.0;
        double iva105 = 0.0;
        double iva27 = 0.0;
        final rawBreakdown = invoice['iva_breakdown'];
        if (rawBreakdown is List && rawBreakdown.isNotEmpty) {
          for (final b in rawBreakdown) {
            if (b is Map) {
              final rawId = b['Id'] ?? b['id'] ?? b['iva_id'];
              final id = rawId is int ? rawId : int.tryParse(rawId?.toString() ?? '0') ?? 0;
              final imp = double.tryParse((b['Importe'] ?? b['importe'] ?? b['amount'] ?? 0).toString()) ?? 0.0;
              if (id == 4) {
                iva105 += imp;
              } else if (id == 5) {
                iva21 += imp;
              } else if (id == 6) {
                iva27 += imp;
              }
            }
          }
        } else if (items.isNotEmpty) {
          for (final it in items) {
            final sub = it.subtotal;
            final rate = it.product.ivaRate;
            if (sub > 0 && rate > 0) {
              final itemIva = sub - (sub / (1 + (rate / 100.0)));
              if ((rate - 10.5).abs() < 0.1) {
                iva105 += itemIva;
              } else if ((rate - 27.0).abs() < 0.1) {
                iva27 += itemIva;
              } else {
                iva21 += itemIva;
              }
            }
          }
        }
        final effectiveNet = net > 0
            ? net
            : (total - shippingCost - effectivePerceptionAmount - (iva > 0 ? iva : (iva21 + iva105 + iva27))).clamp(0.0, double.infinity);
        final effectiveIva = iva > 0 ? iva : (iva21 + iva105 + iva27);
        bytes += _labelValue(generator, 'Neto Gravado:', '\$${_formatPrice(effectiveNet)}');
        if (iva105 > 0 || iva27 > 0) {
          if (iva21 > 0) {
            bytes += _labelValue(generator, 'IVA 21%:', '\$${_formatPrice(iva21)}');
          }
          if (iva105 > 0) {
            bytes += _labelValue(generator, 'IVA 10.5%:', '\$${_formatPrice(iva105)}');
          }
          if (iva27 > 0) {
            bytes += _labelValue(generator, 'IVA 27%:', '\$${_formatPrice(iva27)}');
          }
        } else {
          bytes += _labelValue(generator, 'IVA 21%:', '\$${_formatPrice(effectiveIva)}');
        }
        final exemptAmt = double.tryParse(invoice['exempt_amount']?.toString() ?? '0') ?? 0.0;
        if (exemptAmt > 0) {
          bytes += _labelValue(generator, 'Importe Exento:', '\$${_formatPrice(exemptAmt)}');
        }
        if (hasPerception || settings.isIibbPerceptionAgent == true) {
          final pRateStr = (hasPerception && effectivePerceptionRate > 0)
              ? effectivePerceptionRate.toStringAsFixed(1)
              : '0.0';
          bytes += _labelValue(generator, 'PERCEPCION IIBB ($pRateStr%):', '\$${_formatPrice(effectivePerceptionAmount)}');
        }
      } else if (hasPerception) {
        final rateStr = effectivePerceptionRate > 0 ? ' (${effectivePerceptionRate.toStringAsFixed(1)}%)' : '';
        bytes += _labelValue(generator, 'PERCEPCION IIBB$rateStr:', '\$${_formatPrice(effectivePerceptionAmount)}');
      }
      if (hasShipping) bytes += _labelValue(generator, 'FLETE / ENVIO:', '\$${_formatPrice(shippingCost)}');
      if (hasSurcharge) bytes += _labelValue(generator, 'RECARGO:', '\$${_formatPrice(surchargeAmount)}');
      bytes += generator.hr(ch: '-');
      bytes += _labelValue(generator, 'TOTAL COBRADO:', '\$${_formatPrice(grandTotal)}');
      bytes += generator.hr(ch: '-');
      if (paymentDetails.isNotEmpty) {
        for (final pd in paymentDetails) {
          bytes += _labelValue(generator, _cleanText((pd['name'] as String? ?? 'PAGO').toUpperCase()), '\$${_formatPrice((pd['amount'] as num?)?.toDouble() ?? 0.0)}');
        }
      }
    } else {
      bytes += _labelValue(generator, 'TOTAL GENERAL:', '\$${_formatPrice(grandTotal)}');
      bytes += generator.hr(ch: '-');
      if (paymentDetails.isNotEmpty) {
        bytes += _labelValue(generator, 'PAGO EN:', _cleanText((paymentDetails.first['name'] as String? ?? 'PAGO').toUpperCase()));
      }
    }
    if (tenderedAmount > 0.01 && (paymentDetails.length <= 1 || changeAmount > 0.01)) {
      bytes += _labelValue(generator, 'EFECTIVO RECIBIDO:', '\$${_formatPrice(tenderedAmount)}');
      bytes += _labelValue(generator, 'SU VUELTO:', '\$${_formatPrice(changeAmount)}');
    }

    bytes += generator.feed(1);
    if (invoice != null) {
      // FINDING-SALES-05: Transparencia Fiscal (RG 5614 Ley 27.743) para Factura B
      // Nota: El desglose de IVA e IIBB de Factura A ya se imprime en el bloque de cálculo superior antes de TOTAL COBRADO.
      final netAmount = invoice['net_amount'];
      final ivaAmount = invoice['iva_amount'];
      if (isFacturaB) {
        final explicitNet = double.tryParse(netAmount?.toString() ?? '') ?? 0.0;
        final explicitIva = double.tryParse(ivaAmount?.toString() ?? '') ?? 0.0;
        final baseTotal = total - shippingCost - effectivePerceptionAmount;
        double itemsIva = 0.0;
        bool hasItemsSub = false;
        for (final it in items) {
          if (it.subtotal > 0) {
            hasItemsSub = true;
            if (it.product.ivaRate > 0) {
              itemsIva += it.subtotal - (it.subtotal / (1 + (it.product.ivaRate / 100.0)));
            }
          }
        }
        final containedIva = explicitIva > 0
            ? explicitIva
            : (hasItemsSub ? itemsIva : (baseTotal > 0 ? (baseTotal - (baseTotal / 1.21)) : 0.0));
        final containedNet = explicitNet > 0
            ? explicitNet
            : (baseTotal - containedIva).clamp(0.0, double.infinity);
        bytes += generator.hr(ch: '-');
        bytes += generator.text(
          'Regimen Trans. Fiscal al Consumidor (Ley 27.743)',
          styles: const PosStyles(align: PosAlign.center, bold: true),
        );
        bytes += generator.text(
          'Precio s/imp: \$${_formatPrice(containedNet)} - IVA Contenido: \$${_formatPrice(containedIva)}',
          styles: PosStyles(
            align: PosAlign.center,
            fontType: targetPaperSize == PaperSize.mm58
                ? PosFontType.fontB
                : PosFontType.fontA,
          ),
        );
        bytes += _labelValue(generator, 'Otros Imp. Nac. Ind.:', '\$0');
        bytes += generator.hr(ch: '-');
      } else {
        bytes += generator.hr(ch: '-');
      }

      final cae = invoice['cae']?.toString() ?? '';
      final caeVto = _formatCaeExpiration(invoice['cae_expiration']);
      if (cae.isNotEmpty) {
        bytes += generator.text('CAE: $cae', styles: const PosStyles(align: PosAlign.center, bold: true));
        bytes += generator.text('VTO. CAE: $caeVto', styles: const PosStyles(align: PosAlign.center, bold: true));
        bytes += generator.feed(1);
      }

      final qrData = invoice['qr_data']?.toString();
      if (qrData != null && qrData.isNotEmpty) {
        try {
          bytes += generator.qrcode(
            qrData,
            size: targetPaperSize == PaperSize.mm58 ? QRSize.size3 : QRSize.size4,
            align: PosAlign.center,
          );
          bytes += generator.feed(1);
        } catch (e) {
          debugPrint('Error imprimiendo QR fiscal térmico en split ticket: $e');
        }
      }
      bytes += generator.text(
        'Comprobante Autorizado por ARCA',
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    } else {
      bytes += generator.text('UNIDADES VENDIDAS: $totalItemsQty', styles: const PosStyles(bold: true));
      bytes += generator.hr(ch: '-');
      if (hasSplitSavings) {
        bytes += generator.text(
          _cleanText('*** ¡USTED AHORRO: \$${_formatPrice(splitTotalSavings)}! ***'),
          styles: const PosStyles(align: PosAlign.center, bold: true),
        );
        bytes += generator.feed(1);
      }
      final splitFooter = (settings.receiptFooterMessage != null &&
              settings.receiptFooterMessage!.trim().isNotEmpty)
          ? settings.receiptFooterMessage!.trim()
          : 'Gracias por su compra!';
      bytes += generator.text(
        _cleanText(splitFooter),
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }
    bytes += generator.feed(3);
    // Corte parcial entre los dos comprobantes
    bytes += generator.cut(mode: PosCutMode.partial);

    // ═══════════════════════════════════════════════════════
    // PARTE 2: ORDEN DE RETIRO / REMITO
    // ═══════════════════════════════════════════════════════
    final isSplit58 = targetPaperSize == PaperSize.mm58;
    final splitStatus =
        (deliveryNote['status'] ?? 'delivered').toString().toLowerCase();
    final isDeliveredSplit =
        splitStatus == 'delivered' || splitStatus == 'partial';
    bytes += generator.text(
      _cleanText(settings.companyName?.toUpperCase() ?? 'MI NEGOCIO'),
      styles: const PosStyles(bold: true, align: PosAlign.center, height: PosTextSize.size2, width: PosTextSize.size2),
    );
    bytes += generator.feed(1);
    bytes += generator.hr(ch: '=');
    bytes += generator.text(
      isDeliveredSplit
          ? 'REMITO - ENTREGA INMEDIATA'
          : 'ORDEN DE RETIRO / REMITO',
      styles: const PosStyles(align: PosAlign.center, bold: true),
    );
    bytes += generator.text(
      isSplit58 ? 'DOC. NO VALIDO COMO FACTURA' : 'DOCUMENTO NO VALIDO COMO FACTURA',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.hr(ch: '-');

    if (deliveryNoteNumber != null) {
      bytes += generator.text('REMITO Nro: ${deliveryNoteNumber.padLeft(6, '0')}', styles: const PosStyles(bold: true));
    }
    if (receiptNumber != null) {
      bytes += generator.text('VENTA ASOC: ${receiptNumber.padLeft(6, '0')}');
    }
    bytes += generator.text('FECHA: ${_formatDate(effectiveDate)}');
    final effectiveCustName = (customerName != null && customerName.isNotEmpty)
        ? customerName
        : invoice?['receiver_name']?.toString();
    if (effectiveCustName != null && effectiveCustName.isNotEmpty) {
      bytes += generator.text('CLIENTE: ${_cleanText(effectiveCustName).toUpperCase()}', styles: const PosStyles(bold: true));
    }
    bool isValidPrintableDoc(String? raw) {
      if (raw == null) return false;
      final t = raw.trim();
      return t.isNotEmpty &&
          t.toLowerCase() != 'null' &&
          t != '0' &&
          t != '---';
    }

    final effectiveCustDoc = isValidPrintableDoc(customerDoc)
        ? customerDoc!.trim()
        : (isValidPrintableDoc(invoice?['doc_number']?.toString())
            ? invoice!['doc_number'].toString().trim()
            : null);
    if (effectiveCustDoc != null) {
      bytes += generator.text('DOC / CUIT: ${_cleanText(effectiveCustDoc)}');
    }
    final deliveryAddress = deliveryNote['delivery_address'] ??
        deliveryNote['sale']?['delivery_address'] ??
        invoice?['receiver_address'] ??
        customerAddress;
    if (deliveryAddress != null && deliveryAddress.toString().trim().isNotEmpty) {
      bytes += generator.text('ENTREGA: ${_cleanText(deliveryAddress.toString()).toUpperCase()}', styles: const PosStyles(bold: true));
    }
    if (userName != null) {
      bytes += generator.text('VENDIO: ${_cleanText(userName).toUpperCase()}');
    }
    bytes += generator.hr(ch: '-');
    bytes += generator.text(
      isDeliveredSplit ? 'ARTICULOS ENTREGADOS:' : 'ARTICULOS A RETIRAR:',
      styles: const PosStyles(bold: true),
    );
    bytes += generator.hr(ch: '-');

    for (final item in items) {
      final isWeight = item.product.isSoldByWeight;
      final unitSuffix = item.product.effectiveAsciiReceiptUnitSuffix;
      final qtyStr = isWeight
          ? '${item.quantity.toQty()} $unitSuffix'
          : (item.quantity % 1 == 0
              ? '${item.quantity.toInt()} $unitSuffix'
              : '${item.quantity.toQty()} $unitSuffix');
      bytes += generator.row([
        PosColumn(text: _cleanText(item.effectiveDisplayName.toUpperCase()), width: 9, styles: const PosStyles(bold: true)),
        PosColumn(text: qtyStr, width: 3, styles: const PosStyles(align: PosAlign.right)),
      ]);
      final remDetails = item.effectiveReceiptDetails(asciiOnly: true);
      if (remDetails != null && remDetails.isNotEmpty) {
        bytes += generator.text(
          _cleanText('  * $remDetails'),
          styles: const PosStyles(align: PosAlign.left),
        );
      }
    }

    bytes += generator.hr(ch: '=');
    bytes += generator.feed(1);
    bytes += generator.text('FIRMA DESPACHANTE:', styles: const PosStyles(align: PosAlign.left));
    bytes += generator.feed(3);
    bytes += generator.text(
      isSplit58 ? '______________________________' : '________________________________________',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.feed(2);
    bytes += generator.text('FIRMA CLIENTE / RETIRA:', styles: const PosStyles(align: PosAlign.left));
    bytes += generator.feed(3);
    bytes += generator.text(
      isSplit58 ? '______________________________' : '________________________________________',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.feed(3);
    bytes += generator.cut();

    if (localTerminal.autoOpenCashDrawer) {
      bytes += _drawerKickBytes(generator);
    }

      await _send(Uint8List.fromList(bytes));
    } finally {
      this.electronicInvoice = null;
    }
  }


  Future<void> printDeliveryNoteTicket({
    required Map<String, dynamic> note,
    required List<Map<String, dynamic>> deliveredItemsData,
    required BusinessSettings settings,
    required LocalTerminalProvider localTerminal,
    String? customerName,
    String? vendorName,
    String? dispatcherName,
    bool isReprint = false,
    String? paperSizeOverride,
  }) async {
    await reconfigure(localTerminal);
    if (localTerminal.printerConnection.toLowerCase() == 'none') return;
    if (config.connectionType == PrinterConnectionType.usb && (config.comPort == null || config.comPort!.trim().isEmpty)) return;

    final profile = await _getProfile();
    final effectivePaperSize = paperSizeOverride != null
        ? (paperSizeOverride.contains('58') ? PaperSize.mm58 : PaperSize.mm80)
        : config.paperSize;
    final generator = Generator(effectivePaperSize, profile);
    final is58mm = effectivePaperSize == PaperSize.mm58;
    List<int> bytes = [];

    final now = DateTime.now().toLocal();
    final double totalDeliveredNow = deliveredItemsData.fold(0.0, (sum, item) {
      final val = item['delivered_now'];
      return sum + (val is double ? val : (val as num?)?.toDouble() ?? 0.0);
    });
    final noteStatus = note['status']?.toString() ?? 'pending';
    String docTitle;
    String docCode;

    if (isReprint) {
      if (noteStatus == 'pending') {
        docTitle = 'ORDEN DE RETIRO';
        docCode = 'ORD';
      } else if (noteStatus == 'partial') {
        docTitle = 'REMITO DE DESPACHO PARCIAL';
        docCode = 'REM';
      } else {
        docTitle = 'REMITO DE DESPACHO';
        docCode = 'REM';
      }
    } else {
      docTitle = totalDeliveredNow > 0 ? 'REMITO DE DESPACHO' : 'ORDEN DE RETIRO';
      docCode = totalDeliveredNow > 0 ? 'REM' : 'ORD';
    }
    final String remNum = note['id'].toString().padLeft(6, '0');

    // ── Función local para construir el cuerpo del remito (reutilizable en ambas copias) ──
    List<int> buildRemitoBody(Generator gen, {required String copyLabel}) {
      List<int> b = [];
      b += gen.reset();
      b += gen.text(
        _cleanText(settings.companyName?.toUpperCase() ?? 'MI NEGOCIO'),
        styles: const PosStyles(bold: true, align: PosAlign.center, height: PosTextSize.size2, width: PosTextSize.size2),
      );
      b += gen.feed(1);
      if (settings.address != null && settings.address!.isNotEmpty) {
        b += gen.text(_cleanText(settings.address!), styles: const PosStyles(align: PosAlign.center));
      }
      if (settings.taxId != null && settings.taxId!.isNotEmpty) {
        b += gen.text('CUIT: ${settings.taxId}', styles: const PosStyles(align: PosAlign.center, bold: true));
      }
      b += gen.hr(ch: '=');
      b += gen.text(_cleanText(docTitle), styles: const PosStyles(align: PosAlign.center, bold: true));
      b += gen.text('[ $copyLabel ]', styles: const PosStyles(align: PosAlign.center));
      b += gen.text(
        is58mm ? 'DOC. NO VALIDO COMO FACTURA' : 'DOCUMENTO NO VALIDO COMO FACTURA',
        styles: const PosStyles(align: PosAlign.center),
      );
      b += gen.hr(ch: '-');

      b += gen.text('$docCode Nro: $remNum', styles: const PosStyles(bold: true));
      b += gen.text('FECHA: ${_formatDate(now)}');
      if (customerName != null && customerName.isNotEmpty) {
        b += gen.text('CLIENTE: ${_cleanText(customerName).toUpperCase()}', styles: const PosStyles(bold: true));
      }
      final deliveryAddress = note['sale']?['delivery_address'];
      if (deliveryAddress != null && deliveryAddress.toString().trim().isNotEmpty) {
        b += gen.text('ENTREGA: ${_cleanText(deliveryAddress.toString()).toUpperCase()}', styles: const PosStyles(bold: true));
      }
      b += gen.hr(ch: '-');

      if (vendorName != null) b += gen.text('VENDIO: ${_cleanText(vendorName).toUpperCase()}');
      if (dispatcherName != null) b += gen.text('DESPACHO: ${_cleanText(dispatcherName).toUpperCase()}');
      b += gen.hr(ch: '-');

      for (final deliveredData in deliveredItemsData) {
        final item = (note['items'] as List).firstWhere((i) => i['id'] == deliveredData['id'], orElse: () => null);
        if (item == null) continue;

        final pres = DeliveryNotePdfService.resolveItemPresentation(
          Map<String, dynamic>.from(item as Map),
          sale: note['sale'] is Map
              ? Map<String, dynamic>.from(note['sale'] as Map)
              : null,
          businessSettings: settings,
          asciiOnly: true,
        );
        final productName = _cleanText(pres.displayName.toUpperCase());
        final purchased = double.parse(item['quantity_purchased'].toString());
        final deliveredBefore = double.parse(item['quantity_delivered'].toString());
        final deliveredNow = (deliveredData['delivered_now'] as num).toDouble();

        final remaining = isReprint
            ? purchased - deliveredNow // Si es reimpresión, deliveredNow ya contiene todo lo entregado
            : purchased - (deliveredBefore + deliveredNow);

        final actionLabel = isReprint ? 'Entregado' : 'Entregando';

        b += gen.text(productName, styles: const PosStyles(bold: true));
        if (pres.details != null && pres.details!.isNotEmpty) {
          b += gen.text(_cleanText(pres.details!));
        }
        b += gen.row([
          PosColumn(text: '$actionLabel: ${deliveredNow.toQty()} ${pres.unitLabel}', width: 6),
          PosColumn(text: 'Saldo: ${remaining.toQty()} ${pres.unitLabel}', width: 6, styles: const PosStyles(align: PosAlign.right, bold: true)),
        ]);
        b += gen.feed(1);
      }

      b += gen.hr(ch: '=');

      // Código de barras para escanear en el galpón
      final barcodeData = '$docCode$remNum';
      try {
        b += gen.barcode(
          Barcode.code39(barcodeData.split('')),
          width: 2, height: 70, textPos: BarcodeText.none,
        );
        b += gen.text(barcodeData, styles: const PosStyles(align: PosAlign.center, bold: true));
      } catch (e) {
        debugPrint('Error imprimiendo barcode remito: $e');
      }

      return b;
    }

    // ═══════════════════════════════════════════════
    // COPIA 1: PARA EL CLIENTE (sin firma)
    // ═══════════════════════════════════════════════
    bytes += buildRemitoBody(generator, copyLabel: 'COPIA CLIENTE');
    bytes += generator.feed(3);
    bytes += generator.cut(mode: PosCutMode.partial); // Corte parcial entre copias

    // ═══════════════════════════════════════════════
    // COPIA 2: PARA EL DESPACHANTE (con firma del cliente)
    // ═══════════════════════════════════════════════
    bytes += buildRemitoBody(generator, copyLabel: 'COPIA DESPACHANTE - ORIGINAL');
    bytes += generator.feed(1);
    bytes += generator.text(
      is58mm ? 'FIRMA CONFORMIDAD CLIENTE:' : 'FIRMA CONFORMIDAD DEL CLIENTE:',
      styles: const PosStyles(align: PosAlign.left, bold: true),
    );
    bytes += generator.feed(3);
    bytes += generator.text(
      is58mm ? '______________________________' : '________________________________________',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.feed(1);
    bytes += generator.text(
      is58mm ? 'Aclaracion: __________________' : 'Aclaracion: ____________________________',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.feed(1);
    bytes += generator.text(
      is58mm ? 'DNI / CUIT: __________________' : 'DNI / CUIT: ____________________________',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.feed(3);
    bytes += generator.cut();

    await _send(Uint8List.fromList(bytes));
  }


  /// Imprime el comprobante de Cierre Z (Auditoría del turno).
  Future<void> printLabel(Product product) async {
    try {
      final profile = await CapabilityProfile.load();
      final generator = Generator(config.paperSize, profile);
      List<int> bytes = [];

      bytes += generator.setStyles(const PosStyles(align: PosAlign.center));
      bytes += generator.text(product.name, styles: const PosStyles(bold: true, height: PosTextSize.size2, width: PosTextSize.size2));
      bytes += generator.feed(1);
      
      final priceStr = '\$ ${_formatPrice(product.sellingPrice)}';
      bytes += generator.text(priceStr, styles: const PosStyles(bold: true, height: PosTextSize.size3, width: PosTextSize.size3));
      bytes += generator.feed(1);

      if (product.barcode != null && product.barcode!.isNotEmpty) {
        final cleanBarcode = product.barcode!.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9\-\.\ \$\/\+\%]'), '');
        if (cleanBarcode.isNotEmpty) {
          bytes += generator.barcode(Barcode.code39(cleanBarcode.split('')), width: 2, height: 60, textPos: BarcodeText.none);
          bytes += generator.text(cleanBarcode, styles: const PosStyles(align: PosAlign.center));
        } else {
          bytes += generator.text(product.barcode!, styles: const PosStyles(align: PosAlign.center));
        }
      }
      bytes += generator.feed(2);
      bytes += generator.cut();

      await _send(Uint8List.fromList(bytes));
    } catch (e) {
      debugPrint('Error en printLabel: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════
  //  COMPROBANTE DE CAJA (Gastos, Retiros, Ingresos genéricos)
  // ══════════════════════════════════════════════════════════════════

  /// Imprime un comprobante de movimiento de caja genérico.
  /// Incluye: tipo, categoría, pagos, firma conforme y drawer kick.
  Future<void> printCashMovementTicket({
    required String type,
    required String category,
    required double totalAmount,
    required List<Map<String, dynamic>> payments,
    required BusinessSettings settings,
    required LocalTerminalProvider localTerminal,
    List<int> movementIds = const [],
    String? description,
    String? receiptNumber,
    String? cashierName,
    bool openDrawer = true,
    PaperSize? paperSizeOverride,
  }) async {
    await reconfigure(localTerminal);
    if (localTerminal.printerConnection.toLowerCase() == 'none') {
      return;
    }
    if (config.connectionType == PrinterConnectionType.usb &&
        (config.comPort == null || config.comPort!.trim().isEmpty)) {
      return;
    }

    final profile = await _getProfile();
    final generator = Generator(paperSizeOverride ?? config.paperSize, profile);
    List<int> bytes = [];

    bytes += generator.reset();

    // ── Encabezado del negocio ──
    bytes += generator.text(
      _cleanText(settings.companyName?.toUpperCase() ?? 'MI NEGOCIO'),
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    );
    bytes += generator.feed(1);

    if (settings.address != null && settings.address!.isNotEmpty) {
      bytes += generator.text(
        _cleanText(settings.address!),
        styles: const PosStyles(align: PosAlign.center),
      );
    }
    if (settings.taxId != null && settings.taxId!.isNotEmpty) {
      bytes += generator.text(
        'CUIT: ${_formatCuit(settings.taxId!)}',
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }
    bytes += generator.hr(ch: '=');

    // ── Título del comprobante ──
    final String titulo;
    switch (type) {
      case 'withdrawal':
        titulo = 'COMPROBANTE DE RETIRO';
        break;
      case 'deposit':
        titulo = 'COMPROBANTE DE INGRESO';
        break;
      default:
        titulo = 'COMPROBANTE DE GASTO';
    }

    bytes += generator.text(
      titulo,
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
        height: PosTextSize.size1,
        width: PosTextSize.size2,
      ),
    );
    bytes += generator.hr(ch: '-');

    // ── Fecha, Nº de comprobante, cajero ──
    final now = DateTime.now();
    bytes += generator.text(
      'FECHA: ${_formatDate(now)}',
      styles: const PosStyles(bold: true, align: PosAlign.left),
    );

    if (movementIds.isNotEmpty) {
      final idStr = movementIds.length == 1
          ? 'MOV-${movementIds.first.toString().padLeft(6, '0')}'
          : 'MOV-${movementIds.first.toString().padLeft(6, '0')}/${movementIds.last.toString().padLeft(6, '0')}';
      bytes += generator.text(
        'N$idStr',
        styles: const PosStyles(bold: true, align: PosAlign.right),
      );
    }

    if (cashierName != null) {
      bytes += generator.text(
        'CAJERO: ${_cleanText(cashierName).toUpperCase()}',
        styles: const PosStyles(align: PosAlign.left),
      );
    }
    bytes += generator.hr(ch: '-');

    // ── Categoría y descripción ──
    bytes += _labelValue(generator, 'CATEGORIA:', _cleanText(category.toUpperCase()));

    if (description != null && description.isNotEmpty) {
      bytes += generator.text(
        'DETALLE: ${_cleanText(description)}',
        styles: const PosStyles(align: PosAlign.left),
      );
    }

    if (receiptNumber != null && receiptNumber.isNotEmpty) {
      bytes += _labelValue(generator, 'COMPROBANTE:', receiptNumber);
    }

    // ── Desglose de pagos ──
    if (payments.length == 1) {
      final methodName = _cleanText(_mapPaymentMethod(
        payments.first['payment_method'] as String? ?? 'cash',
        fundingSource: payments.first['funding_source'] as String?,
      ));
      bytes += _labelValue(generator, 'MEDIO DE PAGO:', methodName);
    } else if (payments.length > 1) {
      bytes += generator.hr(ch: '-');
      bytes += generator.text('DESGLOSE DE PAGOS:', styles: const PosStyles(bold: true));
      for (final p in payments) {
        final methodName = _cleanText(_mapPaymentMethod(
          p['payment_method'] as String? ?? 'cash',
          fundingSource: p['funding_source'] as String?,
        ));
        final amount = (p['amount'] as num?)?.toDouble() ?? 0.0;
        bytes += _labelValue(generator, methodName, '\$${_formatPrice(amount)}');
      }
    }

    // ── Total ──
    bytes += generator.hr(ch: '=');
    bytes += generator.row([
      PosColumn(
        text: type == 'deposit' ? 'TOTAL INGRESO:' : 'TOTAL EGRESO:',
        width: 7,
        styles: const PosStyles(bold: true, height: PosTextSize.size2),
      ),
      PosColumn(
        text: '\$${_formatPrice(totalAmount)}',
        width: 5,
        styles: const PosStyles(
          align: PosAlign.right,
          bold: true,
          height: PosTextSize.size2,
        ),
      ),
    ]);

    // ── Espacio para firmas ──
    bytes += generator.feed(2);
    bytes += generator.hr(ch: '.');
    bytes += generator.text(
      'Firma quien entrega',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.feed(2);
    bytes += generator.hr(ch: '.');
    bytes += generator.text(
      'Firma quien recibe',
      styles: const PosStyles(align: PosAlign.center),
    );

    bytes += generator.feed(2);
    bytes += generator.text(
      '*** DOCUMENTO NO FISCAL ***',
      styles: const PosStyles(align: PosAlign.center, bold: true),
    );

    bytes += generator.feed(3);
    bytes += generator.cut();

    // ── Drawer Kick ──
    if (openDrawer && localTerminal.autoOpenCashDrawer) {
      bytes += _drawerKickBytes(generator);
    }

    await _send(Uint8List.fromList(bytes));
  }

  // ══════════════════════════════════════════════════════════════════
  //  COMPROBANTE DE PAGO A PROVEEDOR
  // ══════════════════════════════════════════════════════════════════

  /// Imprime un comprobante de pago/cobro a proveedor con saldos.
  Future<void> printSupplierStatementTicket({
    required String supplierName,
    required double currentBalance,
    required BusinessSettings settings,
    required LocalTerminalProvider localTerminal,
    String? supplierCuit,
    PaperSize? paperSizeOverride,
  }) async {
    await reconfigure(localTerminal);
    if (localTerminal.printerConnection.toLowerCase() == 'none') {
      return;
    }
    if (config.connectionType == PrinterConnectionType.usb &&
        (config.comPort == null || config.comPort!.trim().isEmpty)) {
      return;
    }

    final profile = await _getProfile();
    final generator = Generator(paperSizeOverride ?? config.paperSize, profile);
    List<int> bytes = [];

    bytes += generator.reset();

    // ── Encabezado ──
    bytes += generator.text(
      _cleanText(settings.companyName?.toUpperCase() ?? 'MI NEGOCIO'),
      styles: const PosStyles(bold: true, align: PosAlign.center, height: PosTextSize.size2, width: PosTextSize.size2),
    );
    bytes += generator.feed(1);
    bytes += generator.hr(ch: '=');

    bytes += generator.text('ESTADO DE CUENTA', styles: const PosStyles(align: PosAlign.center, bold: true, height: PosTextSize.size1, width: PosTextSize.size2));
    bytes += generator.hr(ch: '-');

    bytes += generator.text('PROVEEDOR: ${_cleanText(supplierName)}', styles: const PosStyles(bold: true));
    if (supplierCuit != null && supplierCuit.isNotEmpty) {
      bytes += generator.text('CUIT: $supplierCuit');
    }
    bytes += generator.text('FECHA: ${_formatDate(DateTime.now())}');
    
    bytes += generator.feed(1);
    bytes += generator.text('SALDO ACTUAL:', styles: const PosStyles(bold: true));
    
    final balanceText = currentBalance < 0 ? 'A FAVOR: \$${currentBalance.abs().toCurrency()}' : 'DEUDA: \$${currentBalance.toCurrency()}';
    bytes += generator.text(
      balanceText,
      styles: const PosStyles(align: PosAlign.center, bold: true, height: PosTextSize.size2, width: PosTextSize.size2),
    );

    bytes += generator.feed(1);
    bytes += generator.hr(ch: '=');
    bytes += generator.feed(2);
    bytes += generator.cut();

    await _send(Uint8List.fromList(bytes));
  }

  Future<void> printSupplierPaymentTicket({
    required String type,
    required String supplierName,
    required double totalAmount,
    double? balanceBefore,
    required List<Map<String, dynamic>> payments,
    required BusinessSettings settings,
    required LocalTerminalProvider localTerminal,
    List<int> movementIds = const [],
    String? supplierCuit,
    String? description,
    String? receiptNumber,
    String? cashierName,
    bool openDrawer = true,
    PaperSize? paperSizeOverride,
  }) async {
    await reconfigure(localTerminal);
    if (localTerminal.printerConnection.toLowerCase() == 'none') {
      return;
    }
    if (config.connectionType == PrinterConnectionType.usb &&
        (config.comPort == null || config.comPort!.trim().isEmpty)) {
      return;
    }

    final profile = await _getProfile();
    final generator = Generator(paperSizeOverride ?? config.paperSize, profile);
    List<int> bytes = [];

    bytes += generator.reset();

    // ── Encabezado del negocio ──
    bytes += generator.text(
      _cleanText(settings.companyName?.toUpperCase() ?? 'MI NEGOCIO'),
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    );
    bytes += generator.feed(1);

    if (settings.taxId != null && settings.taxId!.isNotEmpty) {
      bytes += generator.text(
        'CUIT: ${_formatCuit(settings.taxId!)}',
        styles: const PosStyles(align: PosAlign.center, bold: true),
      );
    }
    bytes += generator.hr(ch: '=');

    // ── Título ──
    final titulo = type == 'deposit'
        ? 'COBRO DE SALDO A FAVOR'
        : 'PAGO A PROVEEDOR';

    bytes += generator.text(
      titulo,
      styles: const PosStyles(
        align: PosAlign.center,
        bold: true,
        height: PosTextSize.size1,
        width: PosTextSize.size2,
      ),
    );
    bytes += generator.hr(ch: '-');

    // ── Fecha y número ──
    final now = DateTime.now();
    bytes += generator.text(
      'FECHA: ${_formatDate(now)}',
      styles: const PosStyles(bold: true),
    );

    if (movementIds.isNotEmpty) {
      final idStr = movementIds.length == 1
          ? 'MOV-${movementIds.first.toString().padLeft(6, '0')}'
          : 'MOV-${movementIds.first.toString().padLeft(6, '0')}/${movementIds.last.toString().padLeft(6, '0')}';
      bytes += generator.text(
        'N$idStr',
        styles: const PosStyles(bold: true, align: PosAlign.right),
      );
    }

    if (cashierName != null) {
      bytes += generator.text(
        'CAJERO: ${_cleanText(cashierName).toUpperCase()}',
      );
    }
    bytes += generator.hr(ch: '-');

    // ── Datos del proveedor ──
    bytes += generator.text(
      'PROVEEDOR:',
      styles: const PosStyles(bold: true),
    );
    bytes += generator.text(
      _cleanText(supplierName.toUpperCase()),
      styles: const PosStyles(
        bold: true,
        height: PosTextSize.size2,
      ),
    );
    if (supplierCuit != null && supplierCuit.isNotEmpty) {
      bytes += generator.text('CUIT: $supplierCuit');
    }

    if (description != null && description.isNotEmpty) {
      bytes += generator.text('DETALLE: ${_cleanText(description)}');
    }
    if (receiptNumber != null && receiptNumber.isNotEmpty) {
      bytes += _labelValue(generator, 'COMPROBANTE:', receiptNumber);
    }

    // ── Desglose de pagos ──
    if (payments.length == 1) {
      final methodName = _cleanText(_mapPaymentMethod(
        payments.first['payment_method'] as String? ?? 'cash',
        fundingSource: payments.first['funding_source'] as String?,
      ));
      bytes += _labelValue(generator, 'MEDIO DE PAGO:', methodName);
    } else if (payments.length > 1) {
      bytes += generator.hr(ch: '-');
      bytes += generator.text('DESGLOSE DE PAGOS:', styles: const PosStyles(bold: true));
      for (final p in payments) {
        final methodName = _cleanText(_mapPaymentMethod(
          p['payment_method'] as String? ?? 'cash',
          fundingSource: p['funding_source'] as String?,
        ));
        final amount = (p['amount'] as num?)?.toDouble() ?? 0.0;
        bytes += _labelValue(generator, methodName, '\$${_formatPrice(amount)}');
      }
    }

    // ── Total abonado ──
    bytes += generator.hr(ch: '=');
    bytes += generator.row([
      PosColumn(
        text: type == 'deposit' ? 'TOTAL COBRADO:' : 'TOTAL ABONADO:',
        width: 7,
        styles: const PosStyles(bold: true, height: PosTextSize.size2),
      ),
      PosColumn(
        text: '\$${_formatPrice(totalAmount)}',
        width: 5,
        styles: const PosStyles(
          align: PosAlign.right,
          bold: true,
          height: PosTextSize.size2,
        ),
      ),
    ]);

    // ── Estado de cuenta ──
    if (balanceBefore != null) {
      bytes += generator.hr(ch: '-');
      bytes += generator.text(
        'ESTADO DE CUENTA:',
        styles: const PosStyles(bold: true),
      );

      final isExpense = type == 'expense' || type == 'supplier_payment';
      final balanceAfter = isExpense
          ? balanceBefore - totalAmount
          : balanceBefore + totalAmount;

      bytes += _labelValue(generator, 'SALDO ANTERIOR:', '\$${_formatPrice(balanceBefore.abs())}');
      bytes += _labelValue(generator, isExpense ? 'ABONADO:' : 'DEUDA GENERADA:', '${isExpense ? '-' : '+'}\$${_formatPrice(totalAmount)}');
      bytes += generator.hr(ch: '-');

      final balanceLabel = balanceAfter > 0
          ? 'DEUDA RESTANTE:'
          : (balanceAfter < 0 ? 'SALDO A FAVOR:' : 'CUENTA AL DIA');
      bytes += _labelValue(generator, balanceLabel, '\$${_formatPrice(balanceAfter.abs())}');
    }

    // ── Espacio para firma del proveedor ──
    bytes += generator.feed(2);
    bytes += generator.hr(ch: '.');
    bytes += generator.text(
      'Firma del Proveedor',
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.feed(2);
    bytes += generator.hr(ch: '.');
    bytes += generator.text(
      'Firma del Responsable',
      styles: const PosStyles(align: PosAlign.center),
    );

    bytes += generator.feed(2);
    bytes += generator.text(
      '*** DOCUMENTO NO FISCAL ***',
      styles: const PosStyles(align: PosAlign.center, bold: true),
    );

    bytes += generator.feed(3);
    bytes += generator.cut();

    if (openDrawer && localTerminal.autoOpenCashDrawer) {
      bytes += _drawerKickBytes(generator);
    }

    await _send(Uint8List.fromList(bytes));
  }

  /// Mapea los valores internos del método de pago a texto legible en español.
  String _mapPaymentMethod(String method, {String? fundingSource}) {
    final bool isOwner = fundingSource == 'owner_funds' || method.toLowerCase() == 'owner_funds';
    switch (method.toLowerCase()) {
      case 'cash':
      case 'owner_funds':
        return isOwner ? 'EFECTIVO (BOLSILLO)' : 'EFECTIVO (CAJA)';
      case 'transfer':
        return isOwner ? 'TRANSF. (BOLSILLO)' : 'TRANSFERENCIA';
      case 'card':
        return isOwner ? 'TARJETA (BOLSILLO)' : 'TARJETA';
      case 'check':
        return 'CHEQUE';
      default:
        return method.toUpperCase();
    }
  }

  Future<void> printZCloseTicket({
    required CashRegisterShift shift,
    required BusinessSettings settings, // Info visual
    required LocalTerminalProvider localTerminal,
    required bool isPremium,
  }) async {
    if (localTerminal.printerConnection.toLowerCase() == 'none') return;
    
    final profile = await _getProfile();
    final generator = Generator(config.paperSize, profile);
    List<int> bytes = [];

    bytes += generator.reset();
    bytes += generator.text(
      _cleanText(settings.companyName?.toUpperCase() ?? 'MI NEGOCIO'),
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    );
    bytes += generator.text(
      _cleanText('=== CIERRE Z ==='),
      styles: const PosStyles(align: PosAlign.center, bold: true),
    );
    bytes += generator.hr();

    final closedAt = shift.closedAt ?? DateTime.now();
    bytes += generator.row([
      PosColumn(text: 'Apertura:', width: 6),
      PosColumn(
        text: _formatDate(shift.openedAt),
        width: 6,
        styles: const PosStyles(align: PosAlign.right),
      ),
    ]);
    bytes += generator.row([
      PosColumn(text: 'Cierre:', width: 6),
      PosColumn(
        text: _formatDate(closedAt),
        width: 6,
        styles: const PosStyles(align: PosAlign.right),
      ),
    ]);
    bytes += generator.hr();

    bytes += generator.text(
      _cleanText('RESUMEN DEL TURNO'),
      styles: const PosStyles(bold: true),
    );
    bytes += generator.hr(ch: '-');
    const currency = '\$';
    
    bytes += _labelValue(
      generator,
      'Fondo inicial:',
      '$currency${shift.openingBalance.toCurrency()}',
    );
    bytes += _labelValue(
      generator,
      'Ventas en Efectivo:',
      '$currency${(shift.cashSales ?? 0.0).toCurrency()}',
    );
    if (isPremium || (shift.totalDeposits ?? 0) > 0) {
      bytes += _labelValue(
        generator,
        'Ingresos Extra:',
        '$currency${(shift.totalDeposits ?? 0.0).toCurrency()}',
      );
    }
    if (isPremium || (shift.totalExpenses ?? 0) > 0) {
      bytes += _labelValue(
        generator,
        'Gastos (Salida):',
        '-$currency${(shift.totalExpenses ?? 0.0).toCurrency()}',
      );
    }
    if (isPremium || (shift.totalWithdrawals ?? 0) > 0) {
      bytes += _labelValue(
        generator,
        'Retiros Dueño:',
        '-$currency${(shift.totalWithdrawals ?? 0.0).toCurrency()}',
      );
    }
    if (isPremium || (shift.totalSupplierPayments ?? 0) > 0) {
      bytes += _labelValue(
        generator,
        'Pagos Prov.:',
        '-$currency${(shift.totalSupplierPayments ?? 0.0).toCurrency()}',
      );
    }
    if ((shift.totalRefunds ?? 0) > 0) {
      bytes += _labelValue(
        generator,
        'Reintegros:',
        '-$currency${(shift.totalRefunds ?? 0.0).toCurrency()}',
      );
    }
    
    bytes += generator.hr(ch: '-');
    bytes += _labelValue(
      generator,
      'Ventas Tarjeta:',
      '$currency${(shift.cardSales ?? 0.0).toCurrency()}',
    );
    bytes += _labelValue(
      generator,
      'Ventas Transf.:',
      '$currency${(shift.transferSales ?? 0.0).toCurrency()}',
    );
    if (shift.transferByAlias != null && shift.transferByAlias!.isNotEmpty) {
      for (final entry in shift.transferByAlias!.entries) {
        bytes += _labelValue(
          generator,
          _cleanText('  > ${entry.key}:'),
          '$currency${entry.value.toCurrency()}',
        );
      }
    }
    if ((shift.mpSales ?? 0) > 0) {
      bytes += _labelValue(
        generator,
        'Ventas MercadoPago:',
        '$currency${(shift.mpSales ?? 0.0).toCurrency()}',
      );
    }
    if (isPremium || (shift.ccSales ?? 0) > 0) {
      bytes += _labelValue(
        generator,
        'Ventas Cta.Cte.:',
        '$currency${(shift.ccSales ?? 0.0).toCurrency()}',
      );
    }
    bytes += _labelValue(
      generator,
      'Recargos Cobrados:',
      '$currency${(shift.totalSurcharge ?? 0.0).toCurrency()}',
    );
    if (isPremium || (shift.checkSales ?? 0) > 0) {
      bytes += _labelValue(
        generator,
        'Ventas Cheques:',
        '$currency${(shift.checkSales ?? 0.0).toCurrency()}',
      );
    }
    bytes += generator.hr(ch: '-');

    bytes += _labelValue(
      generator,
      'Efectivo esperado:',
      '$currency${(shift.expectedBalance ?? 0.0).toCurrency()}',
    );
    bytes += generator.hr(ch: '=');
    bytes += _labelValue(
      generator,
      'Efectivo contado:',
      '$currency${(shift.actualBalance ?? 0.0).toCurrency()}',
    );

    final diff = shift.difference ?? 0.0;
    final diffStr = diff >= 0
        ? '+$currency${diff.toCurrency()} (SOBRANTE)'
        : '-$currency${diff.abs().toCurrency()} (FALTANTE)';
    bytes += generator.row([
      PosColumn(
        text: 'Diferencia:',
        width: 6,
        styles: const PosStyles(bold: true),
      ),
      PosColumn(
        text: diffStr,
        width: 6,
        styles: PosStyles(
          bold: true,
          align: PosAlign.right,
          fontType: diff < 0 ? PosFontType.fontB : PosFontType.fontA,
        ),
      ),
    ]);
    bytes += generator.feed(2);
    bytes += generator.cut();

    await _send(Uint8List.fromList(bytes));
  }

  // ─────────────────────────────────────────────────────────────────────────────
  // HELPERS
  // ─────────────────────────────────────────────────────────────────────────────

  String _resolveIssuerTaxCondition(BusinessSettings settings, String voucherLetter) {
    final letter = voucherLetter.trim().toUpperCase();
    final rawCond = settings.taxCondition?.trim() ?? '';
    switch (rawCond.toLowerCase()) {
      case 'monotributo':
      case 'responsable_monotributo':
      case 'responsable monotributo':
        return 'RESPONSABLE MONOTRIBUTO';
      case 'exento':
      case 'sujeto_exento':
      case 'iva_exento':
      case 'iva sujeto exento':
        return 'IVA SUJETO EXENTO';
      case 'responsable_inscripto':
      case 'responsable inscripto':
      case 'iva responsable inscripto':
        return 'IVA RESPONSABLE INSCRIPTO';
      default:
        if (rawCond.isNotEmpty) {
          return _cleanText(rawCond.toUpperCase());
        }
        return letter == 'C' ? 'RESPONSABLE MONOTRIBUTO' : 'IVA RESPONSABLE INSCRIPTO';
    }
  }

  String _formatReceiverTaxCondition(String? raw, String voucherLetter) {
    final clean = (raw ?? '').trim().toLowerCase();
    switch (clean) {
      case 'consumidor_final':
      case 'consumidor final':
      case 'a consumidor final':
        return 'A CONSUMIDOR FINAL';
      case 'responsable_inscripto':
      case 'responsable inscripto':
      case 'iva responsable inscripto':
        return 'IVA RESPONSABLE INSCRIPTO';
      case 'monotributo':
      case 'responsable_monotributo':
      case 'responsable monotributo':
        return 'RESPONSABLE MONOTRIBUTO';
      case 'exento':
      case 'sujeto_exento':
      case 'iva_exento':
      case 'iva sujeto exento':
        return 'IVA SUJETO EXENTO';
      default:
        if (clean.isEmpty) {
          return voucherLetter.toUpperCase() == 'A'
              ? 'IVA RESPONSABLE INSCRIPTO'
              : 'A CONSUMIDOR FINAL';
        }
        return _cleanText(raw!.trim().toUpperCase());
    }
  }

  /// Elimina acentos y caracteres especiales que no soportan las impresoras térmicas chinas (CP437).
  String _cleanText(String text) {
    if (text.isEmpty) return text;
    const Map<String, String> replacements = {
      'Á': 'A', 'À': 'A', 'Â': 'A', 'Ä': 'A', 'Ã': 'A', 'Å': 'A',
      'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a',
      'Ó': 'O', 'Ò': 'O', 'Ô': 'O', 'Ö': 'O', 'Õ': 'O', 'Ø': 'O',
      'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o', 'ø': 'o',
      'É': 'E', 'È': 'E', 'Ê': 'E', 'Ë': 'E',
      'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e',
      'Ç': 'C', 'ç': 'c',
      'Í': 'I', 'Ì': 'I', 'Î': 'I', 'Ï': 'I',
      'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i',
      'Ú': 'U', 'Ù': 'U', 'Û': 'U', 'Ü': 'U',
      'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u',
      'Ñ': 'N', 'ñ': 'n',
      '°': 'o', 'º': 'o',
      '¡': '', '¿': '',
      '→': '->', '←': '<-',
      '²': '2', '³': '3',
      '·': '-', '•': '-', '×': 'x',
      '–': '-', '—': '-',
      '“': '"', '”': '"', '‘': "'", '’': "'",
    };
    final out = StringBuffer();
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      final mapped = replacements[char];
      if (mapped != null) {
        out.write(mapped);
      } else if (rune == 10 || rune == 13 || (rune >= 0x20 && rune <= 0x7E)) {
        out.write(char);
      }
    }
    return out.toString();
  }

  String _formatCuit(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length == 11) {
      return '${digits.substring(0, 2)}-${digits.substring(2, 10)}-${digits.substring(10)}';
    }
    return _cleanText(raw.trim());
  }

  /// Resuelve el documento fiscal imprimible filtrando Consumidor Final sin DNI (`DocTipo 99` / `'0'`).
  String _resolveFiscalDoc(Map<String, dynamic> invoice, String? customerDoc) {
    final docType = int.tryParse(invoice['doc_type']?.toString() ?? '') ?? 0;
    if (docType == 99) return '---';
    for (final candidate in [invoice['doc_number']?.toString(), customerDoc]) {
      final clean = (candidate ?? '').trim();
      if (clean.isNotEmpty &&
          clean.toLowerCase() != 'null' &&
          clean != '0' &&
          clean != '---') {
        return _formatCuit(clean);
      }
    }
    return '---';
  }

  List<int> _labelValue(Generator gen, String label, String value) {
    final cleanLbl = _cleanText(label);
    final cleanVal = _cleanText(value);
    int leftWidth = 7;
    int rightWidth = 5;
    if (cleanLbl.length <= 10 && cleanVal.length > 9) {
      leftWidth = 5;
      rightWidth = 7;
    } else if (cleanVal.length <= 9) {
      leftWidth = 8;
      rightWidth = 4;
    }
    return gen.row([
      PosColumn(text: cleanLbl, width: leftWidth),
      PosColumn(
        text: cleanVal,
        width: rightWidth,
        styles: const PosStyles(align: PosAlign.right, bold: true),
      ),
    ]);
  }

  /// Genera el comando de apertura de gaveta (Drawer Kick) mediante el pin 2 y pin 5 del conector RJ-11
  List<int> _drawerKickBytes(Generator gen) {
    // ESC/POS comando: ESC p m t1 t2
    // Enviamos pulso a Pin 2 (m=0) y Pin 5 (m=1) para compatibilidad universal con gavetas RJ-11 (Gadnic, 3nStar, Epson, Hasar)
    return [
      0x1B, 0x70, 0x00, 0x32, 0x64, // Pin 2
      0x1B, 0x70, 0x01, 0x32, 0x64, // Pin 5
    ];
  }

  /// Formatea un precio con separador de miles (ej: 22.000) y decimales si existen
  String _formatPrice(double value) {
    return value.toCurrency();
  }

  String _formatCaeExpiration(dynamic raw) {
    final str = (raw ?? '').toString().trim();
    if (str.isEmpty) return '';
    final datePart = str.split('T').first.split(' ').first;
    final parts = datePart.split('-');
    if (parts.length == 3 && parts[0].length == 4) {
      return '${parts[2].padLeft(2, '0')}/${parts[1].padLeft(2, '0')}/${parts[0]}';
    }
    return datePart;
  }

  String _formatDate(DateTime dt) {
    final localDt = dt.toLocal();
    return '${localDt.day.toString().padLeft(2, '0')}/${localDt.month.toString().padLeft(2, '0')}/${localDt.year} ${localDt.hour.toString().padLeft(2, '0')}:${localDt.minute.toString().padLeft(2, '0')}';
  }

  String _resolveCleanVoucherNumber(
    Map<String, dynamic> invoice,
    String? fallbackReceiptNumber,
  ) {
    final rawVoucherNum = invoice['voucher_number']?.toString().trim() ?? '';
    if (rawVoucherNum.isNotEmpty) {
      return rawVoucherNum.padLeft(8, '0');
    }
    final rawFormatted = invoice['formatted_number']?.toString().trim() ?? '';
    if (rawFormatted.isNotEmpty) {
      final lastPart = rawFormatted.contains('-')
          ? rawFormatted.split('-').last.trim()
          : rawFormatted;
      if (lastPart.isNotEmpty) {
        return lastPart.padLeft(8, '0');
      }
    }
    return (fallbackReceiptNumber ?? '1').trim().padLeft(8, '0');
  }

  double _resolveEffectivePerceptionAmount(
    double explicitAmount,
    Map<String, dynamic>? invoice,
  ) {
    if (explicitAmount > 0.01) return explicitAmount;
    if (invoice == null) return 0.0;
    final trib = invoice['tribute_amount'] ?? invoice['iibb_perception_amount'];
    if (trib is num) return trib.toDouble();
    if (trib is String) return double.tryParse(trib) ?? 0.0;
    return 0.0;
  }

  double _resolveEffectivePerceptionRate(
    double explicitRate,
    Map<String, dynamic>? invoice,
  ) {
    if (explicitRate > 0.0) return explicitRate;
    if (invoice == null) return 0.0;
    final directRate = invoice['iibb_perception_rate'];
    if (directRate is num && directRate > 0) return directRate.toDouble();
    if (directRate is String) {
      final parsed = double.tryParse(directRate);
      if (parsed != null && parsed > 0) return parsed;
    }
    final tributes = invoice['tributes_breakdown'];
    if (tributes is List) {
      for (final t in tributes) {
        if (t is Map) {
          final alic = t['Alic'] ?? t['alic'] ?? t['rate'];
          if (alic is num && alic > 0) return alic.toDouble();
          if (alic is String) {
            final parsed = double.tryParse(alic);
            if (parsed != null && parsed > 0) return parsed;
          }
        }
      }
    }
    return 0.0;
  }

  /// Envía los bytes a la impresora según el tipo de conexión configurado.
  Future<void> _send(Uint8List data) async {
    switch (config.connectionType) {
      case PrinterConnectionType.tcp:
        await _sendViaTcp(data);
        break;
      case PrinterConnectionType.usb:
        await _sendViaSerialPort(data);
        break;
      case PrinterConnectionType.none:
        debugPrint('=== PrinterService: connectionType=none, skip send ===');
        break;
    }
  }

  /// Envía los bytes por socket TCP (impresoras de red / WiFi)
  Future<void> _sendViaTcp(Uint8List data) async {
    if (config.tcpHost == null) {
      throw Exception('ReceiptPrinterService: tcpHost no configurado.');
    }
    Socket? socket;
    try {
      socket = await Socket.connect(
        config.tcpHost!,
        config.tcpPort ?? 9100,
        timeout: const Duration(seconds: 3),
      );
      socket.add(data);
      await socket.flush();
    } finally {
      socket?.destroy();
    }
  }

  /// Envía los bytes usando el driver nativo de Windows (Spooler)
  Future<void> _sendViaSerialPort(Uint8List data) async {
    if (config.comPort == null || config.comPort!.isEmpty) {
      throw Exception('ReceiptPrinterService: Nombre de impresora no configurado.');
    }
    
    final pm = PrinterManager.instance;
    try {
      await pm.connect(
        type: PrinterType.usb,
        model: UsbPrinterInput(name: config.comPort!),
      );
      await pm.send(type: PrinterType.usb, bytes: data.toList());
      // Damos un breve margen para asegurar que los bytes salgan antes de desconectar
      await Future.delayed(const Duration(milliseconds: 50));
    } finally {
      await pm.disconnect(type: PrinterType.usb);
    }
  }
}

