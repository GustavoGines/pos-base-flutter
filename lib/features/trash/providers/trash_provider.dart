import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../../../../core/network/api_client.dart';

class TrashCategorySpec {
  final String key;
  final String label;
  final String group;
  final IconData icon;
  final bool isRestorable;

  const TrashCategorySpec({
    required this.key,
    required this.label,
    required this.group,
    required this.icon,
    this.isRestorable = true,
  });
}

class TrashBatchSkippedItem {
  final int id;
  final String model;
  final String title;
  final String reason;

  const TrashBatchSkippedItem({
    required this.id,
    required this.model,
    required this.title,
    required this.reason,
  });

  factory TrashBatchSkippedItem.fromJson(Map<String, dynamic> json) {
    return TrashBatchSkippedItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      model: (json['model'] ?? '').toString(),
      title: (json['title'] ?? 'Elemento').toString(),
      reason: (json['reason'] ?? 'Conflicto de validación').toString(),
    );
  }
}

class TrashBatchResult {
  final int processedCount;
  final int skippedCount;
  final List<TrashBatchSkippedItem> skippedDetails;
  final Map<String, int> byModel;
  final String message;

  const TrashBatchResult({
    required this.processedCount,
    required this.skippedCount,
    required this.skippedDetails,
    required this.byModel,
    required this.message,
  });

  factory TrashBatchResult.fromJson(Map<String, dynamic> json) {
    final rawSkipped = json['skipped_details'];
    final skippedList = rawSkipped is List
        ? rawSkipped
            .whereType<Map>()
            .map((e) => TrashBatchSkippedItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <TrashBatchSkippedItem>[];

    final rawByModel = json['by_model'];
    final modelMap = <String, int>{};
    if (rawByModel is Map) {
      for (final entry in rawByModel.entries) {
        modelMap[entry.key.toString()] = (entry.value as num?)?.toInt() ?? 0;
      }
    }

    return TrashBatchResult(
      processedCount: (json['processed_count'] as num?)?.toInt() ?? 0,
      skippedCount: (json['skipped_count'] as num?)?.toInt() ?? skippedList.length,
      skippedDetails: skippedList,
      byModel: modelMap,
      message: (json['message'] ?? 'Operación completada.').toString(),
    );
  }
}

class TrashItem {
  final int id;
  final String type;
  final String title;
  final String subtitle;
  final String? metaBadge;
  final DateTime deletedAt;
  final String? deletedByName;
  final bool canRestore;
  final bool canForceDelete;
  final String? protectionReason;

  TrashItem({
    required this.id,
    required this.type,
    required this.title,
    required this.subtitle,
    this.metaBadge,
    required this.deletedAt,
    this.deletedByName,
    this.canRestore = true,
    this.canForceDelete = true,
    this.protectionReason,
  });

  static String _formatMoney(dynamic raw) {
    final val = double.tryParse((raw ?? '0').toString()) ?? 0.0;
    return '\$${val.toStringAsFixed(2)}';
  }

  factory TrashItem.fromJson(Map<String, dynamic> json, String type) {
    String title = (json['name'] ?? 'Sin nombre').toString();
    String subtitle = '';
    String? metaBadge;

    switch (type) {
      case 'customers':
        final rawDoc = (json['document_number'] ?? '').toString().trim();
        final rawPhone = (json['phone'] ?? '').toString().trim();
        final docPart = rawDoc.isNotEmpty ? 'DNI/CUIT: $rawDoc' : 'Sin documento';
        subtitle = rawPhone.isNotEmpty ? '$docPart • Tel: $rawPhone' : docPart;
        final bal = double.tryParse((json['balance'] ?? '0').toString()) ?? 0.0;
        if (bal.abs() > 0.009) {
          metaBadge = 'Saldo: ${_formatMoney(bal)}';
        }
        break;

      case 'products':
        final code = (json['barcode'] ?? json['internal_code'] ?? '-').toString();
        final catName = json['category'] is Map ? json['category']['name']?.toString() : null;
        final brandName = json['brand'] is Map ? json['brand']['name']?.toString() : null;
        final parts = <String>['Cód: $code'];
        if (catName != null && catName.isNotEmpty) parts.add(catName);
        if (brandName != null && brandName.isNotEmpty) parts.add(brandName);
        subtitle = parts.join(' • ');
        final price = _formatMoney(json['selling_price']);
        final stock = (double.tryParse((json['stock'] ?? '0').toString()) ?? 0.0);
        final stockStr = stock == stock.roundToDouble()
            ? stock.toInt().toString()
            : stock.toStringAsFixed(2);
        metaBadge = '$price • Stock: $stockStr';
        break;

      case 'suppliers':
        final cuit = (json['cuit'] ?? '').toString().trim();
        final contact = (json['contact_name'] ?? '').toString().trim();
        subtitle = [
          cuit.isNotEmpty ? 'CUIT: $cuit' : 'Sin CUIT',
          if (contact.isNotEmpty) 'Contacto: $contact',
        ].join(' • ');
        break;

      case 'supplier_invoices':
        final supName =
            (json['supplier'] is Map ? json['supplier']['name'] : null)?.toString() ??
                'Proveedor';
        final invNum = (json['invoice_number'] != null &&
                json['invoice_number'].toString().trim().isNotEmpty)
            ? '#${json['invoice_number']}'
            : 'S/N';
        title = '$supName ($invNum)';
        metaBadge = _formatMoney(json['amount']);
        final reason = json['deletion_reason']?.toString().trim();
        final itemsCount = (json['items_count'] as num?)?.toInt();
        final itemsPart = itemsCount != null ? ' • $itemsCount ítem(s)' : '';
        subtitle = ((reason != null && reason.isNotEmpty)
                ? 'Motivo: $reason'
                : (json['description']?.toString() ?? 'Comprobante de proveedor')) +
            itemsPart;
        break;

      case 'cash_movements':
        title = (json['category'] ?? 'Movimiento de caja').toString();
        metaBadge = _formatMoney(json['amount']);
        subtitle = (json['description'] ?? 'Movimiento anulado').toString();
        break;

      case 'categories':
        final rubroName =
            json['rubro'] is Map ? json['rubro']['name']?.toString() : null;
        final desc = (json['description'] ?? '').toString().trim();
        subtitle = [
          if (rubroName != null && rubroName.isNotEmpty) 'Rubro: $rubroName',
          if (desc.isNotEmpty) desc,
        ].join(' • ');
        if (subtitle.isEmpty) subtitle = 'Categoría de catálogo';
        break;

      case 'brands':
        final desc = (json['description'] ?? '').toString().trim();
        subtitle = desc.isNotEmpty ? desc : 'Marca de catálogo';
        break;

      case 'rubros':
        final vType = (json['vertical_type'] ?? '').toString().trim();
        final desc = (json['description'] ?? '').toString().trim();
        subtitle = desc.isNotEmpty ? desc : 'Rubro comercial';
        if (vType.isNotEmpty) {
          metaBadge = vType;
        }
        break;

      case 'offers':
        final oType = (json['type'] ?? '').toString();
        if (oType == 'percentage' && json['discount_percentage'] != null) {
          metaBadge = '-${json['discount_percentage']}%';
        } else if (json['discount_amount'] != null) {
          metaBadge = _formatMoney(json['discount_amount']);
        }
        final prodCount = (json['all_products_count'] as num?)?.toInt();
        final desc = (json['description'] ?? '').toString().trim();
        subtitle = [
          if (prodCount != null) '$prodCount producto(s)',
          if (desc.isNotEmpty) desc,
        ].join(' • ');
        if (subtitle.isEmpty) subtitle = 'Promoción comercial';
        break;

      case 'quotes':
        title = (json['quote_number'] ?? 'Presupuesto #${json['id']}').toString();
        metaBadge = _formatMoney(json['total']);
        final cust = (json['customer_name'] ?? '').toString().trim();
        final qCount = (json['items_count'] as num?)?.toInt();
        subtitle = [
          cust.isNotEmpty ? 'Cliente: $cust' : 'Consumidor Final',
          if (qCount != null) '$qCount ítem(s)',
        ].join(' • ');
        break;

      case 'users':
        final role = (json['role'] ?? '').toString();
        metaBadge = role == 'admin' ? 'Administrador' : 'Cajero / Operador';
        subtitle = (json['email'] ?? 'Perfil de empleado').toString();
        break;

      case 'payment_methods':
        final code = (json['code'] ?? '').toString();
        subtitle = 'Código: $code';
        final sType = (json['surcharge_type'] ?? 'none').toString();
        if (sType == 'percent') {
          metaBadge = '+${json['surcharge_value']}%';
        } else if (sType == 'fixed') {
          metaBadge = '+${_formatMoney(json['surcharge_value'])}';
        }
        break;

      case 'cash_registers':
        subtitle = 'Caja registradora / terminal';
        break;

      case 'expense_categories':
        subtitle = 'Categoría de gastos operativos';
        break;
    }

    String? deletedBy;
    final rawDeletedBy = json['deleted_by'];
    if (rawDeletedBy is Map && rawDeletedBy['name'] != null) {
      deletedBy = rawDeletedBy['name'].toString();
    }

    final parsedDeletedAt =
        DateTime.tryParse((json['deleted_at'] ?? '').toString())?.toLocal() ??
            DateTime.now();

    return TrashItem(
      id: (json['id'] as num).toInt(),
      type: type,
      title: title,
      subtitle: subtitle,
      metaBadge: metaBadge,
      deletedAt: parsedDeletedAt,
      deletedByName: deletedBy,
      canRestore: json['can_restore'] is bool
          ? (json['can_restore'] as bool)
          : (type != 'cash_movements'),
      canForceDelete: json['can_force_delete'] is bool
          ? (json['can_force_delete'] as bool)
          : true,
      protectionReason: json['protection_reason']?.toString(),
    );
  }
}

class TrashProvider extends ChangeNotifier {
  static const List<TrashCategorySpec> categories = [
    // 1. Catálogo y Comercial
    TrashCategorySpec(
      key: 'products',
      label: 'Productos',
      group: 'Catálogo y Comercial',
      icon: Icons.inventory_2_outlined,
    ),
    TrashCategorySpec(
      key: 'categories',
      label: 'Categorías',
      group: 'Catálogo y Comercial',
      icon: Icons.category_outlined,
    ),
    TrashCategorySpec(
      key: 'brands',
      label: 'Marcas',
      group: 'Catálogo y Comercial',
      icon: Icons.sell_outlined,
    ),
    TrashCategorySpec(
      key: 'rubros',
      label: 'Rubros',
      group: 'Catálogo y Comercial',
      icon: Icons.workspaces_outline,
    ),
    TrashCategorySpec(
      key: 'offers',
      label: 'Ofertas y Promos',
      group: 'Catálogo y Comercial',
      icon: Icons.local_offer_outlined,
    ),
    TrashCategorySpec(
      key: 'quotes',
      label: 'Presupuestos',
      group: 'Catálogo y Comercial',
      icon: Icons.request_quote_outlined,
    ),
    // 2. Clientes y Proveedores
    TrashCategorySpec(
      key: 'customers',
      label: 'Clientes',
      group: 'Clientes y Proveedores',
      icon: Icons.people_outline,
    ),
    TrashCategorySpec(
      key: 'suppliers',
      label: 'Proveedores',
      group: 'Clientes y Proveedores',
      icon: Icons.local_shipping_outlined,
    ),
    TrashCategorySpec(
      key: 'supplier_invoices',
      label: 'Facturas Prov.',
      group: 'Clientes y Proveedores',
      icon: Icons.receipt_long_outlined,
    ),
    // 3. Caja, Finanzas y Sistema
    TrashCategorySpec(
      key: 'cash_movements',
      label: 'Gastos / Movs.',
      group: 'Caja y Administración',
      icon: Icons.account_balance_wallet_outlined,
      isRestorable: false,
    ),
    TrashCategorySpec(
      key: 'expense_categories',
      label: 'Cat. de Gastos',
      group: 'Caja y Administración',
      icon: Icons.label_important_outline,
    ),
    TrashCategorySpec(
      key: 'cash_registers',
      label: 'Cajas',
      group: 'Caja y Administración',
      icon: Icons.point_of_sale_outlined,
    ),
    TrashCategorySpec(
      key: 'payment_methods',
      label: 'Medios de Pago',
      group: 'Caja y Administración',
      icon: Icons.credit_card_outlined,
    ),
    TrashCategorySpec(
      key: 'users',
      label: 'Empleados',
      group: 'Caja y Administración',
      icon: Icons.badge_outlined,
    ),
  ];

  final String baseUrl;
  final ApiClient client;

  bool _isLoading = false;
  bool _isMutating = false;
  String? _errorMessage;

  List<TrashItem> _items = [];
  String _currentType = 'products';
  String _searchQuery = '';
  String? _selectedPeriod;

  int _currentPage = 1;
  int _lastPage = 1;
  int _totalItems = 0;
  int _perPage = 50;

  Map<String, int> _summaryCounts = {};
  int _totalTrashed = 0;
  int _restorableTotal = 0;

  final Set<int> _selectedIds = {};
  bool _selectAllMatchingCategory = false;

  TrashProvider({required this.baseUrl, required this.client});

  bool get isLoading => _isLoading;
  bool get isMutating => _isMutating;
  String? get errorMessage => _errorMessage;
  List<TrashItem> get items => _items;
  String get currentType => _currentType;
  String get searchQuery => _searchQuery;
  String? get selectedPeriod => _selectedPeriod;

  int get currentPage => _currentPage;
  int get lastPage => _lastPage;
  int get totalItems => _totalItems;
  int get perPage => _perPage;

  Map<String, int> get summaryCounts => _summaryCounts;
  int get totalTrashed => _totalTrashed;
  int get restorableTotal => _restorableTotal;

  Set<int> get selectedIds => _selectedIds;
  bool get selectAllMatchingCategory => _selectAllMatchingCategory;

  int get effectiveSelectedCount =>
      _selectAllMatchingCategory ? _totalItems : _selectedIds.length;

  bool get isAllPageSelected =>
      _items.isNotEmpty && _items.every((it) => _selectedIds.contains(it.id));

  bool get currentCategoryAllowsRestore => _currentType != 'cash_movements';

  TrashCategorySpec get currentCategorySpec => categories.firstWhere(
        (c) => c.key == _currentType,
        orElse: () => categories.first,
      );

  int countFor(String modelKey) => _summaryCounts[modelKey] ?? 0;

  Map<String, String> _buildJsonHeaders({bool includeScreenPin = false}) {
    final headers = <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json',
    };
    if (includeScreenPin) {
      final ephemeralPin = client.globalEphemeralPin;
      if (ephemeralPin != null && ephemeralPin.trim().isNotEmpty) {
        headers['X-Admin-Pin'] = ephemeralPin.trim();
      }
    }
    return headers;
  }

  void clearCachedData() {
    _items = [];
    _summaryCounts = {};
    _totalTrashed = 0;
    _restorableTotal = 0;
    _selectedIds.clear();
    _selectAllMatchingCategory = false;
    _searchQuery = '';
    _selectedPeriod = null;
    _currentPage = 1;
    _lastPage = 1;
    _totalItems = 0;
    _errorMessage = null;
    notifyListeners();
  }

  void toggleItemSelection(int id) {
    if (_selectedIds.contains(id)) {
      _selectedIds.remove(id);
      _selectAllMatchingCategory = false;
    } else {
      _selectedIds.add(id);
    }
    notifyListeners();
  }

  void toggleSelectPage() {
    if (isAllPageSelected) {
      for (final item in _items) {
        _selectedIds.remove(item.id);
      }
      _selectAllMatchingCategory = false;
    } else {
      for (final item in _items) {
        _selectedIds.add(item.id);
      }
    }
    notifyListeners();
  }

  void enableSelectAllInCategory() {
    for (final item in _items) {
      _selectedIds.add(item.id);
    }
    _selectAllMatchingCategory = true;
    notifyListeners();
  }

  void clearSelection() {
    if (_selectedIds.isEmpty && !_selectAllMatchingCategory) return;
    _selectedIds.clear();
    _selectAllMatchingCategory = false;
    notifyListeners();
  }

  Future<void> fetchSummary() async {
    try {
      final response = await client.get(
        Uri.parse('$baseUrl/trash/summary'),
        headers: {'Accept': 'application/json'},
      );
      if (response.statusCode == 200) {
        final decoded = json.decode(response.body);
        if (decoded is Map<String, dynamic>) {
          final rawCounts = decoded['counts'];
          final nextCounts = <String, int>{};
          if (rawCounts is Map) {
            for (final entry in rawCounts.entries) {
              nextCounts[entry.key.toString()] =
                  (entry.value as num?)?.toInt() ?? 0;
            }
          }
          _summaryCounts = nextCounts;
          _totalTrashed = (decoded['total'] as num?)?.toInt() ?? 0;
          _restorableTotal =
              (decoded['restorable_total'] as num?)?.toInt() ?? 0;
          notifyListeners();
        }
      }
    } catch (e) {
      debugPrint('Error en fetchSummary: $e');
    }
  }

  Future<void> fetchTrash(
    String type, {
    int page = 1,
    String? search,
    String? period,
    bool keepFilters = false,
    bool refreshSummary = true,
  }) async {
    final typeChanged = _currentType != type;
    _currentType = type;

    if (!keepFilters && typeChanged) {
      _searchQuery = '';
      _selectedPeriod = null;
      _selectedIds.clear();
      _selectAllMatchingCategory = false;
    }

    if (search != null) {
      _searchQuery = search;
      _selectedIds.clear();
      _selectAllMatchingCategory = false;
    }

    _currentPage = page < 1 ? 1 : page;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final queryParams = <String, String>{
        'page': _currentPage.toString(),
        'per_page': _perPage.toString(),
      };
      if (_searchQuery.trim().isNotEmpty) {
        queryParams['search'] = _searchQuery.trim();
      }
      final effectivePeriod = period ?? _selectedPeriod;
      if (effectivePeriod != null && effectivePeriod.isNotEmpty) {
        queryParams['period'] = effectivePeriod;
      }

      final uri = Uri.parse('$baseUrl/trash/$type')
          .replace(queryParameters: queryParams);

      final futures = <Future<dynamic>>[
        client.get(uri, headers: {'Accept': 'application/json'}),
        if (refreshSummary) fetchSummary(),
      ];

      final results = await Future.wait(futures);
      final response = results.first as http.Response;

      if (response.statusCode == 200) {
        final data = json.decode(response.body) as Map<String, dynamic>;
        final rawList = (data['data'] as List?) ?? const [];
        _items = rawList
            .whereType<Map>()
            .map((e) => TrashItem.fromJson(Map<String, dynamic>.from(e), type))
            .toList();
        _currentPage = (data['current_page'] as num?)?.toInt() ?? 1;
        _lastPage = (data['last_page'] as num?)?.toInt() ?? 1;
        _totalItems = (data['total'] as num?)?.toInt() ?? _items.length;
        _perPage = (data['per_page'] as num?)?.toInt() ?? 50;
      } else if (response.statusCode == 404 &&
          const {
            'categories',
            'brands',
            'rubros',
            'offers',
            'quotes',
            'payment_methods',
            'users',
          }.contains(type)) {
        _items = [];
        _currentPage = 1;
        _lastPage = 1;
        _totalItems = 0;
        _errorMessage =
            'Esta categoría estará disponible apenas finalice la actualización del Servidor Principal a v2.2.1.';
      } else {
        _errorMessage = _parseError(response);
      }
    } catch (e) {
      _errorMessage = e.toString().replaceAll('Exception: ', '');
      debugPrint('Error en fetchTrash: $e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> applySearchAndPeriod({String? search, String? period, bool updatePeriod = false}) async {
    if (search != null) {
      _searchQuery = search;
    }
    if (updatePeriod) {
      _selectedPeriod = period;
    }
    _selectedIds.clear();
    _selectAllMatchingCategory = false;
    await fetchTrash(
      _currentType,
      page: 1,
      keepFilters: true,
      refreshSummary: false,
    );
  }

  Future<void> goToPage(int page) async {
    if (page < 1 || page > _lastPage || page == _currentPage) return;
    await fetchTrash(
      _currentType,
      page: page,
      keepFilters: true,
      refreshSummary: false,
    );
  }

  String _parseError(http.Response response) {
    try {
      final errData = json.decode(response.body);
      if (errData is Map) {
        final rawMsg =
            (errData['message'] ?? errData['error'] ?? 'Error del servidor')
                .toString();
        if (response.statusCode == 404 &&
            rawMsg.toLowerCase().contains('could not be found')) {
          return 'Esta acción estará disponible apenas finalice la actualización del Servidor Principal a v2.2.1.';
        }
        return rawMsg;
      }
      if (response.statusCode == 404) {
        return 'Esta acción estará disponible apenas finalice la actualización del Servidor Principal a v2.2.1.';
      }
      return 'Error ${response.statusCode}';
    } catch (_) {
      return 'Error ${response.statusCode}';
    }
  }

  Future<void> restoreItem(int id) async {
    _isMutating = true;
    notifyListeners();
    try {
      final response = await client.post(
        Uri.parse('$baseUrl/trash/$_currentType/$id/restore'),
        headers: _buildJsonHeaders(includeScreenPin: true),
      );
      if (response.statusCode == 200 || response.statusCode == 204) {
        _selectedIds.remove(id);
        await fetchTrash(
          _currentType,
          page: _items.length <= 1 && _currentPage > 1
              ? _currentPage - 1
              : _currentPage,
          keepFilters: true,
          refreshSummary: true,
        );
      } else {
        throw Exception(_parseError(response));
      }
    } finally {
      _isMutating = false;
      notifyListeners();
    }
  }

  Future<void> forceDeleteItem(int id) async {
    _isMutating = true;
    notifyListeners();
    try {
      final response = await client.delete(
        Uri.parse('$baseUrl/trash/$_currentType/$id/force'),
        headers: _buildJsonHeaders(includeScreenPin: true),
      );
      if (response.statusCode == 200 || response.statusCode == 204) {
        _selectedIds.remove(id);
        await fetchTrash(
          _currentType,
          page: _items.length <= 1 && _currentPage > 1
              ? _currentPage - 1
              : _currentPage,
          keepFilters: true,
          refreshSummary: true,
        );
      } else {
        throw Exception(_parseError(response));
      }
    } finally {
      _isMutating = false;
      notifyListeners();
    }
  }

  Future<TrashBatchResult> bulkRestoreSelected() async {
    if (_selectAllMatchingCategory) {
      return restoreAll(
        targetModel: _currentType,
        useCurrentFilters: true,
      );
    }

    final ids = _selectedIds.toList();
    _isMutating = true;
    notifyListeners();
    try {
      final response = await client.post(
        Uri.parse('$baseUrl/trash/$_currentType/bulk-restore'),
        headers: _buildJsonHeaders(includeScreenPin: true),
        body: json.encode({'ids': ids}),
      );
      if (response.statusCode == 200) {
        final result = TrashBatchResult.fromJson(
          json.decode(response.body) as Map<String, dynamic>,
        );
        clearSelection();
        await fetchTrash(
          _currentType,
          page: 1,
          keepFilters: true,
          refreshSummary: true,
        );
        return result;
      }
      throw Exception(_parseError(response));
    } finally {
      _isMutating = false;
      notifyListeners();
    }
  }

  Future<TrashBatchResult> restoreAll({
    String targetModel = 'all',
    bool useCurrentFilters = false,
  }) async {
    _isMutating = true;
    notifyListeners();
    try {
      final payload = <String, dynamic>{
        'model': targetModel,
      };
      if (useCurrentFilters && targetModel != 'all') {
        if (_searchQuery.trim().isNotEmpty) {
          payload['search'] = _searchQuery.trim();
        }
        if (_selectedPeriod != null && _selectedPeriod!.isNotEmpty) {
          payload['period'] = _selectedPeriod;
        }
      }

      final response = await client.post(
        Uri.parse('$baseUrl/trash/restore-all'),
        headers: _buildJsonHeaders(includeScreenPin: true),
        body: json.encode(payload),
      );
      if (response.statusCode == 200) {
        final result = TrashBatchResult.fromJson(
          json.decode(response.body) as Map<String, dynamic>,
        );
        clearSelection();
        await fetchTrash(
          _currentType,
          page: 1,
          keepFilters: true,
          refreshSummary: true,
        );
        return result;
      }
      throw Exception(_parseError(response));
    } finally {
      _isMutating = false;
      notifyListeners();
    }
  }

  Future<TrashBatchResult> bulkForceDeleteSelected({
    required String adminPin,
  }) async {
    if (_selectAllMatchingCategory) {
      return emptyTrash(
        targetModel: _currentType,
        adminPin: adminPin,
        useCurrentFilters: true,
      );
    }

    final ids = _selectedIds.toList();
    _isMutating = true;
    notifyListeners();
    try {
      final response = await client.post(
        Uri.parse('$baseUrl/trash/$_currentType/bulk-force-delete'),
        headers: _buildJsonHeaders(includeScreenPin: false),
        body: json.encode({
          'ids': ids,
          'admin_pin': adminPin.trim(),
        }),
      );
      if (response.statusCode == 200) {
        final result = TrashBatchResult.fromJson(
          json.decode(response.body) as Map<String, dynamic>,
        );
        clearSelection();
        await fetchTrash(
          _currentType,
          page: 1,
          keepFilters: true,
          refreshSummary: true,
        );
        return result;
      }
      throw Exception(_parseError(response));
    } finally {
      _isMutating = false;
      notifyListeners();
    }
  }

  Future<TrashBatchResult> emptyTrash({
    String targetModel = 'all',
    required String adminPin,
    bool useCurrentFilters = false,
  }) async {
    _isMutating = true;
    notifyListeners();
    try {
      final payload = <String, dynamic>{
        'model': targetModel,
        'admin_pin': adminPin.trim(),
      };
      if (useCurrentFilters && targetModel != 'all') {
        if (_searchQuery.trim().isNotEmpty) {
          payload['search'] = _searchQuery.trim();
        }
        if (_selectedPeriod != null && _selectedPeriod!.isNotEmpty) {
          payload['period'] = _selectedPeriod;
        }
      }

      final response = await client.post(
        Uri.parse('$baseUrl/trash/empty'),
        headers: _buildJsonHeaders(includeScreenPin: false),
        body: json.encode(payload),
      );
      if (response.statusCode == 200) {
        final result = TrashBatchResult.fromJson(
          json.decode(response.body) as Map<String, dynamic>,
        );
        clearSelection();
        await fetchTrash(
          _currentType,
          page: 1,
          keepFilters: true,
          refreshSummary: true,
        );
        return result;
      }
      throw Exception(_parseError(response));
    } finally {
      _isMutating = false;
      notifyListeners();
    }
  }
}
