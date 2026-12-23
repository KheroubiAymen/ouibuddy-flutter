// Abonnements Buddy par le store (Google Play sur Android, App Store sur iPhone).
//
// La page du funnel (https://ouibuddy.com/appli) parle à l'appli par le canal
// JavaScript « BuddyApp » (voir main.dart, _onBuddyAppMessage). Ici : prix,
// achat, restauration et validation (« acknowledge ») des achats.
//
// Produits créés dans la Play Console :
//   buddy_solo, buddy_famille
//   forfaits de base : mensuel, annuel
//   offres d'essai 7 jours : essai-7j (mensuel), essai-7j-an (annuel)
// Google ne renvoie une offre d'essai qu'aux comptes qui y ont encore droit.
//
// App Store Connect (un produit par durée, tous dans le groupe « Buddy ») :
//   buddy_solo_mensuel, buddy_solo_annuel, buddy_famille_mensuel, buddy_famille_annuel
//   offre de lancement : essai gratuit 1 semaine sur chacun.
// La page envoie toujours (product, basePlan) au format Google ; ici on le
// traduit en identifiant Apple : '<product>_<basePlan>'.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';
import 'package:url_launcher/url_launcher.dart';

class StoreBilling {
  StoreBilling._();
  static final StoreBilling instance = StoreBilling._();

  static const Set<String> productIds = {'buddy_solo', 'buddy_famille'};
  static const List<String> basePlans = ['mensuel', 'annuel'];

  /// Identifiants App Store : buddy_solo_mensuel, buddy_solo_annuel, …
  static Set<String> get appleIds => {
        for (final p in productIds)
          for (final b in basePlans) '${p}_$b',
      };

  static bool get _ios => Platform.isIOS;

  final InAppPurchase _iap = InAppPurchase.instance;
  StreamSubscription<List<PurchaseDetails>>? _sub;
  List<ProductDetails> _products = [];
  Completer<Map<String, dynamic>>? _buying;

  /// À appeler au démarrage : écoute les achats (y compris ceux terminés
  /// pendant que l'appli était fermée) et valide ceux qui ne le sont pas encore.
  /// Un achat Google non validé sous 3 jours est remboursé automatiquement.
  void start() {
    if (_sub != null) return;
    _sub = _iap.purchaseStream.listen(
      _onPurchases,
      onError: (Object e) {
        debugPrint('StoreBilling: erreur du flux d\'achats: $e');
        _finishBuy({'ok': false, 'error': 'L’achat n’a pas abouti. Réessaie.'});
      },
    );
    if (Platform.isAndroid) {
      _pastPurchases().catchError((Object e) {
        debugPrint('StoreBilling: achats passés illisibles: $e');
        return <PurchaseDetails>[];
      });
    }
  }

  /// Prix de chaque forfait, tels que le store les affiche (localisés).
  Future<List<Map<String, dynamic>>> products() async {
    if (_ios) return _appleProducts();
    if (!Platform.isAndroid) return [];
    if (!await _iap.isAvailable()) return [];
    final resp = await _iap.queryProductDetails(productIds);
    if (resp.error != null) {
      debugPrint('StoreBilling: produits: ${resp.error}');
    }
    _products = resp.productDetails;

    final byPlan = <String, Map<String, dynamic>>{};
    for (final p in _products.whereType<GooglePlayProductDetails>()) {
      final o = _offer(p);
      if (o == null || o.pricingPhases.isEmpty) continue;
      // Dernière phase = prix normal (après l'éventuel essai gratuit).
      final phase = o.pricingPhases.last;
      final item = byPlan.putIfAbsent('${p.id}/${o.basePlanId}', () => {
            'product': p.id,
            'basePlan': o.basePlanId,
            'price': phase.formattedPrice,
            'micros': phase.priceAmountMicros,
            'currency': phase.priceCurrencyCode,
            'trial': false,
          });
      if (o.offerId != null && o.pricingPhases.any((ph) => ph.priceAmountMicros == 0)) {
        item['trial'] = true;
      }
    }
    return byPlan.values.toList();
  }

  /// Ouvre la fenêtre de paiement du store. Répond quand l'achat est fini.
  Future<Map<String, dynamic>> buy({
    required String product,
    required String basePlan,
    String? offer,
  }) async {
    if (_buying != null) {
      return {'ok': false, 'error': 'Un achat est déjà en cours.'};
    }
    if (_products.isEmpty) await products();
    if (_ios) return _appleBuy('${product}_$basePlan');
    if (!Platform.isAndroid) {
      return {'ok': false, 'error': 'Achat indisponible sur cet appareil.'};
    }

    GooglePlayProductDetails? withOffer, plain;
    for (final p in _products.whereType<GooglePlayProductDetails>()) {
      final o = _offer(p);
      if (p.id != product || o == null || o.basePlanId != basePlan) continue;
      if (offer != null && o.offerId == offer) withOffer = p;
      if (o.offerId == null) plain = p;
    }
    // Plus droit à l'essai : Google ne renvoie pas l'offre → forfait sans essai.
    final chosen = withOffer ?? plain;
    if (chosen == null) {
      return {'ok': false, 'error': 'Cette formule n’est pas disponible pour le moment.'};
    }

    final done = Completer<Map<String, dynamic>>();
    _buying = done;
    try {
      final started = await _iap.buyNonConsumable(
        purchaseParam: GooglePlayPurchaseParam(
          productDetails: chosen,
          offerToken: chosen.offerToken,
        ),
      );
      if (!started) {
        _finishBuy({'ok': false, 'error': 'L’achat n’a pas pu démarrer. Réessaie.'});
      }
    } catch (e) {
      debugPrint('StoreBilling: achat: $e');
      _finishBuy({'ok': false, 'error': 'L’achat n’a pas pu démarrer. Réessaie.'});
    }
    return done.future;
  }

  /// Changement de formule (Solo → Famille) depuis « Gérer mon abonnement ».
  /// Google : remplace l'abonnement en cours tout de suite, le temps restant est
  /// crédité (pas de paiement en plus aujourd'hui). Apple : même groupe
  /// d'abonnements, l'App Store gère le changement tout seul.
  Future<Map<String, dynamic>> upgrade({
    required String product,
    required String basePlan,
  }) async {
    if (_ios) return buy(product: product, basePlan: basePlan);
    if (!Platform.isAndroid) {
      return {'ok': false, 'error': 'Indisponible sur cet appareil.'};
    }
    if (_buying != null) {
      return {'ok': false, 'error': 'Un achat est déjà en cours.'};
    }
    final old = (await _pastPurchases())
        .whereType<GooglePlayPurchaseDetails>()
        .where((p) => productIds.contains(p.productID) && p.productID != product)
        .toList();
    if (old.isEmpty) {
      return {
        'ok': false,
        'error': 'Abonnement introuvable sur ce compte Google. Connecte-toi au Play Store avec le compte qui a payé.',
      };
    }
    if (_products.isEmpty) await products();
    GooglePlayProductDetails? chosen;
    for (final p in _products.whereType<GooglePlayProductDetails>()) {
      final o = _offer(p);
      if (p.id == product && o != null && o.basePlanId == basePlan && o.offerId == null) chosen = p;
    }
    if (chosen == null) {
      return {'ok': false, 'error': 'Cette formule n’est pas disponible pour le moment.'};
    }

    final done = Completer<Map<String, dynamic>>();
    _buying = done;
    try {
      final started = await _iap.buyNonConsumable(
        purchaseParam: GooglePlayPurchaseParam(
          productDetails: chosen,
          offerToken: chosen.offerToken,
          changeSubscriptionParam: ChangeSubscriptionParam(
            oldPurchaseDetails: old.first,
            replacementMode: ReplacementMode.withTimeProration,
          ),
        ),
      );
      if (!started) {
        _finishBuy({'ok': false, 'error': 'Le changement n’a pas pu démarrer. Réessaie.'});
      }
    } catch (e) {
      debugPrint('StoreBilling: changement de formule: $e');
      _finishBuy({'ok': false, 'error': 'Le changement n’a pas pu démarrer. Réessaie.'});
    }
    return done.future;
  }

  /// « Restaurer mes achats » : abonnements Buddy actifs sur le compte du store.
  Future<Map<String, dynamic>> restore() async {
    if (_ios) return _appleRestore();
    if (!Platform.isAndroid) {
      return {'ok': false, 'error': 'Indisponible sur cet appareil.'};
    }
    final list = await _pastPurchases();
    final active = list.where((p) => productIds.contains(p.productID)).toList();
    return {
      'ok': true,
      'active': active.isNotEmpty,
      'purchases': active.map(purchaseJson).toList(),
    };
  }

  /// « J'ai un code » : page « Utiliser un code » du Play Store, ou la fenêtre
  /// « Échanger un code » de l'App Store.
  Future<void> redeem() async {
    if (_ios) {
      await _iap
          .getPlatformAddition<InAppPurchaseStoreKitPlatformAddition>()
          .presentCodeRedemptionSheet();
      return;
    }
    if (Platform.isAndroid) {
      await launchUrl(
        Uri.parse('https://play.google.com/redeem'),
        mode: LaunchMode.externalApplication,
      );
    }
  }

  static Map<String, dynamic> purchaseJson(PurchaseDetails p) => {
        'product': _pageProduct(p.productID),
        'storeProduct': p.productID,
        'orderId': p.purchaseID,
        'token': p.verificationData.serverVerificationData,
        'store': Platform.isAndroid ? 'google' : 'apple',
      };

  /// buddy_solo_annuel → buddy_solo (nom de produit que connaît la page / le serveur).
  static String _pageProduct(String id) {
    for (final p in productIds) {
      if (id == p || id.startsWith('${p}_')) return p;
    }
    return id;
  }

  // ---------------------------------------------------------------- App Store

  Future<List<Map<String, dynamic>>> _appleProducts() async {
    if (!await _iap.isAvailable()) return [];
    final resp = await _iap.queryProductDetails(appleIds);
    if (resp.error != null) {
      debugPrint('StoreBilling: produits App Store: ${resp.error}');
    }
    _products = resp.productDetails;
    final items = <Map<String, dynamic>>[];
    for (final p in _products) {
      final product = _pageProduct(p.id);
      final basePlan = p.id.substring(product.length + 1);
      // Essai gratuit : Apple l'applique tout seul aux comptes qui y ont droit.
      var trial = false;
      try {
        trial = await SK2Product.isIntroductoryOfferEligible(p.id);
      } catch (e) {
        debugPrint('StoreBilling: droit à l\'essai: $e');
      }
      items.add({
        'product': product,
        'basePlan': basePlan,
        'price': p.price,
        'micros': (p.rawPrice * 1000000).round(),
        'currency': p.currencyCode,
        'trial': trial,
      });
    }
    return items;
  }

  Future<Map<String, dynamic>> _appleBuy(String id) async {
    ProductDetails? chosen;
    for (final p in _products) {
      if (p.id == id) chosen = p;
    }
    if (chosen == null) {
      return {'ok': false, 'error': 'Cette formule n’est pas disponible pour le moment.'};
    }
    final done = Completer<Map<String, dynamic>>();
    _buying = done;
    try {
      final started = await _iap.buyNonConsumable(
        purchaseParam: PurchaseParam(productDetails: chosen),
      );
      if (!started) {
        _finishBuy({'ok': false, 'error': 'L’achat n’a pas pu démarrer. Réessaie.'});
      }
    } catch (e) {
      debugPrint('StoreBilling: achat App Store: $e');
      _finishBuy({'ok': false, 'error': 'L’achat n’a pas pu démarrer. Réessaie.'});
    }
    return done.future;
  }

  /// Abonnements en cours sur le compte Apple (après synchronisation demandée
  /// par « Restaurer mes achats », obligatoire sur l'App Store).
  Future<Map<String, dynamic>> _appleRestore() async {
    try {
      await SK2Transaction.restorePurchases();
    } catch (e) {
      debugPrint('StoreBilling: synchronisation App Store: $e');
    }
    final list = await SK2Transaction.currentEntitlements();
    final active = list.where((t) => appleIds.contains(t.productId)).toList();
    return {
      'ok': true,
      'active': active.isNotEmpty,
      'purchases': active
          .map((t) => {
                'product': _pageProduct(t.productId),
                'storeProduct': t.productId,
                'orderId': t.originalId,
                'token': t.receiptData ?? '',
                'store': 'apple',
              })
          .toList(),
    };
  }

  // ---------------------------------------------------------------------------

  SubscriptionOfferDetailsWrapper? _offer(GooglePlayProductDetails p) {
    final i = p.subscriptionIndex;
    final offers = p.productDetails.subscriptionOfferDetails;
    if (i == null || offers == null || i >= offers.length) return null;
    return offers[i];
  }

  Future<List<PurchaseDetails>> _pastPurchases() async {
    final android = _iap.getPlatformAddition<InAppPurchaseAndroidPlatformAddition>();
    final resp = await android.queryPastPurchases();
    if (resp.error != null) {
      debugPrint('StoreBilling: achats passés: ${resp.error}');
    }
    for (final p in resp.pastPurchases) {
      if (p.pendingCompletePurchase) await _iap.completePurchase(p);
    }
    return resp.pastPurchases;
  }

  Future<void> _onPurchases(List<PurchaseDetails> list) async {
    for (final p in list) {
      switch (p.status) {
        case PurchaseStatus.pending:
          _finishBuy({
            'ok': false,
            'pending': true,
            'error': _ios
                ? 'Achat en attente d’approbation. Ton accès s’active dès qu’il est accepté.'
                : 'Paiement en attente. Ton accès s’active dès que Google le valide.',
          });
          break;
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          if (p.pendingCompletePurchase) await _iap.completePurchase(p);
          _finishBuy({'ok': true, 'purchase': purchaseJson(p)});
          break;
        case PurchaseStatus.canceled:
          if (p.pendingCompletePurchase) await _iap.completePurchase(p);
          _finishBuy({'ok': false});
          break;
        case PurchaseStatus.error:
          debugPrint('StoreBilling: achat refusé: ${p.error}');
          if (p.pendingCompletePurchase) await _iap.completePurchase(p);
          _finishBuy({'ok': false, 'error': 'L’achat n’a pas abouti. Réessaie.'});
          break;
      }
    }
  }

  void _finishBuy(Map<String, dynamic> result) {
    final c = _buying;
    _buying = null;
    if (c != null && !c.isCompleted) c.complete(result);
  }
}
