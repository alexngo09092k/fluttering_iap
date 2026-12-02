import 'package:flutter/material.dart';
import 'package:fluttering/fluttering.dart';
import 'package:fluttering_iap/iap/base_iap.dart';
import 'package:fluttering_iap/iap/models/iap_product.dart';
import 'package:fluttering_iap/iap/models/iap_product_info.dart';
import 'package:fluttering_iap/iap/models/iap_provider.dart';
import 'package:fluttering_iap/iap/models/iap_type.dart';
import 'package:huawei_iap/huawei_iap.dart';

class HuaweiIAP extends BaseIAP {
  HuaweiIAP(List<IAPProduct> products) {
    _products = ValueNotifier<Map<String, IAPProduct>>(
      products.asMap().map((_, e) => MapEntry(e.id, e)),
    );
    _productInfos = ValueNotifier({})..addListener(_onInfo);
    _purchaseInfos = ValueNotifier({})..addListener(_onPurchased);
    _error = ValueNotifier<Object?>(null);
  }

  late final ValueNotifier<Map<String, IAPProduct>> _products;
  late final ValueNotifier<Object?> _error;

  late final ValueNotifier<Map<String, ProductInfo>> _productInfos;
  late final ValueNotifier<Map<String, InAppPurchaseData>> _purchaseInfos;

  bool _isSupported = CurrentPlatform.instance.isHuawei;
  @override
  bool get isSupported => _isSupported;

  @override
  IAPProvider get provider => IAPProvider.huawei;

  static const String _sigAlg =
      SignAlgorithmConstants.SIGNATURE_ALGORITHM_SHA256WITHRSA_PSS;

  /// Normalize Huawei returnCode (may be int or String depending on plugin).
  static String _codeOf(dynamic value) {
    if (value == null) return '';
    return value.toString().trim();
  }

  static bool _isSuccess(dynamic returnCode) {
    final c = _codeOf(returnCode);
    return c == '0' ||
        c == HmsIapResults.ORDER_STATE_SUCCESS.resultCode.toString();
  }

  static bool _isCancel(dynamic returnCode) {
    final c = _codeOf(returnCode);
    return c == '60000' ||
        c == HmsIapResults.ORDER_STATE_CANCEL.resultCode.toString();
  }

  int _priceTypeOf(IAPType type) {
    switch (type) {
      case IAPType.consumables:
        return IapClient.IN_APP_CONSUMABLE;
      case IAPType.nonConsumables:
        return IapClient.IN_APP_NONCONSUMABLE;
      case IAPType.subscriptions:
        return IapClient.IN_APP_SUBSCRIPTION;
    }
  }

  @override
  Future<bool> initial() async {
    try {
      _isSupported = await CurrentPlatform.instance.isHmsAvailable;
      Debug.log('HUAWEI IAP IS SUPPORTED $_isSupported');
      if (_isSupported) {
        try {
          final env = await IapClient.isEnvReady();
          final code = _codeOf(env.returnCode);
          Debug.log(
            'HUAWEI IAP isEnvReady returnCode=$code status=${env.status}',
          );
          if (!_isSuccess(env.returnCode)) {
            Debug.log('HUAWEI IAP environment not ready: $code');
          }
        } catch (e) {
          Debug.log('HUAWEI IAP isEnvReady error: $e');
        }
        for (final type in IAPType.values) {
          await _loadProducts(type);
          await _loadPurchaseProducts(type);
        }
      }
      return true;
    } catch (error) {
      _error.value = error;
      Debug.log('HUAWEI IAP INITIAL ERROR $error');
    }
    return false;
  }

  @override
  Future<void> purchase(IAPProduct product) async {
    try {
      // Re-check environment so Huawei Pay can launch (reviewer path).
      try {
        final env = await IapClient.isEnvReady();
        final envCode = _codeOf(env.returnCode);
        Debug.log(
          'HUAWEI IAP purchase isEnvReady=$envCode status=${env.status}',
        );
        if (envCode == '60002') {
          throw Exception(
            'IAP not enabled (60002). Enable In-App Purchases in '
            'AppGallery Connect > Manage APIs, then wait ~30 minutes.',
          );
        }
        if (!_isSuccess(env.returnCode)) {
          Debug.log('HUAWEI IAP env warning code=$envCode');
        }
      } catch (e) {
        if (e is Exception && e.toString().contains('60002')) rethrow;
        Debug.log('HUAWEI IAP isEnvReady before purchase: $e');
      }

      final priceType = _priceTypeOf(product.type);
      Debug.log(
        'HUAWEI IAP createPurchaseIntent id=${product.id} '
        'type=${product.type.name} priceType=$priceType',
      );

      final info = await IapClient.createPurchaseIntent(
        PurchaseIntentReq(
          priceType: priceType,
          productId: product.id,
          signatureAlgorithm: _sigAlg,
        ),
      );

      final code = _codeOf(info.returnCode);
      final errMsg = (info.errMsg ?? '').trim();
      Debug.log(
        'HUAWEI IAP purchase result code=$code errMsg=$errMsg '
        'product=${product.id} type=${product.type.name}',
      );

      if (_isSuccess(info.returnCode)) {
        final purchaseData = info.inAppPurchaseData;
        if (purchaseData != null && purchaseData.productId != null) {
          _purchaseInfos.value = Map<String, InAppPurchaseData>.from(
            _purchaseInfos.value..[purchaseData.productId!] = purchaseData,
          );
          if (product.type == IAPType.consumables) {
            await _consumePurchase(purchaseData);
          }
        }
        await _loadProducts(product.type);
        await _loadPurchaseProducts(product.type);
        return;
      }

      if (_isCancel(info.returnCode)) {
        Debug.log('HUAWEI IAP PURCHASE CANCELLED');
        return;
      }

      // Readable Exception so UI shows real code (not "Instance of ErrorDescription").
      final hint = _hintForCode(code);
      throw Exception(
        'Huawei IAP pay failed code=$code'
        '${errMsg.isEmpty ? '' : ' msg=$errMsg'}'
        ' product=${product.id} type=${product.type.name}'
        '${hint.isEmpty ? '' : ' | $hint'}',
      );
    } catch (error) {
      _error.value = error;
      Debug.log('HUAWEI IAP PURCHASE ERROR $error');
      rethrow;
    }
  }

  /// Short actionable hint for common Huawei IAP codes.
  static String _hintForCode(String code) {
    switch (code) {
      case '60001':
        return 'Param error: check productId and priceType match console';
      case '60002':
        return 'Enable In-App Purchases in Manage APIs';
      case '60003':
        return 'Invalid product: create Active Non-consumable with exact ID on AGC';
      case '60005':
        return 'Network error';
      case '60050':
        return 'Sign in with HUAWEI ID';
      case '60051':
        return 'Already owned — use Restore';
      case '-1':
      case '1':
        return 'Check Merchant Service, fingerprint, region, product Active';
      default:
        return '';
    }
  }

  /// Required for consumables so the user can buy again.
  Future<void> _consumePurchase(InAppPurchaseData data) async {
    try {
      final token = data.purchaseToken;
      if (token == null || token.isEmpty) {
        Debug.log('HUAWEI IAP consume skipped — empty purchaseToken');
        return;
      }
      final result = await IapClient.consumeOwnedPurchase(
        ConsumeOwnedPurchaseReq(
          purchaseToken: token,
          signatureAlgorithm: _sigAlg,
        ),
      );
      Debug.log(
        'HUAWEI IAP consume result code=${result.returnCode} msg=${result.errMsg}',
      );
    } catch (e) {
      Debug.log('HUAWEI IAP consume error $e');
    }
  }

  @override
  Future<void> restore() async {
    if (!_isSupported) return;
    try {
      for (final type in IAPType.values) {
        await _loadPurchaseProducts(type);
        if (type == IAPType.consumables) {
          final owned = await IapClient.obtainOwnedPurchases(
            OwnedPurchasesReq(
              priceType: IapClient.IN_APP_CONSUMABLE,
              signatureAlgorithm: _sigAlg,
            ),
          );
          for (final p
              in owned.inAppPurchaseDataList ?? <InAppPurchaseData>[]) {
            if (p.purchaseState == 0) {
              await _consumePurchase(p);
            }
          }
        }
      }
      Debug.log('HUAWEI IAP restore done');
    } catch (e) {
      _error.value = e;
      Debug.log('HUAWEI IAP restore error $e');
      rethrow;
    }
  }

  @override
  void listen(
    Function(List<IAPProduct>) onProductChanged,
    Function(Object?) onError,
  ) {
    _products.addListener(() {
      Debug.log('HUAWEI IAP PRODUCTS CHANGED ${_products.value.values}');
      onProductChanged(_products.value.values.toList());
    });

    _error.addListener(() {
      Debug.log('HUAWEI IAP HAS ERROR ${_error.value}');
      onError(_error.value);
    });
  }

  Future<void> _loadProducts(IAPType type) async {
    try {
      final skuIds = _products.value.values
          .where((e) => e.type == type)
          .map((e) => e.id)
          .toList();
      if (skuIds.isEmpty) return;

      final result = await IapClient.obtainProductInfo(
        ProductInfoReq(
          priceType: _priceTypeOf(type),
          skuIds: skuIds,
        ),
      );
      final list = result.productInfoList ?? <ProductInfo>[];
      Debug.log(
        'HUAWEI IAP loadProducts type=${type.name} requested=$skuIds '
        'got=${list.map((e) => e.productId).toList()} '
        'returnCode=${result.returnCode}',
      );

      _productInfos.value = Map<String, ProductInfo>.from(
        _productInfos.value
          ..addAll(list.asMap().map((_, e) => MapEntry(e.productId!, e))),
      );
    } catch (error) {
      _error.value = error;
      Debug.log('HUAWEI IAP LOAD PRODUCTS ERROR $error');
    }
  }

  Future<void> _loadPurchaseProducts(IAPType type) async {
    try {
      final result = await IapClient.obtainOwnedPurchases(
        OwnedPurchasesReq(
          priceType: _priceTypeOf(type),
          signatureAlgorithm: _sigAlg,
        ),
      );
      final list = result.inAppPurchaseDataList ?? <InAppPurchaseData>[];

      _purchaseInfos.value = Map<String, InAppPurchaseData>.from(
        _purchaseInfos.value
          ..addAll(
            list.asMap().map((_, e) => MapEntry(e.productId!, e)),
          ),
      );
    } catch (error) {
      _error.value = error;
      Debug.log('HUAWEI IAP LOAD PURCHASE PRODUCTS ERROR $error');
    }
  }

  void _onPurchased() {
    for (final e in _purchaseInfos.value.values) {
      if (_products.value[e.productId] != null) {
        // purchaseState == 0 => purchased and not refunded
        _products.value[e.productId!] = _products.value[e.productId]!
          ..setPurchased(e.purchaseState == 0);
      }
    }
    _products.value = Map<String, IAPProduct>.from(_products.value);
  }

  void _onInfo() {
    for (final e in _productInfos.value.values) {
      final existing = _products.value[e.productId];
      if (existing != null) {
        final updated = existing.copyWith(
          info: IAPProductInfo(
            price: e.price ?? '',
            name: e.productName ?? '',
            description: e.productDesc ?? '',
            rawPrice: e.microsPrice?.toDouble() ?? 0,
            currency: e.currency ?? '',
          ),
        );
        if (existing.status) updated.setPurchased(true);
        _products.value[e.productId!] = updated;
      }
    }
    _products.value = Map<String, IAPProduct>.from(_products.value);
  }

  void dispose() {
    _products.dispose();
    _productInfos.dispose();
    _purchaseInfos.dispose();
    _error.dispose();
  }
}
