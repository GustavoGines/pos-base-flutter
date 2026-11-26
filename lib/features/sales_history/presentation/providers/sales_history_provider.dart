import 'package:flutter/material.dart';
import '../../domain/entities/sale_record.dart';
import '../../data/datasources/sales_history_remote_datasource.dart';

class SalesHistoryProvider with ChangeNotifier {
  final SalesHistoryRemoteDataSource dataSource;

  List<SaleRecord> _sales = [];
  List<SaleRecord> get sales => _sales;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  String _currentPeriod = 'shift';
  String get currentPeriod => _currentPeriod;

  int? _selectedUserId;
  int? get selectedUserId => _selectedUserId;

  int? _selectedRegisterId;
  int? get selectedRegisterId => _selectedRegisterId;

  // Memoria del turno actual para mantener el filtro al cambiar de cajero
  int? _currentShiftId;
  int? get currentShiftId => _currentShiftId;

  /// Filtro opcional por código de método de pago (ej: 'efectivo', 'debito').
  /// null = sin filtro (mostrar todos).
  String? _methodFilter;
  String? get methodFilter => _methodFilter;

  void setMethodFilter(String? code) {
    _methodFilter = code;
    notifyListeners();
  }

  /// Filtro por condición fiscal ('all' | 'fiscal' | 'non_fiscal')
  String _fiscalFilter = 'all';
  String get fiscalFilter => _fiscalFilter;

  void setFiscalFilter(String filter) {
    if (_fiscalFilter == filter) return;
    _fiscalFilter = filter;
    notifyListeners();
  }

  /// Rango de fechas personalizado opcional (cuando se elige desde showCompactDateRangePicker)
  DateTimeRange? _customDateRange;
  DateTimeRange? get customDateRange => _customDateRange;

  Future<void> setCustomDateRange(DateTimeRange? range) async {
    _customDateRange = range;
    if (range != null) {
      final currentYear = DateTime.now().year;
      final isWithinCurrentYear =
          range.start.year == currentYear && range.end.year == currentYear;
      final targetPeriod = isWithinCurrentYear ? 'year' : 'all';
      if (_currentPeriod != 'all' &&
          (_currentPeriod != 'year' || !isWithinCurrentYear)) {
        await loadSales(period: targetPeriod);
        return;
      }
    }
    notifyListeners();
  }

  bool matchesCustomDateRange(SaleRecord sale) {
    if (_customDateRange == null) return true;
    final start = DateTime(
      _customDateRange!.start.year,
      _customDateRange!.start.month,
      _customDateRange!.start.day,
    );
    final end = DateTime(
      _customDateRange!.end.year,
      _customDateRange!.end.month,
      _customDateRange!.end.day,
      23,
      59,
      59,
      999,
    );
    return !sale.createdAt.isBefore(start) && !sale.createdAt.isAfter(end);
  }

  void setSelectedUserId(int? id) {
    _selectedUserId = id;
    loadSales(shiftId: _currentShiftId);
  }

  void setSelectedRegisterId(int? id) {
    _selectedRegisterId = id;
    loadSales(shiftId: _currentShiftId);
  }

  SalesHistoryProvider({required this.dataSource});

  void clearCachedData() {
    _sales = [];
    _currentShiftId = null;
    _errorMessage = null;
    notifyListeners();
  }

  Future<void> loadSales({String? period, int? shiftId}) async {
    if (period != null) {
      _currentPeriod = period;
    }
    if (shiftId != null || period == 'shift') {
       if (shiftId != null) {
         _currentShiftId = shiftId;
       } else if (period == 'shift') {
         // Si pedimos explícitamente el período 'shift' pero el shiftId es null
         // (ej: al cambiar a una terminal sin turno activo), debemos limpiar el caché.
         _currentShiftId = null;
       }
    }

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      _sales = await dataSource.fetchSales(
        period: _currentPeriod,
        shiftId: _currentShiftId,
        userId: _selectedUserId,
        cashRegisterId: _currentPeriod == 'shift' ? null : _selectedRegisterId,
      );
    } catch (e) {
      _errorMessage = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<bool> voidSale(int saleId, {required int shiftId}) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final updated = await dataSource.voidSale(saleId, shiftId: shiftId);
      final idx = _sales.indexWhere((s) => s.id == saleId);
      if (idx != -1) {
        _sales[idx] = updated;
      }
      return true;
    } catch (e) {
      _errorMessage = e.toString();
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  // ─── Totales globales (ventas activas) ──────────────────────────────────────

  List<SaleRecord> get _activeSales => _sales.where((s) {
        if (s.status != 'completed') return false;
        if (_fiscalFilter == 'fiscal' && !s.isFiscal) return false;
        if (_fiscalFilter == 'non_fiscal' && s.isFiscal) return false;
        if (!matchesCustomDateRange(s)) return false;
        return true;
      }).toList();

  double get totalVentas =>
      _activeSales.fold(0.0, (sum, s) => sum + s.total);

  /// Ingreso NETO total del negocio (sin recargos bancarios trasladados).
  double get totalNetVentas =>
      _activeSales.fold(0.0, (sum, s) => sum + s.netTotal);

  double get totalSurcharges =>
      _activeSales.fold(0.0, (sum, s) => sum + s.surchargeTotal);

  // ─── Totales por método de pago ─────────────────────────────────────────────
  // Construidos dinámicamente desde los registros de sale_payments.

  /// Mapa de código de método → monto TOTAL cobrado al cliente (base + recargo).
  /// Usado para los chips filtrables (muestra cuánto cobró el cajero en total).
  Map<String, double> get totalByMethod {
    final Map<String, double> result = {};
    for (final sale in _activeSales) {
      for (final payment in sale.payments) {
        result[payment.methodCode] =
            (result[payment.methodCode] ?? 0.0) + payment.totalAmount;
      }
    }
    return result;
  }

  /// Mapa de código → monto NETO del negocio por método (sin recargo bancario).
  Map<String, double> get totalByMethodBase {
    final Map<String, double> result = {};
    for (final sale in _activeSales) {
      for (final payment in sale.payments) {
        result[payment.methodCode] =
            (result[payment.methodCode] ?? 0.0) + payment.baseAmount;
      }
    }
    return result;
  }

  /// Mapa de código → recargo bancario acumulado por método de pago.
  Map<String, double> get totalByMethodSurcharge {
    final Map<String, double> result = {};
    for (final sale in _activeSales) {
      for (final payment in sale.payments) {
        if (payment.surchargeAmount > 0) {
          result[payment.methodCode] =
              (result[payment.methodCode] ?? 0.0) + payment.surchargeAmount;
        }
      }
    }
    return result;
  }

  /// Mapa de código → nombre legible del método (para mostrar en UI).
  /// SH-W3: Itera sobre _activeSales (no _sales) para excluir métodos que
  /// solo aparecen en ventas anuladas y evitar chips con importe $0.
  Map<String, String> get methodNames {
    final Map<String, String> result = {};
    for (final sale in _activeSales) {
      for (final payment in sale.payments) {
        result.putIfAbsent(payment.methodCode, () => payment.methodName);
      }
    }
    return result;
  }

  /// Lista de códigos únicos de métodos que aparecen en las ventas activas.
  List<String> get activeMethodCodes => totalByMethod.keys.toList()
    ..sort();

  // ─── Retrocompat. helper getters (evitan romper pantallas que usaban los viejos) ──

  double get totalCash => totalByMethod.entries
      .where((e) => e.key.contains('efectivo') || e.key == 'cash')
      .fold(0.0, (sum, e) => sum + e.value);

  double get totalCards => totalByMethod.entries
      .where((e) =>
          e.key.contains('debito') ||
          e.key.contains('credito') ||
          e.key == 'card')
      .fold(0.0, (sum, e) => sum + e.value);

  double get totalTransfers => totalByMethod.entries
      .where((e) => e.key.contains('transferencia') || e.key == 'transfer')
      .fold(0.0, (sum, e) => sum + e.value);

  double get totalCuentaCorriente =>
      totalByMethod['cuenta_corriente'] ?? 0.0;

  int get countActive => _activeSales.length;
  int get countVoided => _sales.where((s) => s.isVoided).length;
}
