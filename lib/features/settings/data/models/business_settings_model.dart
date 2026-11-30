import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import '../../../../core/config/business_vertical_profile.dart';
import '../../../../core/utils/iibb_fiscal_calculator.dart';
import '../../../../core/utils/image_url_resolver.dart';
import '../../domain/entities/business_settings.dart';

class BusinessSettingsModel extends BusinessSettings {
  const BusinessSettingsModel({
    super.companyName,
    super.address,
    super.phone,
    super.taxId,
    super.receiptFooterMessage,
    super.licenseStatus,
    super.licensePlanType,
    super.licensePlanMode,
    super.lastLicenseCheck,
    super.serverTime,
    super.licenseExpiresAt,
    super.licenseNextPaymentAt,
    super.licenseManageUrl,
    super.isLifetime,
    super.isTrial,
    super.licenseBlockReason,
    super.licenseOtaToken,
    super.licenseAllowOtaUpdates,
    super.licenseOtaUnlockedUntil,
    super.licenseMaxUnlockedVersion,
    super.demoModeActive = false,
    super.demoOnboardingDismissed = false,
    super.isFreshEmptyStore = false,
    super.demoSeededAt,
    super.isLegacyBackendWithoutOtaToken = false,
    super.logoPath,
    super.logoUrl,
    super.globalWholesalePercentage,
    super.globalCardPercentage,
    super.customPriceTiers,
    super.cardSurchargeOnOffersMode,
    super.discountTierOnOffersMode,
    super.ignoreProductFixedPrices,
    super.businessType,
    super.secondaryBusinessTypes,
    super.features,
    super.enableAdvancedPriceTiers,
    super.afipEnabled,
    super.isIibbPerceptionAgent,
    super.defaultIibbPerceptionRate,
    super.iibbCalculationBase,
    super.iibbSubjectTaxConditions,
    super.taxCondition,
    super.iibb,
    super.activityStartDate,
    super.posPopularityDays,
    super.posPopularityMetric,
    super.posDemoteOutOfStock,
    super.posPopularityResetAt,
    super.bankTransferAccounts,
  });

  /// Deriva localmente el token OTA v2 (SHA-256) cuando el cliente se conecta
  /// contra un backend legado (< v2.2.0) que aún no devuelve `license_ota_token`
  /// pero sí entrega `license_key` en claro. Ignora claves vacías o enmascaradas (`****`).
  static String? computeFallbackOtaToken(dynamic rawLicenseKey) {
    final trimmed = rawLicenseKey?.toString().trim() ?? '';
    if (trimmed.isEmpty || trimmed.contains('****')) {
      return null;
    }
    return sha256.convert(utf8.encode('caja4u-ota-v2:$trimmed')).toString();
  }

  factory BusinessSettingsModel.fromJson(Map<String, dynamic> json) {
    // Parser ultra-robusto para el diccionario de features
    Map<String, dynamic> featuresMap = {};
    final rawFeatures = json['license_features_dict'];

    if (rawFeatures != null) {
      if (rawFeatures is Map<String, dynamic>) {
        featuresMap = rawFeatures;
      } else if (rawFeatures is String && rawFeatures.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawFeatures);
          if (decoded is Map<String, dynamic>) {
            featuresMap = decoded;
          }
        } catch (e) {
          // Log silencioso si falla la decodificación del string
          debugPrint('Error decodificando license_features_dict: $e');
        }
      }
    }

    // Fallback: Si no hay dict, intentamos leer 'features' (para respuestas directas de API)
    if (featuresMap.isEmpty && json['features'] is Map<String, dynamic>) {
      featuresMap = json['features'];
    }

    final rawPlan = (json['app_plan'] ?? json['plan_espanol'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final isPremiumPlan = rawPlan == 'pro' || rawPlan == 'premium';
    final rawLicenseBusinessType =
        (json['license_business_type'] ?? '').toString().trim();
    final rawFallbackBusinessType =
        (json['business_type'] ?? '').toString().trim();
    final businessTypeStr = rawLicenseBusinessType.isNotEmpty
        ? rawLicenseBusinessType
        : (rawFallbackBusinessType.isNotEmpty
            ? rawFallbackBusinessType
            : 'retail');
    final secondaryBusinessTypes = _parseStringList(
      json['license_secondary_business_types'] ??
          json['secondary_business_types'],
    );
    final hasProduction =
        featuresMap['production'] == true || featuresMap['production'] == 1;
    final hasBatchExpiration = featuresMap.containsKey('batch_expiration')
        ? (featuresMap['batch_expiration'] == true ||
            featuresMap['batch_expiration'] == 1 ||
            hasProduction)
        : (BusinessVerticalProfile.isNativeBatchVertical(
              businessTypeStr,
              secondaryBusinessTypes,
            ) ||
            hasProduction);

    final featureFlags = FeatureFlags(
      fastPos: featuresMap['fast_pos'] == true || featuresMap['fast_pos'] == 1,
      zReports:
          featuresMap['z_reports'] == true || featuresMap['z_reports'] == 1,
      quotes: featuresMap['quotes'] == true ||
          featuresMap['quotes'] == 1 ||
          isPremiumPlan,
      currentAccounts: featuresMap['current_accounts'] == true ||
          featuresMap['current_accounts'] == 1 ||
          isPremiumPlan,
      multiplePrices: featuresMap['multiple_prices'] == true ||
          featuresMap['multiple_prices'] == 1 ||
          isPremiumPlan,
      multiCaja: featuresMap['multi_caja'] == true ||
          featuresMap['multi_caja'] == 1 ||
          isPremiumPlan,
      advancedReports: featuresMap['advanced_reports'] == true ||
          featuresMap['advanced_reports'] == 1 ||
          isPremiumPlan,
      predictiveAlerts: featuresMap['predictive_alerts'] == true ||
          featuresMap['predictive_alerts'] == 1 ||
          isPremiumPlan,
      logistics:
          featuresMap['logistics'] == true || featuresMap['logistics'] == 1,
      checks: featuresMap['cheques'] == true ||
          featuresMap['cheques'] == 1 ||
          featuresMap['checks'] == true ||
          featuresMap['checks'] == 1 ||
          isPremiumPlan,
      mobileApp: featuresMap['mobile_app'] == true || featuresMap['mobile_app'] == 1,
      remoteAccess: featuresMap['remote_access'] == true || featuresMap['remote_access'] == 1,
      suppliers: featuresMap['suppliers'] == true ||
          featuresMap['suppliers'] == 1 ||
          isPremiumPlan,
      expenses: featuresMap['expenses'] == true ||
          featuresMap['expenses'] == 1 ||
          isPremiumPlan,
      multiRubro: featuresMap['multi_rubro'] == true ||
          featuresMap['multi_rubro'] == 1 ||
          featuresMap['multi_rubros'] == true ||
          featuresMap['multi_rubros'] == 1 ||
          isPremiumPlan,
      mercadopagoQr: featuresMap['mercadopago_qr'] == true ||
          featuresMap['mercadopago_qr'] == 1,
      arcaAfip: featuresMap['arca_afip'] == true ||
          featuresMap['arca_afip'] == 1,
      ecommerceSync: featuresMap['ecommerce_sync'] == true ||
          featuresMap['ecommerce_sync'] == 1 ||
          isPremiumPlan,
      batchExpiration: hasBatchExpiration,
      production: hasProduction,
    );

    return BusinessSettingsModel(
      companyName: json['company_name'],
      address: json['address'],
      phone: json['phone'],
      taxId: json['tax_id'],
      receiptFooterMessage: json['receipt_footer_message'],
      licenseStatus: json['license_key'] ?? json['license_api_key'], // The actual license key string
      licensePlanType:
          json['app_plan'], // Written by LicenseSyncService as 'app_plan'
      licensePlanMode: json['license_plan_mode'] ?? 'saas',
      lastLicenseCheck: json['last_license_check'] ?? json['license_last_sync'],
      serverTime: json['server_time'] ?? json['license_server_time'],
      licenseExpiresAt: json['license_expires_at'] != null
          ? DateTime.tryParse(json['license_expires_at'])
          : null,
      licenseNextPaymentAt: json['license_next_payment_at'] != null
          ? DateTime.tryParse(json['license_next_payment_at'])
          : null,
      licenseManageUrl: json['license_manage_url'],
      isLifetime: json['license_is_lifetime'] == '1',
      isTrial: json['license_is_trial'] == '1' ||
          json['license_is_trial'] == true ||
          json['license_is_trial'] == 1 ||
          json['is_trial'] == true ||
          json['is_trial'] == 1,
      licenseBlockReason:
          (json['license_block_reason']?.toString().trim().isNotEmpty ?? false)
              ? json['license_block_reason'].toString().trim()
              : null,
      licenseOtaToken: (json['license_ota_token']?.toString().trim().isNotEmpty ?? false)
          ? json['license_ota_token'].toString().trim()
          : computeFallbackOtaToken(
              json['license_key'] ?? json['license_api_key'],
            ),
      isLegacyBackendWithoutOtaToken: !json.containsKey('license_ota_token'),
      licenseAllowOtaUpdates: json['license_allow_ota_updates'] == null
          ? json['license_is_lifetime'] != '1'
          : (json['license_allow_ota_updates'] == '1' ||
              json['license_allow_ota_updates'] == true ||
              json['license_allow_ota_updates'] == 1),
      licenseOtaUnlockedUntil: json['license_ota_unlocked_until'] != null
          ? DateTime.tryParse(json['license_ota_unlocked_until'].toString())
          : null,
      licenseMaxUnlockedVersion:
          (json['license_max_unlocked_version']?.toString().trim().isNotEmpty ?? false)
              ? json['license_max_unlocked_version'].toString().trim()
              : null,
      demoModeActive: json['demo_mode_active']?.toString() == '1' ||
          json['demo_mode_active'] == true,
      demoOnboardingDismissed:
          json['demo_onboarding_dismissed']?.toString() == '1' ||
              json['demo_onboarding_dismissed'] == true,
      isFreshEmptyStore: json['is_fresh_empty_store']?.toString() == '1' ||
          json['is_fresh_empty_store'] == true,
      demoSeededAt:
          (json['demo_seeded_at']?.toString().trim().isNotEmpty ?? false)
              ? json['demo_seeded_at'].toString().trim()
              : null,
      logoPath: json['logo_path']?.toString(),
      logoUrl: resolveImageUrl(json['logo_url']?.toString()) ??
          resolveImageUrl(json['logo_path']?.toString()),
      globalWholesalePercentage: double.tryParse(
              json['wholesale_percentage']?.toString() ?? '-15.0') ??
          -15.0,
      globalCardPercentage:
          double.tryParse(json['card_percentage']?.toString() ?? '15.0') ??
              15.0,
      customPriceTiers: _parseCustomTiers(json['custom_price_tiers']),
      cardSurchargeOnOffersMode: _parseCardSurchargeOnOffersMode(
          json['card_surcharge_on_offers_mode']),
      discountTierOnOffersMode: _parseDiscountTierOnOffersMode(
          json['discount_tier_on_offers_mode']),
      ignoreProductFixedPrices: json['ignore_product_fixed_prices'] == null
          ? true
          : (json['ignore_product_fixed_prices'] == '1' ||
              json['ignore_product_fixed_prices'] == true ||
              json['ignore_product_fixed_prices'] == 1),
      businessType: businessTypeStr.isNotEmpty ? businessTypeStr : 'retail',
      secondaryBusinessTypes: secondaryBusinessTypes,
      features: featureFlags,
      enableAdvancedPriceTiers: json['enable_advanced_price_tiers'] == '1' ||
          json['enable_advanced_price_tiers'] == true,
      afipEnabled: json['afip_enabled'] == '1' || json['afip_enabled'] == true,
      isIibbPerceptionAgent: json['is_iibb_perception_agent'] == '1' ||
          json['is_iibb_perception_agent'] == true ||
          json['is_iibb_perception_agent'] == 1,
      defaultIibbPerceptionRate: double.tryParse(
              json['default_iibb_perception_rate']?.toString() ?? '0.0') ??
          0.0,
      iibbCalculationBase: IibbFiscalCalculator.normalizeCalculationBase(
        json['iibb_calculation_base']?.toString(),
      ),
      iibbSubjectTaxConditions:
          IibbFiscalCalculator.normalizeSubjectConditions(
        json['iibb_subject_tax_conditions'],
      ),
      taxCondition: json['tax_condition']?.toString(),
      iibb: json['iibb']?.toString(),
      activityStartDate: json['activity_start_date']?.toString(),
      posPopularityDays:
          int.tryParse(json['pos_popularity_days']?.toString() ?? '30') ?? 30,
      posPopularityMetric:
          json['pos_popularity_metric']?.toString() == 'units'
              ? 'units'
              : 'tickets',
      posDemoteOutOfStock: json['pos_demote_out_of_stock'] == '1' ||
          json['pos_demote_out_of_stock'] == true ||
          json['pos_demote_out_of_stock'] == 1,
      posPopularityResetAt: json['pos_popularity_reset_at']?.toString(),
      bankTransferAccounts: _parseCustomTiers(json['bank_transfer_accounts']),
    );
  }

  static String _parseCardSurchargeOnOffersMode(dynamic raw) {
    final s = raw?.toString().trim().toLowerCase() ?? '';
    if (s == 'card_overrides_offer' || s == 'offer_no_surcharge') {
      return s;
    }
    return 'surcharge_on_offer';
  }

  static String _parseDiscountTierOnOffersMode(dynamic raw) {
    final s = raw?.toString().trim().toLowerCase() ?? '';
    if (s == 'wholesale_overrides_offer') {
      return s;
    }
    return 'best_price_wins';
  }

  static List<String> _parseStringList(dynamic raw) {
    if (raw == null) return const [];
    try {
      List<dynamic> list;
      if (raw is String && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is! List) return const [];
        list = decoded;
      } else if (raw is List) {
        list = raw;
      } else {
        return const [];
      }
      return list
          .map((e) => e.toString().trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Parsea el campo custom_price_tiers de forma segura (acepta JSON string o lista directa)
  static List<Map<String, dynamic>> _parseCustomTiers(dynamic raw) {
    if (raw == null) return const [];
    try {
      List<dynamic> list;
      if (raw is String && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is! List) return const [];
        list = decoded;
      } else if (raw is List) {
        list = raw;
      } else {
        return const [];
      }
      return list
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (e) {
      return const [];
    }
  }

  /// Serializa todos los campos editables por el usuario para enviar al backend.
  /// Las keys deben coincidir con las que usa [BusinessSettingsModel.fromJson]
  /// y con lo que persiste [SettingController::update] en la tabla business_settings.
  Map<String, dynamic> toJson() {
    return {
      // Perfil del negocio
      'company_name': companyName,
      'address': address,
      'phone': phone,
      'tax_id': taxId,
      'receipt_footer_message': receiptFooterMessage,
      if (logoPath != null) 'logo_path': logoPath,
      // Motor de precios globales
      'card_percentage': globalCardPercentage,
      'wholesale_percentage': globalWholesalePercentage,
      'card_surcharge_on_offers_mode': cardSurchargeOnOffersMode,
      'discount_tier_on_offers_mode': discountTierOnOffersMode,
      'ignore_product_fixed_prices': ignoreProductFixedPrices ? '1' : '0',
      // Listas de precios personalizadas
      'custom_price_tiers': customPriceTiers,
      // Feature Toggle Multi-Tenant
      'enable_advanced_price_tiers': enableAdvancedPriceTiers ? '1' : '0',
      'afip_enabled': afipEnabled ? '1' : '0',
      // Percepciones IIBB (Módulo Mayorista)
      'is_iibb_perception_agent': isIibbPerceptionAgent ? '1' : '0',
      'default_iibb_perception_rate': defaultIibbPerceptionRate.toStringAsFixed(2),
      'iibb_calculation_base': iibbCalculationBase,
      'iibb_subject_tax_conditions': iibbSubjectTaxConditions,
      // Datos fiscales adicionales
      if (taxCondition != null) 'tax_condition': taxCondition,
      if (iibb != null) 'iibb': iibb,
      if (activityStartDate != null) 'activity_start_date': activityStartDate,
      // Algoritmo de popularidad y catálogo rápido
      'pos_popularity_days': posPopularityDays.toString(),
      'pos_popularity_metric': posPopularityMetric,
      'pos_demote_out_of_stock': posDemoteOutOfStock ? '1' : '0',
      if (posPopularityResetAt != null) 'pos_popularity_reset_at': posPopularityResetAt,
      'bank_transfer_accounts': bankTransferAccounts,
    };
  }
}
