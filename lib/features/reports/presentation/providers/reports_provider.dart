import 'dart:io';
import 'package:flutter/material.dart';
import '../../data/datasources/reports_remote_datasource.dart';
import '../../data/datasources/inventory_alerts_datasource.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

class ReportsProvider extends ChangeNotifier {
  final ReportsRemoteDataSource dataSource;
  final InventoryAlertsDataSource? balanceDataSource;

  ReportsProvider({required this.dataSource, this.balanceDataSource});

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  String? _error;
  String? get error => _error;

  bool _isExporting = false;
  bool get isExporting => _isExporting;

  bool _isExportingPdf = false;
  bool get isExportingPdf => _isExportingPdf;

  bool _isExportingBalanceExcel = false;
  bool get isExportingBalanceExcel => _isExportingBalanceExcel;

  bool _isExportingBalancePdf = false;
  bool get isExportingBalancePdf => _isExportingBalancePdf;

  // Fechas compartidas para Reporte de Ganancias
  DateTime _startDate = DateTime.now().copyWith(day: 1);
  DateTime _endDate = DateTime.now();

  DateTime get startDate => _startDate;
  DateTime get endDate => _endDate;

  // Fechas PROPIAS e independientes para Consumo Interno
  DateTime _icStartDate = DateTime.now().copyWith(day: 1);
  DateTime _icEndDate = DateTime.now();

  DateTime get icStartDate => _icStartDate;
  DateTime get icEndDate => _icEndDate;

  int? _icCustomerId;
  int? get icCustomerId => _icCustomerId;

  List<dynamic> _reportData = [];
  List<dynamic> get reportData => _reportData;

  List<dynamic> _brandReportData = [];
  List<dynamic> get brandReportData => _brandReportData;

  List<dynamic> _rubroReportData = [];
  List<dynamic> get rubroReportData => _rubroReportData;

  bool _isLoadingRubro = false;
  bool get isLoadingRubro => _isLoadingRubro;

  String? _rubroError;
  String? get rubroError => _rubroError;

  dynamic _rubroFilter;
  dynamic get rubroFilter => _rubroFilter;

  void setRubroFilter(dynamic filter) {
    _rubroFilter = filter;
    notifyListeners();
  }

  // ─── Filtro Fiscal / No Fiscal ('all' | 'fiscal' | 'non_fiscal') ───────────
  String _fiscalFilter = 'all';
  String get fiscalFilter => _fiscalFilter;

  void setFiscalFilter(String filter) {
    if (_fiscalFilter == filter) return;
    _fiscalFilter = filter;
    notifyListeners();
    fetchProfitByCategory();
    if (_rubroReportData.isNotEmpty || _isLoadingRubro) {
      fetchProfitByRubro();
    }
    if (_balanceMonths.isNotEmpty || _isLoadingBalance) {
      fetchMonthlyBalance();
    }
  }

  List<dynamic> _dailyEvolution = [];
  List<dynamic> get dailyEvolution => _dailyEvolution;

  List<dynamic> _internalConsumptionData = [];
  List<dynamic> get internalConsumptionData => _internalConsumptionData;

  double _previousPeriodRevenue = 0;
  double _previousPeriodProfit = 0;

  double get revenueTrendPercentage {
    if (_previousPeriodRevenue == 0) return totalRevenue > 0 ? 100.0 : 0.0;
    return ((totalRevenue - _previousPeriodRevenue) / _previousPeriodRevenue) *
        100;
  }

  double get profitTrendPercentage {
    if (_previousPeriodProfit == 0) return totalProfit > 0 ? 100.0 : 0.0;
    return ((totalProfit - _previousPeriodProfit) / _previousPeriodProfit) *
        100;
  }

  double get totalRevenue => _reportData.fold(
      0,
      (sum, item) =>
          sum + (double.tryParse(item['total_revenue'].toString()) ?? 0));
  double get totalProfit => _reportData.fold(
      0,
      (sum, item) =>
          sum + (double.tryParse(item['total_profit'].toString()) ?? 0));

  /// Facturación de items que SÍ tienen costo registrado (base real del margen)
  double get totalRevenueWithCost => _reportData.fold(
      0,
      (sum, item) =>
          sum + (double.tryParse(item['revenue_with_cost'].toString()) ?? 0));

  int get totalItemsWithCost => _reportData.fold(
      0,
      (sum, item) =>
          sum + (int.tryParse(item['items_with_cost'].toString()) ?? 0));
  int get totalItems => _reportData.fold(0,
      (sum, item) => sum + (int.tryParse(item['total_items'].toString()) ?? 0));

  bool get hasMissingCostData => totalItems > totalItemsWithCost;

  double get marginPercentage {
    if (totalRevenueWithCost == 0) return 0;
    return (totalProfit / totalRevenueWithCost) * 100;
  }

  double get rubroTotalRevenue => _rubroReportData.fold(
      0.0,
      (sum, item) =>
          sum + (double.tryParse(item['total_revenue']?.toString() ?? '0') ?? 0.0));

  double get rubroTotalProfit => _rubroReportData.fold(
      0.0,
      (sum, item) =>
          sum + (double.tryParse(item['total_profit']?.toString() ?? '0') ?? 0.0));

  double get rubroTotalRevenueWithCost => _rubroReportData.fold(
      0.0,
      (sum, item) =>
          sum + (double.tryParse(item['revenue_with_cost']?.toString() ?? '0') ?? 0.0));

  static const Object _unsetFilter = Object();

  double get rubroTotalQuantitySold => _rubroReportData.fold(
      0.0,
      (sum, item) =>
          sum + (double.tryParse(item['items_sold']?.toString() ?? '0') ?? 0.0));

  int get rubroTotalItemsSold => _rubroReportData.fold(
      0,
      (sum, item) =>
          sum + (int.tryParse(item['items_sold']?.toString() ?? '0') ?? (double.tryParse(item['items_sold']?.toString() ?? '0')?.toInt() ?? 0)));

  double get rubroMarginPercentage {
    if (rubroTotalRevenueWithCost == 0) return 0.0;
    return (rubroTotalProfit / rubroTotalRevenueWithCost) * 100;
  }

  // ─── Balance Mensual ───────────────────────────────────────────────
  bool _isLoadingBalance = false;
  bool get isLoadingBalance => _isLoadingBalance;

  /// Mes inicial para el Balance (por defecto: hace 5 meses)
  DateTime _balanceStartMonth =
      DateTime(DateTime.now().year, DateTime.now().month - 5);
  DateTime _balanceEndMonth = DateTime.now();

  DateTime get balanceStartMonth => _balanceStartMonth;
  DateTime get balanceEndMonth => _balanceEndMonth;

  List<dynamic> _balanceMonths = [];
  List<dynamic> get balanceMonths => _balanceMonths;

  Map<String, dynamic> _balanceTotals = {};
  Map<String, dynamic> get balanceTotals => _balanceTotals;

  bool? get balanceExpensesIncluded {
    final raw = _balanceTotals['expenses_included'];
    if (raw is bool) return raw;
    if (raw == '1' || raw == 1 || raw == 'true') return true;
    if (raw == '0' || raw == 0 || raw == 'false') return false;
    return null;
  }

  double get balanceTotalRevenue =>
      double.tryParse(_balanceTotals['total_revenue']?.toString() ?? '0') ?? 0;
  double get balanceTotalProfit =>
      double.tryParse(_balanceTotals['total_profit']?.toString() ?? '0') ?? 0;
  double get balanceAvgMargin =>
      double.tryParse(_balanceTotals['avg_margin_pct']?.toString() ?? '0') ?? 0;
  double get balanceTotalCost =>
      double.tryParse(_balanceTotals['total_cost']?.toString() ?? '0') ?? 0;
  double get balanceTotalFreightInCost =>
      double.tryParse(
          _balanceTotals['total_freight_in_cost']?.toString() ?? '0') ??
      0;
  double get balanceGrossProfit =>
      double.tryParse(_balanceTotals['gross_profit']?.toString() ?? '') ??
      (balanceTotalRevenue - balanceTotalCost);
  double get balanceTotalExpenses =>
      double.tryParse(_balanceTotals['total_expenses']?.toString() ?? '0') ?? 0;
  double get balanceTotalOutflows =>
      double.tryParse(_balanceTotals['total_outflows']?.toString() ?? '') ??
      (balanceTotalCost + balanceTotalExpenses);
  double get balanceAvgGrossMargin =>
      double.tryParse(
        _balanceTotals['avg_gross_margin_pct']?.toString() ?? '',
      ) ??
      balanceAvgMargin;

  double get balanceMaxRevenue {
    if (_balanceMonths.isEmpty) return 1;
    final max = _balanceMonths
        .map((m) => double.tryParse(m['total_revenue'].toString()) ?? 0)
        .reduce((a, b) => a > b ? a : b);
    return max <= 0 ? 1.0 : max;
  }

  void setBalanceRange(DateTime start, DateTime end) {
    _balanceStartMonth = DateTime(start.year, start.month);
    _balanceEndMonth = DateTime(end.year, end.month);
    notifyListeners();
  }

  void setDateRange(DateTime start, DateTime end) {
    _startDate = start;
    _endDate = end;
    notifyListeners();
  }

  void setIcDateRange(DateTime start, DateTime end) {
    _icStartDate = start;
    _icEndDate = end;
    notifyListeners();
  }

  void setIcCustomerId(int? id) {
    _icCustomerId = id;
    notifyListeners();
    fetchInternalConsumption();
  }

  void clearCachedData() {
    _reportData = [];
    _brandReportData = [];
    _rubroReportData = [];
    _dailyEvolution = [];
    _internalConsumptionData = [];
    _balanceMonths = [];
    _balanceTotals = {};
    _vatPositionData = {};
    _previousPeriodRevenue = 0;
    _previousPeriodProfit = 0;
    _error = null;
    _rubroError = null;
    _vatPositionError = null;
    notifyListeners();
  }

  Future<void> fetchProfitByCategory({bool silent = false}) async {
    if (!silent) {
      _isLoading = true;
    }
    _error = null;
    if (!silent) {
      notifyListeners();
    }

    try {
      final df = DateFormat('yyyy-MM-dd');
      final result = await dataSource.getProfitByCategory(
          df.format(_startDate), df.format(_endDate),
          fiscalFilter: _fiscalFilter);
      final brandResult = await dataSource.getProfitByBrand(
          df.format(_startDate), df.format(_endDate),
          fiscalFilter: _fiscalFilter);

      _reportData = result['data'] ?? [];
      _brandReportData = brandResult['data'] ?? [];
      _dailyEvolution = result['daily_evolution'] ?? [];

      final prev = result['previous_period'] ?? {};
      _previousPeriodRevenue =
          double.tryParse(prev['revenue']?.toString() ?? '0') ?? 0;
      _previousPeriodProfit =
          double.tryParse(prev['profit']?.toString() ?? '0') ?? 0;
    } catch (e) {
      _error = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> fetchProfitByRubro({Object? rubroFilter = _unsetFilter}) async {
    _isLoadingRubro = true;
    _rubroError = null;
    if (!identical(rubroFilter, _unsetFilter)) {
      _rubroFilter = rubroFilter;
    }
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      final result = await dataSource.getProfitByRubro(
        df.format(_startDate),
        df.format(_endDate),
        rubroFilter: _rubroFilter,
        fiscalFilter: _fiscalFilter,
      );

      _rubroReportData = result['data'] ?? [];
    } catch (e) {
      _rubroError = e.toString();
    } finally {
      _isLoadingRubro = false;
      notifyListeners();
    }
  }

  Future<void> fetchInternalConsumption() async {
    _isLoading = true;
    _error = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      // Usar las fechas propias del reporte de consumo interno, NO las compartidas
      final result = await dataSource.getInternalConsumption(
        df.format(_icStartDate),
        df.format(_icEndDate),
        customerId: _icCustomerId,
      );
      _internalConsumptionData = result['data'] ?? [];
    } catch (e) {
      _error = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> fetchMonthlyBalance() async {
    _isLoadingBalance = true;
    notifyListeners();

    try {
      final mf = DateFormat('yyyy-MM');
      final result = await balanceDataSource!.getMonthlyBalance(
        mf.format(_balanceStartMonth),
        mf.format(_balanceEndMonth),
        fiscalFilter: _fiscalFilter,
      );
      _balanceMonths = result['months'] ?? [];
      _balanceTotals = Map<String, dynamic>.from(result['totals'] ?? {});
      if (!_balanceTotals.containsKey('expenses_included') &&
          result['expenses_included'] != null) {
        _balanceTotals['expenses_included'] = result['expenses_included'];
      }
    } catch (e) {
      _error = e.toString();
    } finally {
      _isLoadingBalance = false;
      notifyListeners();
    }
  }

  Future<void> exportToExcel({bool isBrand = false}) async {
    _isExporting = true;
    _error = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      final bytes = await dataSource.downloadExcel(
          df.format(_startDate), df.format(_endDate),
          isBrand: isBrand, fiscalFilter: _fiscalFilter);

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('dd-MM-yyyy').format(_startDate);
      final cleanEnd = DateFormat('dd-MM-yyyy').format(_endDate);
      final typeStr = isBrand ? 'Marcas' : 'Categorias';
      final filename = 'Ganancias_${typeStr}_${cleanStart}_al_$cleanEnd.xlsx';
      final file =
          File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _error = 'Error al exportar: $e';
    } finally {
      _isExporting = false;
      notifyListeners();
    }
  }

  Future<void> exportToPdf({bool isBrand = false}) async {
    _isExportingPdf = true;
    _error = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      final bytes = await dataSource.downloadPdf(
          df.format(_startDate), df.format(_endDate),
          isBrand: isBrand, fiscalFilter: _fiscalFilter);

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('dd-MM-yyyy').format(_startDate);
      final cleanEnd = DateFormat('dd-MM-yyyy').format(_endDate);
      final typeStr = isBrand ? 'Marcas' : 'Categorias';
      final filename = 'Ganancias_${typeStr}_${cleanStart}_al_$cleanEnd.pdf';
      final file =
          File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _error = 'Error al exportar PDF: $e';
    } finally {
      _isExportingPdf = false;
      notifyListeners();
    }
  }

  Future<void> exportRubroToExcel({Object? rubroFilter = _unsetFilter}) async {
    _isExporting = true;
    _error = null;
    _rubroError = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      final activeFilter = identical(rubroFilter, _unsetFilter) ? _rubroFilter : rubroFilter;
      final bytes = await dataSource.downloadRubroExcel(
        df.format(_startDate),
        df.format(_endDate),
        rubroFilter: activeFilter,
        fiscalFilter: _fiscalFilter,
      );

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('dd-MM-yyyy').format(_startDate);
      final cleanEnd = DateFormat('dd-MM-yyyy').format(_endDate);
      final filename = 'Ganancias_Rubros_${cleanStart}_al_$cleanEnd.xlsx';
      final file =
          File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _rubroError = 'Error al exportar Excel de rubros: $e';
      _error = 'Error al exportar Excel de rubros: $e';
    } finally {
      _isExporting = false;
      notifyListeners();
    }
  }

  Future<void> exportRubroToPdf({Object? rubroFilter = _unsetFilter}) async {
    _isExportingPdf = true;
    _error = null;
    _rubroError = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      final activeFilter = identical(rubroFilter, _unsetFilter) ? _rubroFilter : rubroFilter;
      final bytes = await dataSource.downloadRubroPdf(
        df.format(_startDate),
        df.format(_endDate),
        rubroFilter: activeFilter,
        fiscalFilter: _fiscalFilter,
      );

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('dd-MM-yyyy').format(_startDate);
      final cleanEnd = DateFormat('dd-MM-yyyy').format(_endDate);
      final filename = 'Ganancias_Rubros_${cleanStart}_al_$cleanEnd.pdf';
      final file =
          File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _rubroError = 'Error al exportar PDF de rubros: $e';
      _error = 'Error al exportar PDF de rubros: $e';
    } finally {
      _isExportingPdf = false;
      notifyListeners();
    }
  }

  Future<void> exportMonthlyBalanceToExcel() async {
    _isExportingBalanceExcel = true;
    _error = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM');
      final bytes = await dataSource.downloadMonthlyBalanceExcel(
          df.format(_balanceStartMonth), df.format(_balanceEndMonth),
          fiscalFilter: _fiscalFilter);

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('MM-yyyy').format(_balanceStartMonth);
      final cleanEnd = DateFormat('MM-yyyy').format(_balanceEndMonth);
      final filename = 'Balance_Mensual_${cleanStart}_al_$cleanEnd.xlsx';
      final file =
          File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _error = 'Error al exportar Excel: $e';
    } finally {
      _isExportingBalanceExcel = false;
      notifyListeners();
    }
  }

  Future<void> exportMonthlyBalanceToPdf() async {
    _isExportingBalancePdf = true;
    _error = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM');
      final bytes = await dataSource.downloadMonthlyBalancePdf(
          df.format(_balanceStartMonth), df.format(_balanceEndMonth),
          fiscalFilter: _fiscalFilter);

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('MM-yyyy').format(_balanceStartMonth);
      final cleanEnd = DateFormat('MM-yyyy').format(_balanceEndMonth);
      final filename = 'Balance_Mensual_${cleanStart}_al_$cleanEnd.pdf';
      final file =
          File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _error = 'Error al exportar a PDF: $e';
    } finally {
      _isExportingBalancePdf = false;
      notifyListeners();
    }
  }

  // ─── Reportes Generales: Selector de Vista y Ranking POS ────────────────────
  String _generalViewMode = 'category'; // 'category' | 'brand' | 'ranking'
  String get generalViewMode => _generalViewMode;

  void setGeneralViewMode(String mode) {
    if (_generalViewMode == mode) return;
    _generalViewMode = mode;
    notifyListeners();
  }

  String _rankingSortBy = 'tickets'; // 'tickets' | 'units' | 'revenue' | 'profit'
  String get rankingSortBy => _rankingSortBy;

  void setRankingSortBy(String sortBy) {
    if (_rankingSortBy == sortBy) return;
    _rankingSortBy = sortBy;
    notifyListeners();
  }

  String _rankingSearchQuery = '';
  String get rankingSearchQuery => _rankingSearchQuery;

  void setRankingSearchQuery(String query) {
    _rankingSearchQuery = query;
    notifyListeners();
  }

  bool _isRecalibratingPos = false;
  bool get isRecalibratingPos => _isRecalibratingPos;

  /// Aplana y unifica todos los productos vendidos del período desde [_reportData] y [_brandReportData],
  /// ordenados por la métrica seleccionada ([_rankingSortBy]).
  List<Map<String, dynamic>> get flatProductsRanking {
    final brandByProductId = <int, String>{};
    for (final brandGroup in _brandReportData) {
      final bName = brandGroup['group_name']?.toString() ??
          brandGroup['category_name']?.toString() ??
          'Sin Marca';
      final prods = brandGroup['products'] as List<dynamic>? ?? const [];
      for (final p in prods) {
        final pid = int.tryParse(p['product_id']?.toString() ?? '');
        if (pid != null) {
          brandByProductId[pid] = bName;
        }
      }
    }

    final byProduct = <int, Map<String, dynamic>>{};
    for (final catGroup in _reportData) {
      final catName = catGroup['category_name']?.toString() ?? 'Sin Categoría';
      final prods = catGroup['products'] as List<dynamic>? ?? const [];
      for (final p in prods) {
        final pid = int.tryParse(p['product_id']?.toString() ?? '');
        if (pid == null) continue;

        final pName = p['product_name']?.toString() ?? 'Producto #$pid';
        final itemsSold = double.tryParse(p['items_sold']?.toString() ?? '0') ?? 0.0;
        final ticketsCount = int.tryParse(p['tickets_count']?.toString() ?? '') ??
            int.tryParse(p['total_items']?.toString() ?? '0') ??
            0;
        final posSalesCount = int.tryParse(p['pos_sales_count']?.toString() ?? '0') ?? 0;
        final currentStock = double.tryParse(p['current_stock']?.toString() ?? '0') ?? 0.0;
        final isByWeight = p['is_sold_by_weight'] == true || p['is_sold_by_weight'] == 1;
        final revenue = double.tryParse(p['total_revenue']?.toString() ?? '0') ?? 0.0;
        final profit = double.tryParse(p['total_profit']?.toString() ?? '0') ?? 0.0;
        final revWithCost = double.tryParse(p['revenue_with_cost']?.toString() ?? '0') ?? 0.0;
        final margin = revWithCost > 0 ? (profit / revWithCost) * 100.0 : 0.0;

        byProduct[pid] = {
          'product_id': pid,
          'product_name': pName,
          'category_name': catName,
          'brand_name': brandByProductId[pid] ?? 'Sin Marca',
          'items_sold': itemsSold,
          'tickets_count': ticketsCount,
          'pos_sales_count': posSalesCount,
          'current_stock': currentStock,
          'is_sold_by_weight': isByWeight,
          'total_revenue': revenue,
          'total_profit': profit,
          'revenue_with_cost': revWithCost,
          'margin_pct': margin,
        };
      }
    }

    var list = byProduct.values.toList();

    final q = _rankingSearchQuery.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list.where((item) {
        final name = (item['product_name'] as String).toLowerCase();
        final cat = (item['category_name'] as String).toLowerCase();
        final brand = (item['brand_name'] as String).toLowerCase();
        return name.contains(q) || cat.contains(q) || brand.contains(q);
      }).toList();
    }

    list.sort((a, b) {
      int cmp;
      switch (_rankingSortBy) {
        case 'units':
          cmp = (b['items_sold'] as double).compareTo(a['items_sold'] as double);
          break;
        case 'revenue':
          cmp = (b['total_revenue'] as double).compareTo(a['total_revenue'] as double);
          break;
        case 'profit':
          cmp = (b['total_profit'] as double).compareTo(a['total_profit'] as double);
          break;
        case 'tickets':
        default:
          cmp = (b['tickets_count'] as int).compareTo(a['tickets_count'] as int);
          if (cmp == 0) {
            cmp = (b['items_sold'] as double).compareTo(a['items_sold'] as double);
          }
          break;
      }
      if (cmp != 0) return cmp;
      return (a['product_name'] as String)
          .toLowerCase()
          .compareTo((b['product_name'] as String).toLowerCase());
    });

    return list;
  }

  Future<Map<String, dynamic>> recalibratePosPopularity({
    required String action,
    required int days,
    required String metric,
    required bool demoteOutOfStock,
  }) async {
    _isRecalibratingPos = true;
    notifyListeners();
    try {
      final result = await dataSource.recalibratePosPopularity(
        action: action,
        days: days,
        metric: metric,
        demoteOutOfStock: demoteOutOfStock,
      );
      await fetchProfitByCategory(silent: true);
      return result;
    } finally {
      _isRecalibratingPos = false;
      notifyListeners();
    }
  }

  // ─── Libro IVA Ventas (ARCA / AFIP - Responsable Inscripto) ────────────────
  DateTime _vatStartDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _vatEndDate = DateTime.now();

  DateTime get vatStartDate => _vatStartDate;
  DateTime get vatEndDate => _vatEndDate;

  bool _isLoadingVatSales = false;
  bool get isLoadingVatSales => _isLoadingVatSales;

  String? _vatSalesError;
  String? get vatSalesError => _vatSalesError;

  Map<String, dynamic> _vatSalesSummary = {};
  Map<String, dynamic> get vatSalesSummary => _vatSalesSummary;

  List<dynamic> _vatSalesVouchers = [];
  List<dynamic> get vatSalesVouchers => _vatSalesVouchers;

  bool _isExportingVatExcel = false;
  bool get isExportingVatExcel => _isExportingVatExcel;

  bool _isExportingVatPdf = false;
  bool get isExportingVatPdf => _isExportingVatPdf;

  String _vatVoucherFilter = 'ALL'; // 'ALL' | 'A' | 'B' | 'NC'
  String get vatVoucherFilter => _vatVoucherFilter;

  String _vatSearchQuery = '';
  String get vatSearchQuery => _vatSearchQuery;

  void setVatVoucherFilter(String filter) {
    if (_vatVoucherFilter == filter) return;
    _vatVoucherFilter = filter;
    notifyListeners();
  }

  void setVatSearchQuery(String query) {
    _vatSearchQuery = query;
    notifyListeners();
  }

  void setVatDateRange(DateTime start, DateTime end) {
    _vatStartDate = start;
    _vatEndDate = end;
    notifyListeners();
    fetchVatSales();
  }

  Future<void> fetchVatSales({bool silent = false}) async {
    if (!silent) {
      _isLoadingVatSales = true;
    }
    _vatSalesError = null;
    if (!silent) {
      notifyListeners();
    }

    try {
      final df = DateFormat('yyyy-MM-dd');
      final result = await dataSource.getVatSales(
        df.format(_vatStartDate),
        df.format(_vatEndDate),
      );
      _vatSalesSummary = Map<String, dynamic>.from(result['summary'] as Map? ?? {});
      _vatSalesVouchers = List<dynamic>.from(result['vouchers'] as List? ?? const []);
    } catch (e) {
      _vatSalesError = e.toString();
    } finally {
      _isLoadingVatSales = false;
      notifyListeners();
    }
  }

  Future<void> exportVatSalesToExcel() async {
    _isExportingVatExcel = true;
    _vatSalesError = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      final bytes = await dataSource.downloadVatSalesExcel(
        df.format(_vatStartDate),
        df.format(_vatEndDate),
      );

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('dd-MM-yyyy').format(_vatStartDate);
      final cleanEnd = DateFormat('dd-MM-yyyy').format(_vatEndDate);
      final filename = 'Libro_IVA_Ventas_${cleanStart}_al_$cleanEnd.xlsx';
      final file = File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _vatSalesError = 'Error al exportar Libro IVA Ventas Excel: $e';
    } finally {
      _isExportingVatExcel = false;
      notifyListeners();
    }
  }

  Future<void> exportVatSalesToPdf() async {
    _isExportingVatPdf = true;
    _vatSalesError = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      final bytes = await dataSource.downloadVatSalesPdf(
        df.format(_vatStartDate),
        df.format(_vatEndDate),
      );

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('dd-MM-yyyy').format(_vatStartDate);
      final cleanEnd = DateFormat('dd-MM-yyyy').format(_vatEndDate);
      final filename = 'Libro_IVA_Ventas_${cleanStart}_al_$cleanEnd.pdf';
      final file = File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _vatSalesError = 'Error al exportar Libro IVA Ventas PDF: $e';
    } finally {
      _isExportingVatPdf = false;
      notifyListeners();
    }
  }

  // ─── Libro IVA Compras (ARCA / AFIP - Responsable Inscripto) ───────────────
  DateTime _vatPurchasesStartDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _vatPurchasesEndDate = DateTime.now();

  DateTime get vatPurchasesStartDate => _vatPurchasesStartDate;
  DateTime get vatPurchasesEndDate => _vatPurchasesEndDate;

  bool _isLoadingVatPurchases = false;
  bool get isLoadingVatPurchases => _isLoadingVatPurchases;

  String? _vatPurchasesError;
  String? get vatPurchasesError => _vatPurchasesError;

  Map<String, dynamic> _vatPurchasesSummary = {};
  Map<String, dynamic> get vatPurchasesSummary => _vatPurchasesSummary;

  List<dynamic> _vatPurchasesVouchers = [];
  List<dynamic> get vatPurchasesVouchers => _vatPurchasesVouchers;

  bool _isExportingVatPurchasesExcel = false;
  bool get isExportingVatPurchasesExcel => _isExportingVatPurchasesExcel;

  bool _isExportingVatPurchasesPdf = false;
  bool get isExportingVatPurchasesPdf => _isExportingVatPurchasesPdf;

  String _vatPurchasesFilter = 'ALL'; // 'ALL' | 'A' | 'B_C' | 'NC'
  String get vatPurchasesFilter => _vatPurchasesFilter;

  String _vatPurchasesSearchQuery = '';
  String get vatPurchasesSearchQuery => _vatPurchasesSearchQuery;

  void setVatPurchasesFilter(String filter) {
    if (_vatPurchasesFilter == filter) return;
    _vatPurchasesFilter = filter;
    notifyListeners();
  }

  void setVatPurchasesSearchQuery(String query) {
    _vatPurchasesSearchQuery = query;
    notifyListeners();
  }

  void setVatPurchasesDateRange(DateTime start, DateTime end) {
    _vatPurchasesStartDate = start;
    _vatPurchasesEndDate = end;
    notifyListeners();
    fetchVatPurchases();
  }

  Future<void> fetchVatPurchases({bool silent = false}) async {
    if (!silent) {
      _isLoadingVatPurchases = true;
    }
    _vatPurchasesError = null;
    if (!silent) {
      notifyListeners();
    }

    try {
      final df = DateFormat('yyyy-MM-dd');
      final result = await dataSource.getVatPurchases(
        df.format(_vatPurchasesStartDate),
        df.format(_vatPurchasesEndDate),
      );
      _vatPurchasesSummary = Map<String, dynamic>.from(result['summary'] as Map? ?? {});
      _vatPurchasesVouchers = List<dynamic>.from(result['vouchers'] as List? ?? const []);
    } catch (e) {
      _vatPurchasesError = e.toString();
    } finally {
      _isLoadingVatPurchases = false;
      notifyListeners();
    }
  }

  Future<void> exportVatPurchasesToExcel() async {
    _isExportingVatPurchasesExcel = true;
    _vatPurchasesError = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      final bytes = await dataSource.downloadVatPurchasesExcel(
        df.format(_vatPurchasesStartDate),
        df.format(_vatPurchasesEndDate),
      );

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('dd-MM-yyyy').format(_vatPurchasesStartDate);
      final cleanEnd = DateFormat('dd-MM-yyyy').format(_vatPurchasesEndDate);
      final filename = 'Libro_IVA_Compras_${cleanStart}_al_$cleanEnd.xlsx';
      final file = File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _vatPurchasesError = 'Error al exportar Libro IVA Compras Excel: $e';
    } finally {
      _isExportingVatPurchasesExcel = false;
      notifyListeners();
    }
  }

  Future<void> exportVatPurchasesToPdf() async {
    _isExportingVatPurchasesPdf = true;
    _vatPurchasesError = null;
    notifyListeners();

    try {
      final df = DateFormat('yyyy-MM-dd');
      final bytes = await dataSource.downloadVatPurchasesPdf(
        df.format(_vatPurchasesStartDate),
        df.format(_vatPurchasesEndDate),
      );

      final docsDir = await getApplicationDocumentsDirectory();
      final reportesDir = Directory(
          '${docsDir.path}${Platform.pathSeparator}Sistema_POS${Platform.pathSeparator}Reportes');

      if (!await reportesDir.exists()) {
        await reportesDir.create(recursive: true);
      }

      final cleanStart = DateFormat('dd-MM-yyyy').format(_vatPurchasesStartDate);
      final cleanEnd = DateFormat('dd-MM-yyyy').format(_vatPurchasesEndDate);
      final filename = 'Libro_IVA_Compras_${cleanStart}_al_$cleanEnd.pdf';
      final file = File('${reportesDir.path}${Platform.pathSeparator}$filename');

      await file.writeAsBytes(bytes);

      if (Platform.isWindows) {
        try {
          await Process.run('explorer.exe', ['/select,', file.path]);
        } catch (e) {
          debugPrint('Error abriendo explorer: $e');
        }
      } else {
        final folderUri =
            Uri.parse('file:///${reportesDir.path.replaceAll('\\', '/')}');
        if (await canLaunchUrl(folderUri)) {
          await launchUrl(folderUri);
        }
      }
    } catch (e) {
      _vatPurchasesError = 'Error al exportar Libro IVA Compras PDF: $e';
    } finally {
      _isExportingVatPurchasesPdf = false;
      notifyListeners();
    }
  }

  // ─── Posición Mensual de IVA (ARCA / AFIP) ─────────────────────────────────
  int _vatPositionYear = DateTime.now().year;
  int _vatPositionMonth = DateTime.now().month;

  int get vatPositionYear => _vatPositionYear;
  int get vatPositionMonth => _vatPositionMonth;

  bool _isLoadingVatPosition = false;
  bool get isLoadingVatPosition => _isLoadingVatPosition;

  String? _vatPositionError;
  String? get vatPositionError => _vatPositionError;

  Map<String, dynamic> _vatPositionData = {};
  Map<String, dynamic> get vatPositionData => _vatPositionData;

  void setVatPositionPeriod(int year, int month) {
    if (_vatPositionYear == year && _vatPositionMonth == month) return;
    _vatPositionYear = year;
    _vatPositionMonth = month;
    notifyListeners();
    fetchVatPosition();
  }

  Future<void> fetchVatPosition({bool silent = false}) async {
    if (!silent) {
      _isLoadingVatPosition = true;
    }
    _vatPositionError = null;
    if (!silent) {
      notifyListeners();
    }

    try {
      final result = await dataSource.getVatPosition(_vatPositionYear, _vatPositionMonth);
      _vatPositionData = Map<String, dynamic>.from(result);
    } catch (e) {
      _vatPositionError = e.toString();
    } finally {
      _isLoadingVatPosition = false;
      notifyListeners();
    }
  }
}
