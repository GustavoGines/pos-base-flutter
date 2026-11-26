import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../../../core/presentation/widgets/app_modal_shell.dart';
import '../../../../core/presentation/widgets/global_app_bar.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/snack_bar_service.dart';
import '../../../cash_movements/providers/cash_movement_provider.dart';
import '../../../cash_movements/providers/expense_category_provider.dart';
import '../../../cash_register/presentation/providers/cash_register_provider.dart';
import '../../../catalog/presentation/providers/catalog_provider.dart';
import '../../../customers/providers/customer_provider.dart';
import '../../../offers/presentation/providers/offer_provider.dart';
import '../../../pos/presentation/providers/pos_provider.dart';
import '../../../quotes/presentation/providers/quote_provider.dart';
import '../../../reports/presentation/providers/inventory_alerts_provider.dart';
import '../../../reports/presentation/providers/reports_provider.dart';
import '../../../suppliers/providers/supplier_provider.dart';
import '../../../users/presentation/providers/users_provider.dart';
import '../../providers/trash_provider.dart';

class TrashScreen extends StatefulWidget {
  const TrashScreen({super.key});

  @override
  State<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends State<TrashScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final provider = context.read<TrashProvider>();
      _searchCtrl.text = provider.searchQuery;
      provider.fetchTrash(provider.currentType);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  static T? _maybeRead<T>(BuildContext context) {
    try {
      return Provider.of<T>(context, listen: false);
    } catch (_) {
      return null;
    }
  }

  Future<void> _refreshAffectedProviders(Set<String> restoredModels) async {
    if (!mounted || restoredModels.isEmpty) return;

    final isAll = restoredModels.contains('all');
    bool touches(List<String> keys) =>
        isAll || keys.any((k) => restoredModels.contains(k));

    final catalogProv = _maybeRead<CatalogProvider>(context);
    final customerProv = _maybeRead<CustomerProvider>(context);
    final supplierProv = _maybeRead<SupplierProvider>(context);
    final cashRegisterProv = _maybeRead<CashRegisterProvider>(context);
    final alertsProv = _maybeRead<InventoryAlertsProvider>(context);
    final reportsProv = _maybeRead<ReportsProvider>(context);
    final offerProv = _maybeRead<OfferProvider>(context);
    final quoteProv = _maybeRead<QuoteProvider>(context);
    final usersProv = _maybeRead<UsersProvider>(context);
    final expenseCatProv = _maybeRead<ExpenseCategoryProvider>(context);
    final cashMovProv = _maybeRead<CashMovementProvider>(context);
    final posProv = _maybeRead<PosProvider>(context);

    if (touches(const [
      'products',
      'categories',
      'brands',
      'rubros',
      'customers',
      'suppliers',
      'supplier_invoices',
      'expense_categories',
    ])) {
      reportsProv?.clearCachedData();
    }

    final tasks = <Future<void>>[];

    if (touches(const ['categories', 'brands', 'rubros'])) {
      if (catalogProv != null) {
        tasks.add(catalogProv.loadMetadata(force: true).catchError((_) {}));
        tasks.add(catalogProv.loadBrands().catchError((_) {}));
        tasks.add(catalogProv.loadRubros().catchError((_) {}));
      }
    }

    if (touches(const [
      'products',
      'categories',
      'brands',
      'rubros',
      'supplier_invoices',
    ])) {
      if (catalogProv != null) {
        tasks.add(catalogProv.loadProducts().catchError((_) {}));
      }
      if (alertsProv != null) {
        tasks.add(alertsProv.fetchAlerts().catchError((_) {}));
      }
    }

    if (touches(const ['customers']) && customerProv != null) {
      tasks.add(customerProv.fetchCustomers().catchError((_) {}));
    }

    if (touches(const ['suppliers', 'supplier_invoices']) &&
        supplierProv != null) {
      tasks.add(supplierProv.fetchSuppliers().catchError((_) {}));
    }

    if (touches(const ['cash_registers']) && cashRegisterProv != null) {
      tasks.add(cashRegisterProv.loadRegisters().catchError((_) {}));
    }

    if (touches(const ['expense_categories'])) {
      if (expenseCatProv != null) {
        tasks.add(expenseCatProv.fetchCategories().catchError((_) {}));
      }
      if (cashMovProv != null) {
        tasks.add(cashMovProv.fetchMovements(refresh: true).catchError((_) {}));
      }
    }

    if (touches(const ['offers']) && offerProv != null) {
      tasks.add(offerProv.loadActiveOffers().catchError((_) {}));
      tasks.add(offerProv.loadAllOffers().catchError((_) {}));
    }

    if (touches(const ['quotes']) && quoteProv != null) {
      tasks.add(quoteProv.loadQuotes().catchError((_) {}));
    }

    if (touches(const ['users']) && usersProv != null) {
      tasks.add(usersProv.loadUsers().catchError((_) {}));
    }

    if (touches(const ['payment_methods']) && posProv != null) {
      tasks.add(posProv.loadPaymentMethods().catchError((_) {}));
    }

    if (tasks.isNotEmpty) {
      await Future.wait(tasks);
    }
  }

  void _onSearchChanged(String val) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 320), () {
      if (!mounted) return;
      context.read<TrashProvider>().applySearchAndPeriod(search: val);
    });
  }

  String _formatDeletedDate(DateTime dt) {
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final yyyy = dt.year.toString();
    final hh = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$dd/$mm/$yyyy $hh:$min';
  }

  void _confirmSingleAction(bool isRestore, TrashItem item) {
    final provider = context.read<TrashProvider>();
    final currentModel = provider.currentType;
    final isInvoiceRestore = isRestore && currentModel == 'supplier_invoices';

    showDialog<void>(
      context: context,
      builder: (ctx) => AppModalShell(
        title: isRestore ? 'Restaurar Elemento' : 'Destruir Permanentemente',
        icon: isRestore ? Icons.restore_rounded : Icons.delete_forever_rounded,
        accent: isRestore ? AppModalAccent.emerald : AppModalAccent.red,
        compact: true,
        maxWidth: 460,
        useAlertDialogWrapper: true,
        onClose: () => Navigator.pop(ctx),
        bodyPadding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isRestore
                  ? '¿Deseás restaurar "${item.title}"? Volverá a estar activo en el sistema.'
                  : '¿Estás seguro de ELIMINAR PERMANENTEMENTE "${item.title}"? Esta acción no se puede deshacer.',
              style: const TextStyle(fontSize: 13.5, height: 1.4),
            ),
            if (isInvoiceRestore) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFCD34D)),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded,
                        size: 18, color: Color(0xFFB45309)),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Al restaurar este comprobante se reaplicará automáticamente el ingreso de stock y el saldo deudor en la cuenta del proveedor.',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: Color(0xFF92400E),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        footerActions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor:
                  isRestore ? AppColors.emerald : AppColors.danger,
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                if (isRestore) {
                  await provider.restoreItem(item.id);
                  await _refreshAffectedProviders({currentModel});
                  if (mounted) {
                    SnackBarService.success(
                      context,
                      'Elemento restaurado exitosamente.',
                    );
                  }
                } else {
                  await provider.forceDeleteItem(item.id);
                  if (mounted) {
                    SnackBarService.success(
                      context,
                      'Elemento eliminado permanentemente.',
                    );
                  }
                }
              } catch (e) {
                if (mounted) {
                  SnackBarService.error(
                    context,
                    e.toString().replaceAll('Exception: ', ''),
                  );
                }
              }
            },
            child: Text(isRestore ? 'Restaurar' : 'Destruir'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmBulkOrGlobalRestore({
    required bool isGlobalAll,
    required bool onlySelected,
  }) async {
    final provider = context.read<TrashProvider>();
    final targetModel = isGlobalAll ? 'all' : provider.currentType;
    final count = isGlobalAll
        ? provider.restorableTotal
        : (onlySelected
            ? provider.effectiveSelectedCount
            : provider.totalItems);

    if (count <= 0) return;

    final includesInvoices = isGlobalAll
        ? provider.countFor('supplier_invoices') > 0
        : targetModel == 'supplier_invoices';

    final title = isGlobalAll
        ? 'Restaurar Toda la Papelera'
        : (onlySelected
            ? 'Restaurar Seleccionados ($count)'
            : 'Restaurar ${provider.currentCategorySpec.label} ($count)');

    final description = isGlobalAll
        ? 'Se restaurarán en orden jerárquico seguro hasta $count elemento(s) de todas las categorías (los movimientos de caja anulados se omiten automáticamente por seguridad contable).'
        : '¿Deseás restaurar $count elemento(s) de ${provider.currentCategorySpec.label}? Si alguno presenta colisión con un registro activo, se omitirá de forma segura informando el detalle.';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppModalShell(
        title: title,
        icon: Icons.settings_backup_restore_rounded,
        accent: AppModalAccent.emerald,
        compact: true,
        maxWidth: 480,
        useAlertDialogWrapper: true,
        onClose: () => Navigator.pop(ctx, false),
        bodyPadding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              description,
              style: const TextStyle(fontSize: 13.5, height: 1.45),
            ),
            if (includesInvoices) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFCD34D)),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded,
                        size: 18, color: Color(0xFFB45309)),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Incluye Facturas de Proveedor: al restaurarse volverán a sumar stock y saldo deudor en los proveedores correspondientes.',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: Color(0xFF92400E),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        footerActions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton.icon(
            key: const Key('trash_confirm_restore_btn'),
            style: FilledButton.styleFrom(backgroundColor: AppColors.emerald),
            icon: const Icon(Icons.restore_rounded, size: 18),
            label: Text('Restaurar ($count)'),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    try {
      final TrashBatchResult result;
      if (isGlobalAll) {
        result = await provider.restoreAll(targetModel: 'all');
      } else if (onlySelected) {
        result = await provider.bulkRestoreSelected();
      } else {
        result = await provider.restoreAll(
          targetModel: targetModel,
          useCurrentFilters: true,
        );
      }

      final touched = isGlobalAll
          ? (result.byModel.keys.isNotEmpty
              ? result.byModel.keys.toSet()
              : <String>{'all'})
          : <String>{targetModel};

      if (result.processedCount > 0) {
        await _refreshAffectedProviders(touched);
      }

      if (!mounted) return;
      if (result.skippedCount > 0) {
        await _showBatchResultDialog(result: result, isDestructive: false);
      } else {
        SnackBarService.success(context, result.message);
      }
    } catch (e) {
      if (mounted) {
        SnackBarService.error(
          context,
          e.toString().replaceAll('Exception: ', ''),
        );
      }
    }
  }

  Future<void> _openDestructivePinDialog({
    required bool isGlobalAll,
    required bool onlySelected,
  }) async {
    final provider = context.read<TrashProvider>();
    final targetModel = isGlobalAll ? 'all' : provider.currentType;
    final count = isGlobalAll
        ? provider.totalTrashed
        : (onlySelected
            ? provider.effectiveSelectedCount
            : provider.totalItems);

    if (count <= 0) return;

    final result = await showDialog<TrashBatchResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _TrashDestructiveConfirmDialog(
        provider: provider,
        targetModel: targetModel,
        isGlobalAll: isGlobalAll,
        onlySelected: onlySelected,
        targetCount: count,
      ),
    );

    if (result == null || !mounted) return;

    if (result.skippedCount > 0) {
      await _showBatchResultDialog(result: result, isDestructive: true);
    } else {
      SnackBarService.success(context, result.message);
    }
  }

  Future<void> _showBatchResultDialog({
    required TrashBatchResult result,
    required bool isDestructive,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AppModalShell(
        title: isDestructive
            ? 'Resumen de Eliminación Permanente'
            : 'Resumen de Restauración en Lote',
        subtitle: result.message,
        icon: isDestructive
            ? Icons.shield_outlined
            : Icons.assignment_turned_in_outlined,
        accent: result.processedCount > 0
            ? AppModalAccent.amber
            : AppModalAccent.red,
        maxWidth: 560,
        onClose: () => Navigator.pop(ctx),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                _SummaryStatChip(
                  label: isDestructive
                      ? 'Destruidos: ${result.processedCount}'
                      : 'Restaurados: ${result.processedCount}',
                  bgColor: const Color(0xFFECFDF5),
                  fgColor: const Color(0xFF047857),
                ),
                _SummaryStatChip(
                  label: isDestructive
                      ? 'Protegidos por historial: ${result.skippedCount}'
                      : 'Omitidos por conflicto: ${result.skippedCount}',
                  bgColor: const Color(0xFFFFFBEB),
                  fgColor: const Color(0xFFB45309),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              isDestructive
                  ? 'Registros conservados en la papelera por seguridad contable:'
                  : 'Registros que requieren revisión manual:',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.surfaceMuted,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.border),
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(10),
                  itemCount: result.skippedDetails.length,
                  separatorBuilder: (_, __) =>
                      const Divider(height: 12, color: AppColors.border),
                  itemBuilder: (_, idx) {
                    final sk = result.skippedDetails[idx];
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          isDestructive
                              ? Icons.lock_clock_outlined
                              : Icons.error_outline_rounded,
                          size: 16,
                          color: const Color(0xFFB45309),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                sk.title,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                sk.reason,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textSecondary,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.scaffoldBg,
      appBar: const GlobalAppBar(
        currentRoute: '/trash',
        title: 'Papelera de Reciclaje',
        showBackButton: true,
      ),
      body: Consumer<TrashProvider>(
        builder: (context, provider, _) {
          return LayoutBuilder(
            builder: (context, constraints) {
              final isCompact = constraints.maxWidth < 880;
              if (isCompact) {
                return Column(
                  children: [
                    _buildCompactCategoryStrip(provider),
                    Expanded(child: _buildRightWorkspace(provider)),
                  ],
                );
              }
              return Row(
                children: [
                  _buildLeftSidebar(provider),
                  Expanded(child: _buildRightWorkspace(provider)),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildLeftSidebar(TrashProvider provider) {
    final groups = <String, List<TrashCategorySpec>>{};
    for (final spec in TrashProvider.categories) {
      groups.putIfAbsent(spec.group, () => []).add(spec);
    }

    return Container(
      width: 292,
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(right: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [AppColors.navyStart, AppColors.navyEnd],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.restore_from_trash_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Papelera',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          Text(
                            '${provider.totalTrashed} elemento(s) en total',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.darkSubtitle,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonalIcon(
                        key: const Key('trash_global_restore_all_btn'),
                        style: FilledButton.styleFrom(
                          backgroundColor:
                              AppColors.emerald.withValues(alpha: 0.2),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 8),
                          textStyle: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        icon: const Icon(Icons.restore_rounded, size: 15),
                        label: const Text(
                          'Restaurar todo',
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: provider.isMutating ||
                                provider.restorableTotal == 0
                            ? null
                            : () => _confirmBulkOrGlobalRestore(
                                  isGlobalAll: true,
                                  onlySelected: false,
                                ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        key: const Key('trash_global_empty_btn'),
                        style: FilledButton.styleFrom(
                          backgroundColor:
                              AppColors.danger.withValues(alpha: 0.22),
                          foregroundColor: const Color(0xFFFECACA),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 8),
                          textStyle: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        icon:
                            const Icon(Icons.delete_forever_rounded, size: 15),
                        label: const Text(
                          'Vaciar todo',
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed:
                            provider.isMutating || provider.totalTrashed == 0
                                ? null
                                : () => _openDestructivePinDialog(
                                      isGlobalAll: true,
                                      onlySelected: false,
                                    ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                for (final entry in groups.entries) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: Text(
                      entry.key.toUpperCase(),
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                  for (final spec in entry.value)
                    _buildNavTile(provider, spec),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactCategoryStrip(TrashProvider provider) {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final spec in TrashProvider.categories)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      selected: provider.currentType == spec.key,
                      label: Text(
                        '${spec.label} (${provider.countFor(spec.key)})',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onSelected: (sel) {
                        if (sel && provider.currentType != spec.key) {
                          _searchCtrl.clear();
                          provider.fetchTrash(spec.key);
                        }
                      },
                    ),
                  ),
              ],
            ),
          ),
          if (provider.totalTrashed > 0) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.restore_rounded, size: 16),
                  label: Text('Restaurar todo (${provider.restorableTotal})'),
                  onPressed:
                      provider.isMutating || provider.restorableTotal == 0
                          ? null
                          : () => _confirmBulkOrGlobalRestore(
                                isGlobalAll: true,
                                onlySelected: false,
                              ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                  icon: const Icon(Icons.delete_forever_rounded, size: 16),
                  label: Text('Vaciar papelera (${provider.totalTrashed})'),
                  onPressed: provider.isMutating
                      ? null
                      : () => _openDestructivePinDialog(
                            isGlobalAll: true,
                            onlySelected: false,
                          ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildNavTile(TrashProvider provider, TrashCategorySpec spec) {
    final isActive = provider.currentType == spec.key;
    final count = provider.countFor(spec.key);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: isActive ? AppColors.primarySoft : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: Key('trash_tab_${spec.key}'),
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            if (!isActive) {
              _searchCtrl.clear();
              provider.fetchTrash(spec.key);
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(
              children: [
                Icon(
                  spec.icon,
                  size: 19,
                  color: isActive ? AppColors.primaryDark : AppColors.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    spec.label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                      color: isActive ? AppColors.primaryDark : AppColors.textPrimary,
                    ),
                  ),
                ),
                if (count > 0)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: isActive ? AppColors.primary : AppColors.surfaceAlt,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      count.toString(),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: isActive ? Colors.white : AppColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRightWorkspace(TrashProvider provider) {
    final spec = provider.currentCategorySpec;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Barra Superior: Título de pestaña, buscador, filtros y acciones de categoría
        Container(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 14),
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(bottom: BorderSide(color: AppColors.border)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(spec.icon, color: AppColors.primary, size: 22),
                      const SizedBox(width: 10),
                      Text(
                        spec.label,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceAlt,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${provider.totalItems}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (provider.currentCategoryAllowsRestore)
                        OutlinedButton.icon(
                          key: const Key('trash_tab_restore_all_btn'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF047857),
                            side: const BorderSide(color: Color(0xFF6EE7B7)),
                          ),
                          icon: const Icon(Icons.restore_rounded, size: 17),
                          label: Text(
                              'Restaurar pestaña (${provider.totalItems})'),
                          onPressed:
                              provider.isMutating || provider.totalItems == 0
                                  ? null
                                  : () => _confirmBulkOrGlobalRestore(
                                        isGlobalAll: false,
                                        onlySelected: false,
                                      ),
                        ),
                      OutlinedButton.icon(
                        key: const Key('trash_tab_empty_btn'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.danger,
                          side: const BorderSide(color: Color(0xFFFCA5A5)),
                        ),
                        icon: const Icon(Icons.cleaning_services_rounded,
                            size: 17),
                        label: const Text('Vaciar pestaña'),
                        onPressed:
                            provider.isMutating || provider.totalItems == 0
                                ? null
                                : () => _openDestructivePinDialog(
                                      isGlobalAll: false,
                                      onlySelected: false,
                                    ),
                      ),
                      IconButton(
                        tooltip: 'Actualizar',
                        icon: const Icon(Icons.refresh_rounded),
                        onPressed: provider.isLoading || provider.isMutating
                            ? null
                            : () => provider.fetchTrash(
                                  provider.currentType,
                                  page: provider.currentPage,
                                  keepFilters: true,
                                ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 340,
                    child: TextField(
                      key: const Key('trash_search_input'),
                      controller: _searchCtrl,
                      onChanged: _onSearchChanged,
                      decoration: InputDecoration(
                        hintText: 'Buscar en ${spec.label.toLowerCase()}...',
                        prefixIcon: const Icon(Icons.search_rounded, size: 19),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close_rounded, size: 17),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  provider.applySearchAndPeriod(search: '');
                                },
                              )
                            : null,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                  _buildPeriodFilterChips(provider),
                ],
              ),
            ],
          ),
        ),

        // Barra Contextual de Selección Múltiple
        if (provider.effectiveSelectedCount > 0)
          _buildBulkSelectionBar(provider),

        // Banner tipo Gmail para seleccionar todos los elementos de la categoría si superan la página
        if (provider.isAllPageSelected &&
            !provider.selectAllMatchingCategory &&
            provider.totalItems > provider.items.length)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            color: AppColors.primarySoft,
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Se seleccionaron los ${provider.items.length} elementos de esta página.',
                  style: const TextStyle(
                      fontSize: 12.5, color: AppColors.textPrimary),
                ),
                TextButton(
                  onPressed: provider.enableSelectAllInCategory,
                  child: Text(
                    'Seleccionar los ${provider.totalItems} elementos de ${spec.label}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),

        // Cabecera de selección de página + paginación
        if (!provider.isLoading && provider.items.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
            decoration: const BoxDecoration(
              color: AppColors.surfaceMuted,
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 6,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: provider.toggleSelectPage,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        key: const Key('trash_select_page_checkbox'),
                        value: provider.isAllPageSelected,
                        onChanged: (_) => provider.toggleSelectPage(),
                        visualDensity: VisualDensity.compact,
                      ),
                      Text(
                        'Seleccionar página (${provider.items.length})',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                _buildPaginationControls(provider),
              ],
            ),
          ),

        if (provider.isMutating)
          const LinearProgressIndicator(minHeight: 2),

        // Listado principal
        Expanded(
          child: provider.isLoading
              ? const Center(child: CircularProgressIndicator())
              : provider.errorMessage != null
                  ? _buildErrorState(provider)
                  : provider.items.isEmpty
                      ? _buildEmptyState(provider)
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                          itemCount: provider.items.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final item = provider.items[index];
                            return _buildTrashItemCard(provider, item);
                          },
                        ),
        ),
      ],
    );
  }

  Widget _buildPeriodFilterChips(TrashProvider provider) {
    const options = <MapEntry<String?, String>>[
      MapEntry(null, 'Todos'),
      MapEntry('today', 'Hoy'),
      MapEntry('7d', 'Últimos 7 días'),
      MapEntry('30d_plus', '+30 días'),
    ];

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final opt in options)
          ChoiceChip(
            selected: provider.selectedPeriod == opt.key,
            label: Text(opt.value, style: const TextStyle(fontSize: 12)),
            visualDensity: VisualDensity.compact,
            onSelected: (_) => provider.applySearchAndPeriod(
              period: opt.key,
              updatePeriod: true,
            ),
          ),
      ],
    );
  }

  Widget _buildBulkSelectionBar(TrashProvider provider) {
    final count = provider.effectiveSelectedCount;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
      decoration: const BoxDecoration(
        color: AppColors.navyStart,
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.checklist_rounded,
                  color: Colors.white, size: 19),
              const SizedBox(width: 8),
              Text(
                '$count elemento(s) seleccionado(s)',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (provider.currentCategoryAllowsRestore)
                FilledButton.icon(
                  key: const Key('trash_bulk_restore_btn'),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.emerald,
                    foregroundColor: Colors.white,
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.restore_rounded, size: 17),
                  label: Text('Restaurar ($count)'),
                  onPressed: provider.isMutating
                      ? null
                      : () => _confirmBulkOrGlobalRestore(
                            isGlobalAll: false,
                            onlySelected: true,
                          ),
                ),
              FilledButton.icon(
                key: const Key('trash_bulk_force_delete_btn'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.danger,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.delete_forever_rounded, size: 17),
                label: Text('Destruir ($count)'),
                onPressed: provider.isMutating
                    ? null
                    : () => _openDestructivePinDialog(
                          isGlobalAll: false,
                          onlySelected: true,
                        ),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white70,
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.close_rounded, size: 16),
                label: const Text('Limpiar'),
                onPressed: provider.clearSelection,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPaginationControls(TrashProvider provider) {
    final from = ((provider.currentPage - 1) * provider.perPage) + 1;
    final to = from + provider.items.length - 1;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Mostrando $from–$to de ${provider.totalItems}',
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
        if (provider.lastPage > 1) ...[
          const SizedBox(width: 8),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.chevron_left_rounded, size: 20),
            onPressed: provider.currentPage > 1
                ? () => provider.goToPage(provider.currentPage - 1)
                : null,
          ),
          Text(
            '${provider.currentPage}/${provider.lastPage}',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.chevron_right_rounded, size: 20),
            onPressed: provider.currentPage < provider.lastPage
                ? () => provider.goToPage(provider.currentPage + 1)
                : null,
          ),
        ],
      ],
    );
  }

  Widget _buildTrashItemCard(TrashProvider provider, TrashItem item) {
    final isSelected = provider.selectAllMatchingCategory ||
        provider.selectedIds.contains(item.id);
    final spec = provider.currentCategorySpec;

    return Card(
      elevation: 0,
      color: isSelected ? AppColors.primarySoft.withValues(alpha: 0.45) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isSelected ? AppColors.primaryBorder : AppColors.border,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => provider.toggleItemSelection(item.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: isSelected,
                    onChanged: (_) => provider.toggleItemSelection(item.id),
                    visualDensity: VisualDensity.compact,
                  ),
                  const SizedBox(width: 4),
                  CircleAvatar(
                    radius: 19,
                    backgroundColor: const Color(0xFFFEF2F2),
                    child: Icon(
                      spec.icon,
                      size: 19,
                      color: AppColors.danger,
                    ),
                  ),
                  const SizedBox(width: 12),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              item.title,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            if (item.metaBadge != null &&
                                item.metaBadge!.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: AppColors.surfaceAlt,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  item.metaBadge!,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                            if (!item.canForceDelete)
                              Tooltip(
                                message: item.protectionReason ??
                                    'Protegido por seguridad contable e historial.',
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFFFFBEB),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                        color: const Color(0xFFFCD34D)),
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.shield_outlined,
                                        size: 12,
                                        color: Color(0xFFB45309),
                                      ),
                                      SizedBox(width: 4),
                                      Text(
                                        'Protegido por historial',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFFB45309),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          [
                            if (item.subtitle.isNotEmpty) item.subtitle,
                            'Eliminado: ${_formatDeletedDate(item.deletedAt)}',
                            if (item.deletedByName != null &&
                                item.deletedByName!.isNotEmpty)
                              'Por: ${item.deletedByName}',
                          ].join(' • '),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!item.canRestore)
                    const Tooltip(
                      message:
                          'Por normas de auditoría contable, los movimientos de caja anulados no pueden restaurarse.',
                      child: TextButton(
                        onPressed: null,
                        child: Text('No restaurable'),
                      ),
                    )
                  else
                    TextButton.icon(
                      icon: const Icon(Icons.restore_rounded,
                          size: 18, color: Color(0xFF059669)),
                      label: const Text(
                        'Restaurar',
                        style: TextStyle(
                          color: Color(0xFF059669),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: provider.isMutating
                          ? null
                          : () => _confirmSingleAction(true, item),
                    ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: !item.canForceDelete
                        ? (item.protectionReason ??
                            'No puede destruirse porque posee historial contable asociado.')
                        : 'Eliminar permanentemente de la base de datos',
                    child: TextButton.icon(
                      icon: Icon(
                        Icons.delete_forever_rounded,
                        size: 18,
                        color: item.canForceDelete
                            ? AppColors.danger
                            : Colors.grey.shade400,
                      ),
                      label: Text(
                        'Destruir',
                        style: TextStyle(
                          color: item.canForceDelete
                              ? AppColors.danger
                              : Colors.grey.shade400,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: (!item.canForceDelete || provider.isMutating)
                          ? null
                          : () => _confirmSingleAction(false, item),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(TrashProvider provider) {
    final hasActiveFilter = provider.searchQuery.trim().isNotEmpty ||
        provider.selectedPeriod != null;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              hasActiveFilter
                  ? Icons.manage_search_rounded
                  : Icons.auto_delete_outlined,
              size: 60,
              color: Colors.grey.shade300,
            ),
            const SizedBox(height: 14),
            Text(
              hasActiveFilter
                  ? 'Sin resultados para la búsqueda actual'
                  : 'No hay ${provider.currentCategorySpec.label.toLowerCase()} en la papelera',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (hasActiveFilter) ...[
              const SizedBox(height: 10),
              TextButton.icon(
                icon: const Icon(Icons.filter_alt_off_rounded, size: 17),
                label: const Text('Limpiar filtros'),
                onPressed: () {
                  _searchCtrl.clear();
                  provider.applySearchAndPeriod(
                    search: '',
                    period: null,
                    updatePeriod: true,
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState(TrashProvider provider) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded,
                size: 52, color: AppColors.danger),
            const SizedBox(height: 12),
            Text(
              provider.errorMessage ?? 'Error al consultar la papelera.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textPrimary),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('Reintentar'),
              onPressed: () => provider.fetchTrash(provider.currentType),
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryStatChip extends StatelessWidget {
  final String label;
  final Color bgColor;
  final Color fgColor;

  const _SummaryStatChip({
    required this.label,
    required this.bgColor,
    required this.fgColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: fgColor,
        ),
      ),
    );
  }
}

class _TrashDestructiveConfirmDialog extends StatefulWidget {
  final TrashProvider provider;
  final String targetModel;
  final bool isGlobalAll;
  final bool onlySelected;
  final int targetCount;

  const _TrashDestructiveConfirmDialog({
    required this.provider,
    required this.targetModel,
    required this.isGlobalAll,
    required this.onlySelected,
    required this.targetCount,
  });

  @override
  State<_TrashDestructiveConfirmDialog> createState() =>
      _TrashDestructiveConfirmDialogState();
}

class _TrashDestructiveConfirmDialogState
    extends State<_TrashDestructiveConfirmDialog> {
  final TextEditingController _pinCtrl = TextEditingController();
  bool _isSubmitting = false;
  String? _errorMsg;

  @override
  void dispose() {
    _pinCtrl.dispose();
    super.dispose();
  }

  bool get _canSubmit => !_isSubmitting && _pinCtrl.text.trim().length >= 4;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() {
      _isSubmitting = true;
      _errorMsg = null;
    });

    try {
      final pin = _pinCtrl.text.trim();
      final TrashBatchResult result;
      if (widget.isGlobalAll) {
        result = await widget.provider.emptyTrash(
          targetModel: 'all',
          adminPin: pin,
        );
      } else if (widget.onlySelected) {
        result = await widget.provider.bulkForceDeleteSelected(
          adminPin: pin,
        );
      } else {
        result = await widget.provider.emptyTrash(
          targetModel: widget.targetModel,
          adminPin: pin,
          useCurrentFilters: true,
        );
      }

      if (!mounted) return;
      Navigator.of(context).pop(result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _errorMsg = e.toString().replaceAll('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.isGlobalAll
        ? 'Vaciar Papelera de Reciclaje'
        : (widget.onlySelected
            ? 'Destruir Seleccionados (${widget.targetCount})'
            : 'Vaciar ${widget.provider.currentCategorySpec.label}');

    return AppModalShell(
      title: title,
      subtitle: 'Acción irreversible protegida por Guardia Contable y PIN Admin',
      icon: Icons.delete_forever_rounded,
      accent: AppModalAccent.red,
      compact: true,
      maxWidth: 480,
      showCloseButton: !_isSubmitting,
      onClose: _isSubmitting ? null : () => Navigator.pop(context),
      bodyPadding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.isGlobalAll
                ? 'Se destruirán de forma permanente los registros sin movimientos de todas las categorías (${widget.targetCount} en evaluación). Los elementos que posean ventas, Kardex, pagos o auditorías permanecerán resguardados automáticamente.'
                : 'Se destruirán permanentemente hasta ${widget.targetCount} registro(s) sin historial contable. Aquellos que posean ventas, Kardex o comprobantes vinculados se conservarán protegidos.',
            style: const TextStyle(fontSize: 13, height: 1.45),
          ),
          const SizedBox(height: 14),
          TextField(
            key: const Key('trash_destructive_pin_field'),
            controller: _pinCtrl,
            enabled: !_isSubmitting,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            maxLength: 8,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(
              labelText: 'PIN de Administrador',
              hintText: 'Ingresá el PIN para confirmar',
              prefixIcon: Icon(Icons.admin_panel_settings_outlined, size: 19),
              counterText: '',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
          if (_errorMsg != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFFCA5A5)),
              ),
              child: Text(
                _errorMsg!,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF991B1B),
                ),
              ),
            ),
          ],
        ],
      ),
      footerActions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton.icon(
          key: const Key('trash_destructive_confirm_btn'),
          style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
          onPressed: _canSubmit ? _submit : null,
          icon: _isSubmitting
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.delete_forever_rounded, size: 18),
          label: Text(_isSubmitting ? 'Procesando...' : 'Destruir definitivamente'),
        ),
      ],
    );
  }
}
