import 'package:flutter/material.dart';
import '../../data/quote_repository.dart';
import 'package:frontend_desktop/features/catalog/domain/entities/product.dart';
import 'package:frontend_desktop/features/pos/domain/entities/cart_item.dart';

/// QuoteProvider reutiliza el motor de precios CartItem del POS (Principio DRY).
/// Todos los cálculos de precio (override fijo / % global / listas custom)
/// ocurren dentro de CartItem.unitPrice, idéntico a la pantalla de ventas.
class QuoteProvider extends ChangeNotifier {
  final QuoteRepository repository;

  QuoteProvider({required this.repository});

  // ── Carrito con motor híbrido ──────────────────────────────────────────────
  final List<CartItem> _cart = [];
  List<CartItem> get cart => List.unmodifiable(_cart);

  double get cartTotal => _cart.fold(0, (s, i) => s + i.subtotal);

  // ── Tier de precio activo (sincronizado con todo el carrito) ───────────────
  PriceTier _activeTier = PriceTier.base;
  PriceTier get activeTier => _activeTier;

  String? _customTierLabel;
  String? get customTierLabel => _customTierLabel;

  double _wholesaleFactor = 1.0; // Hardcode removido
  double _cardFactor = 1.0;      // Hardcode removido
  double _customFactor = 1.0;
  bool _ignoreFixedPrices = false;

  // Getters públicos para que la UI pueda leer los factores en preview
  double get wholesaleFactor => _wholesaleFactor;
  double get cardFactor => _cardFactor;
  double get customFactor => _customFactor;
  bool get ignoreFixedPrices => _ignoreFixedPrices;

  /// Inyecta externamente los factores globales desde SettingsProvider.
  /// Llamar una vez al abrir la pantalla de presupuestos.
  void setGlobalFactors({
    double? wholesale,
    double? card,
    bool? ignoreFixedPrices,
  }) {
    _wholesaleFactor = wholesale ?? 1.0;
    _cardFactor = card ?? 1.0;
    if (ignoreFixedPrices != null) {
      _ignoreFixedPrices = ignoreFixedPrices;
    }
    // Actualizar items ya en el carrito
    _applyTierToCart();
    notifyListeners();
  }

  /// Cambia la lista de precios para todo el carrito (mismo comportamiento que POS).
  void setPriceTier(
    PriceTier tier, {
    double? customFactor,
    String? customLabel,
  }) {
    _activeTier = tier;
    if (tier == PriceTier.custom && customFactor != null) {
      _customFactor = customFactor;
      _customTierLabel = customLabel;
    } else {
      if (tier != PriceTier.custom) {
        _customTierLabel = null;
        _customFactor = 1.0;
      }
    }
    _applyTierToCart();
    notifyListeners();
  }

  /// Aplica el tier activo a todos los items del carrito.
  void _applyTierToCart() {
    for (final item in _cart) {
      item.activeTier = _activeTier;
      item.wholesaleFactor = _wholesaleFactor;
      item.cardFactor = _cardFactor;
      item.customFactor = _customFactor;
      item.customTierLabel = _customTierLabel;
      item.ignoreFixedPrices = _ignoreFixedPrices;
    }
  }

  /// Label de la lista activa para enviar al backend y mostrar en PDF.
  String get activePriceListKey {
    switch (_activeTier) {
      case PriceTier.wholesale: return 'wholesale';
      case PriceTier.card:      return 'card';
      case PriceTier.custom:    return _customTierLabel ?? 'custom';
      case PriceTier.base:      return 'base';
    }
  }

  /// Label legible del tier activo para mostrar en la UI.
  String get activePriceListLabel {
    switch (_activeTier) {
      case PriceTier.wholesale: return 'Mayorista';
      case PriceTier.card:      return 'Tarjeta';
      case PriceTier.custom:    return _customTierLabel ?? 'Custom';
      case PriceTier.base:      return 'Lista Base';
    }
  }

  Color get activePriceListColor {
    switch (_activeTier) {
      case PriceTier.wholesale: return const Color(0xFF3949AB); // indigo
      case PriceTier.card:      return const Color(0xFF00695C); // teal
      case PriceTier.custom:    return const Color(0xFF6A1B9A); // purple
      case PriceTier.base:      return const Color(0xFF2E7D32); // green
    }
  }

  void addToCart(
    Product product, {
    double quantity = 1,
    String? customDetails,
    bool? ignoreFixedPrices,
    CartItem? replacingItem,
  }) {
    if (ignoreFixedPrices != null) {
      _ignoreFixedPrices = ignoreFixedPrices;
    }
    final cleanDetails = customDetails?.trim();
    final hasCustomDetails = cleanDetails != null && cleanDetails.isNotEmpty;

    if (replacingItem != null) {
      final idx = _cart.indexOf(replacingItem);
      if (idx >= 0) {
        final productChanged = _cart[idx].product.id != product.id;
        _cart[idx].product = product;
        _cart[idx].quantity = quantity;
        _cart[idx].customDetails = hasCustomDetails ? cleanDetails : null;
        _cart[idx].activeTier = _activeTier;
        _cart[idx].wholesaleFactor = _wholesaleFactor;
        _cart[idx].cardFactor = _cardFactor;
        _cart[idx].customFactor = _customFactor;
        _cart[idx].customTierLabel = _customTierLabel;
        _cart[idx].ignoreFixedPrices = _ignoreFixedPrices;
        if (productChanged) {
          _cart[idx].manualUnitPrice = null;
          _cart[idx].manualCostPrice = null;
          _cart[idx].agreedUnitPrice = null;
          _cart[idx].manualSubtotal = null;
          _cart[idx].customDescription = null;
        }
        notifyListeners();
        return;
      }
    }

    // Si ya existe el mismo producto con el mismo tier y sin desglose específico, sumar cantidad
    final existingIdx = hasCustomDetails
        ? -1
        : _cart.indexWhere(
            (i) =>
                i.product.id == product.id &&
                i.activeTier == _activeTier &&
                (i.customDetails == null || i.customDetails!.trim().isEmpty),
          );

    if (existingIdx >= 0) {
      _cart[existingIdx].quantity += quantity;
    } else {
      _cart.add(CartItem(
        product: product,
        quantity: quantity,
        activeTier: _activeTier,
        wholesaleFactor: _wholesaleFactor,
        cardFactor: _cardFactor,
        customFactor: _customFactor,
        customTierLabel: _customTierLabel,
        ignoreFixedPrices: _ignoreFixedPrices,
        customDetails: hasCustomDetails ? cleanDetails : null,
      ));
    }
    notifyListeners();
  }

  void removeFromCart(CartItem item) {
    _cart.remove(item);
    notifyListeners();
  }

  void updateQuantity(CartItem item, double qty) {
    if (qty <= 0) {
      _cart.remove(item);
    } else {
      item.quantity = qty;
    }
    notifyListeners();
  }

  void clearCart() {
    _cart.clear();
    notifyListeners();
  }

  // ── Estado de pantalla ────────────────────────────────────────────────────
  bool _isLoading = false;
  String? _errorMessage;
  Quote? _lastCreatedQuote;

  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  Quote? get lastCreatedQuote => _lastCreatedQuote;

  // ── Historial (lista rápida) ──────────────────────────────────────────────
  List<Quote> _quotes = [];
  List<Quote> get quotes => List.unmodifiable(_quotes);

  // ── Acciones ──────────────────────────────────────────────────────────────

  /// Genera el presupuesto y lo guarda en el backend.
  /// El precio de cada item se calcula dinámicamente vía CartItem.unitPrice.
  /// NUNCA modifica stock.
  Future<Quote?> generateQuote({
    String? customerName,
    String? customerPhone,
    String? notes,
    String? validUntil,
    int? userId,
  }) async {
    if (_cart.isEmpty) return null;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      // Serializar CartItem → QuoteItem usando precios calculados por el motor híbrido
      final items = _cart.map((c) => QuoteItem(
        productId: c.product.id,
        productName: c.effectiveDisplayName,
        customDetails: c.customDetails,
        unitPrice: c.unitPrice,    // Motor híbrido: override o % global
        quantity: c.quantity,
        subtotal: c.subtotal,
        product: c.product,
        imageUrl: c.product.imageUrl,
      )).toList();

      final quote = await repository.createQuote(
        items: items,
        customerName: customerName,
        customerPhone: customerPhone,
        notes: notes,
        validUntil: validUntil,
        userId: userId,
        priceList: activePriceListKey,  // ← guardamos la lista usada en BD
      );

      // Enriquecer items del quote con los datos del carrito en memoria (product e imageUrl),
      // priorizando correlación posicional para no mezclar dos líneas con el mismo SKU.
      final cartByProductId = {for (final c in _cart) c.product.id: c};
      final cartByName = {for (final c in _cart) c.product.name: c};
      final enrichedItems = <QuoteItem>[];
      for (var i = 0; i < quote.items.length; i++) {
        final it = quote.items[i];
        if (it.product != null && it.imageUrl != null) {
          enrichedItems.add(it);
          continue;
        }
        CartItem? positionalMatch;
        if (i < _cart.length) {
          final candidate = _cart[i];
          if ((it.productId != null && it.productId == candidate.product.id) ||
              it.productName == candidate.effectiveDisplayName) {
            positionalMatch = candidate;
          }
        }
        final match = positionalMatch ??
            (it.productId != null ? cartByProductId[it.productId] : null) ??
            cartByName[it.productName];
        if (match != null) {
          enrichedItems.add(QuoteItem(
            productId: it.productId ?? match.product.id,
            productName: it.productName,
            customDetails: it.customDetails ?? match.customDetails,
            unitPrice: it.unitPrice,
            quantity: it.quantity,
            subtotal: it.subtotal,
            product: it.product ?? match.product,
            imageUrl: it.imageUrl ?? match.product.imageUrl,
          ));
        } else {
          enrichedItems.add(it);
        }
      }

      final enrichedQuote = Quote(
        id: quote.id,
        quoteNumber: quote.quoteNumber,
        status: quote.status,
        subtotal: quote.subtotal,
        total: quote.total,
        customerName: quote.customerName,
        customerPhone: quote.customerPhone,
        notes: quote.notes,
        validUntil: quote.validUntil,
        items: enrichedItems,
        createdAt: quote.createdAt,
        priceList: quote.priceList,
      );

      _lastCreatedQuote = enrichedQuote;
      _cart.clear();
      return enrichedQuote;
    } catch (e) {
      _errorMessage = e.toString().replaceFirst('Exception: ', '');
      return null;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> loadQuotes({String? search, String? status}) async {
    _isLoading = true;
    _errorMessage = null;   // ← reset para que no queden errores colgados
    notifyListeners();
    try {
      _quotes = await repository.listQuotes(search: search, status: status);
    } catch (e) {
      _errorMessage = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> updateQuoteStatus(int quoteId, String status) async {
    _isLoading = true;
    notifyListeners();
    try {
      final updatedQuote = await repository.updateStatus(quoteId, status);
      final index = _quotes.indexWhere((q) => q.id == quoteId);
      if (index >= 0) {
        _quotes[index] = updatedQuote;
      }
    } catch (e) {
      _errorMessage = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<Quote?> editQuote(
    int quoteId, {
    String? customerName,
    String? customerPhone,
    String? notes,
    String? validUntil,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final updated = await repository.updateQuote(
        quoteId,
        customerName: customerName,
        customerPhone: customerPhone,
        notes: notes,
        validUntil: validUntil,
      );
      final index = _quotes.indexWhere((q) => q.id == quoteId);
      if (index >= 0) _quotes[index] = updated;
      return updated;
    } catch (e) {
      _errorMessage = e.toString().replaceFirst('Exception: ', '');
      return null;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<bool> deleteQuote(int quoteId) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await repository.deleteQuote(quoteId);
      _quotes.removeWhere((q) => q.id == quoteId);
      return true;
    } catch (e) {
      _errorMessage = e.toString().replaceFirst('Exception: ', '');
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }
}
