import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inappify_sdk/inappify_sdk.dart';
import 'package:inappify_sdk/inappify_sdk_platform_interface.dart';
import 'package:inappify_sdk/models/entitlement_model.dart';
import 'package:inappify_sdk/models/enums/purchase_status.dart';
import 'package:inappify_sdk/models/offerings_model.dart';
import 'package:inappify_sdk/models/paywall.dart';
import 'package:inappify_sdk/models/store_product_model.dart';
import 'package:inappify_sdk/src/bootstrap/inappify_sdk_runtime.dart';

OfferingModel _offering({String identifier = 'main', bool canonical = true}) =>
    OfferingModel(
      identifier: identifier,
      packages: [
        PackageModel(
          identifier: 'annual',
          name: 'Annual',
          product: StoreProductModel(
            identifier: '$identifier-product',
            name: '$identifier annual plan',
          ),
        ),
      ],
      paywall: canonical
          ? Paywall.fromJson({'schema_version': 3, 'id': 12, 'revision': 8})
          : Paywall(id: 12),
    );

const _networkFailure = InappifyFailure(
  code: InappifyFailureCode.network,
  message: 'Fixture network unavailable.',
  isRetryable: true,
);

class _Platform extends InappifySdkPlatform {
  final _events = StreamController<InappifyPlatformEvent>.broadcast(sync: true);
  final offering = _offering();
  String user = 'customer-a';
  CustomerInfo customer = CustomerInfo(originalAppUserId: 'customer-a');
  int revision = 1;
  final customerRequests = <InappifyRefreshRequest>[];
  final offeringRequests = <InappifyCurrentOfferingRequest>[];
  final purchaseRequests = <InappifyPurchaseRequest>[];
  int restoreCalls = 0;
  Future<InappifySdkResult<CustomerInfo>> Function()? customerHandler;
  Future<InappifySdkResult<OfferingModel>> Function()? offeringHandler;
  Future<InappifySdkResult<PurchaseResult>> Function()? purchaseHandler;
  Future<InappifySdkResult<InappifyRestoreResult>> Function()? restoreHandler;
  bool paymentUrlAllowed = true;

  InappifySdkSnapshot get snapshot => InappifySdkSnapshot(
    apiKey: 'public-ui-fixture',
    appId: 1,
    appUserIdentifier: user,
    customerInfo: customer,
    offerings: OfferingsModel(offerings: [offering]),
    sessionState: InappifySessionState.authenticated,
    isConfigured: true,
    isAuthenticated: true,
    isLogoutPending: false,
    mobileProtocol: InappifyMobileProtocol.goV2,
    revision: revision,
  );

  InappifySdkResult<T> success<T>(T data) =>
      InappifySdkResult<T>.success(data: data, snapshot: snapshot);

  @override
  Stream<InappifyPlatformEvent> get events => _events.stream;

  @override
  Future<InappifyBackendCapabilities> getCapabilities() async =>
      InappifyBackendCapabilities(
        backendKind: InappifyBackendKind.methodChannel,
        protocolVersion: InappifyBackendCapabilities.currentProtocolVersion,
        ownsSession: true,
        supportedOperations: InappifyOperation.values.toSet(),
        sdkVersion: 'ui-fixture',
      );

  @override
  Future<InappifySdkResult<void>> configure(
    InappifyConfigureRequest request,
  ) async => InappifySdkResult<void>.success(snapshot: snapshot);

  @override
  Future<InappifySdkResult<void>> login(InappifyLoginRequest request) async {
    user = request.appUserIdentifier;
    customer = CustomerInfo(originalAppUserId: user);
    revision++;
    return InappifySdkResult<void>.success(snapshot: snapshot);
  }

  @override
  Future<InappifySdkResult<CustomerInfo>> getCustomerInfo(
    InappifyRefreshRequest request,
  ) {
    customerRequests.add(request);
    return customerHandler?.call() ?? Future.value(success(customer));
  }

  @override
  Future<InappifySdkResult<OfferingModel>> getCurrentOffering(
    InappifyCurrentOfferingRequest request,
  ) {
    offeringRequests.add(request);
    return offeringHandler?.call() ?? Future.value(success(offering));
  }

  @override
  Future<InappifySdkResult<PurchaseResult>> purchase(
    InappifyPurchaseRequest request,
  ) {
    purchaseRequests.add(request);
    return purchaseHandler?.call() ??
        Future.value(
          success(PurchaseResult(purchaseStatus: PurchaseStatus.DONE)),
        );
  }

  @override
  Future<InappifySdkResult<InappifyRestoreResult>> restoreStorePurchases() {
    restoreCalls++;
    return restoreHandler?.call() ??
        Future.value(
          success(
            const InappifyRestoreResult(
              restoredCount: 1,
              alreadyProcessedCount: 0,
              failedCount: 0,
            ),
          ),
        );
  }

  @override
  Future<InappifySdkResult<bool>> isPaymentUrlAllowed(String url) async =>
      success(paymentUrlAllowed);

  void changeOwner() {
    user = 'customer-b';
    customer = CustomerInfo(originalAppUserId: user);
    revision++;
    _events.add(
      InappifyPlatformEvent(
        type: InappifyPlatformEventType.authenticationChanged,
        snapshot: snapshot,
      ),
    );
  }

  Future<void> dispose() => _events.close();
}

class _Fixture {
  _Fixture(this.tester, this.platform);
  final WidgetTester tester;
  final _Platform platform;
  final navigatorKey = GlobalKey<NavigatorState>();
  late BuildContext context;

  Future<void> mount() async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: Builder(
          builder: (value) {
            context = value;
            return const Scaffold(body: Text('Host application'));
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  InappifyPaywallView get view =>
      tester.widget<InappifyPaywallView>(find.byType(InappifyPaywallView));

  Future<void> buy() async {
    await tester.tap(find.widgetWithText(ElevatedButton, 'main annual plan'));
    await settle();
  }

  Future<void> close() async {
    view.onClose!();
    await settle();
  }

  Future<void> settle() async {
    // Allow the SDK's real async queue to schedule its next UI frame before
    // asking the widget clock to settle animations and post-frame callbacks.
    await Future<void>.delayed(Duration.zero);
    await tester.pumpAndSettle();
    await Future<void>.delayed(Duration.zero);
    await tester.pumpAndSettle();
  }
}

void _uiTest(String description, Future<void> Function(_Fixture) body) {
  testWidgets(description, (tester) async {
    final previousTarget = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final fixture = _Fixture(tester, _platform);
    try {
      await fixture.mount();
      // The SDK's process-wide operation queue is initialized in setUp's real
      // async zone. Keep semantic SDK waits in that zone while pumping the UI.
      await tester.runAsync(() => body(fixture));
    } finally {
      debugDefaultTargetPlatformOverride = previousTarget;
    }
  });
}

late _Platform _platform;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late InappifySdkPlatform previousPlatform;
  setUp(() async {
    previousPlatform = InappifySdkPlatform.instance;
    _platform = _Platform();
    await InappifySdkRuntime.coordinator.resetForTesting();
    InappifySdkPlatform.instance = _platform;
    expect(await InappifySdk.configure(apiKey: 'public-ui-fixture'), isTrue);
  });
  tearDown(() async {
    await InappifySdkRuntime.coordinator.resetForTesting();
    InappifySdkPlatform.instance = previousPlatform;
    await _platform.dispose();
  });
  _uiTest('fresh active entitlement skips paywall and offering lookup', (
    f,
  ) async {
    f.platform.customer = CustomerInfo(
      originalAppUserId: 'customer-a',
      entitlements: [EntitlementModel(identifier: 'pro', isActive: true)],
    );
    expect(
      await InappifyUI.presentPaywallIfNeeded(f.context, 'pro'),
      InappifyPaywallResult.notPresented,
    );
    expect(
      f.platform.customerRequests.single.fetchPolicy,
      InappifyCacheFetchPolicy.fetchCurrent,
    );
    expect(f.platform.offeringRequests, isEmpty);
    expect(find.byType(InappifyPaywallView), findsNothing);
  });

  _uiTest('expired active flag is evaluated before conditional presentation', (
    f,
  ) async {
    f.platform.customer = CustomerInfo(
      originalAppUserId: 'customer-a',
      entitlementEvaluationTimeMillis: DateTime.utc(
        2030,
      ).millisecondsSinceEpoch,
      entitlements: [
        EntitlementModel(
          identifier: 'pro',
          isActive: true,
          expirationDate: '2029-12-31T23:59:59Z',
        ),
      ],
    );
    final result = InappifyUI.presentPaywallIfNeeded(f.context, 'pro');
    await f.settle();
    expect(find.byType(InappifyPaywallView), findsOneWidget);
    await f.close();
    expect(await result, InappifyPaywallResult.cancelled);
  });

  _uiTest('failed fresh access check reports error without showing old offer', (
    f,
  ) async {
    f.platform.customerHandler = () async =>
        InappifySdkResult.failure(_networkFailure);
    final errors = <InappifyFailure>[];
    expect(
      await InappifyUI.presentPaywallIfNeeded(
        f.context,
        'pro',
        onError: errors.add,
      ),
      InappifyPaywallResult.error,
    );
    expect(errors.single.code, InappifyFailureCode.network);
    expect(f.platform.offeringRequests, isEmpty);
    expect(find.byType(InappifyPaywallView), findsNothing);
  });

  _uiTest('current placement lookup passes display options to embedded view', (
    f,
  ) async {
    final result = InappifyUI.presentPaywall(
      f.context,
      placementIdentifier: 'onboarding',
      colorScheme: InappifyPaywallColorScheme.dark,
      locale: 'fa-IR',
      assetHosts: {'assets.example.test'},
    );
    await f.settle();
    expect(
      f.platform.offeringRequests.single.placementIdentifier,
      'onboarding',
    );
    expect(f.view.offering, same(f.platform.offering));
    expect(f.view.colorScheme, InappifyPaywallColorScheme.dark);
    expect(f.view.locale, 'fa-IR');
    expect(f.view.assetHosts, {'assets.example.test'});
    expect(find.byTooltip('Close'), findsOneWidget);
    expect(find.text('Restore purchases'), findsOneWidget);
    await f.close();
    expect(await result, InappifyPaywallResult.cancelled);
  });

  _uiTest(
    'supplied offering purchases exact package and canonical attribution',
    (f) async {
      final selected = _offering();
      final started = <PackageModel>[];
      final completed = <PurchaseResult>[];
      final result = InappifyUI.presentPaywall(
        f.context,
        offering: selected,
        onPurchaseStarted: started.add,
        onPurchaseCompleted: completed.add,
      );
      await f.settle();
      await f.buy();
      expect(await result, InappifyPaywallResult.purchased);
      expect(f.platform.offeringRequests, isEmpty);
      expect(started.single, same(selected.packages!.single));
      final request = f.platform.purchaseRequests.single;
      expect(request.packageToPurchase, same(selected.packages!.single));
      expect(request.offeringIdentifier, 'main');
      expect(request.packageIdentifier, 'annual');
      expect(request.productIdentifier, 'main-product');
      expect(request.paywallId, 12);
      expect(request.paywallRevision, 8);
      expect(request.idempotencyKey, isNotEmpty);
      expect(completed.single.purchaseStatus, PurchaseStatus.DONE);
    },
  );

  _uiTest('legacy offering purchase does not fabricate revision attribution', (
    f,
  ) async {
    final result = InappifyUI.presentPaywall(
      f.context,
      offering: _offering(canonical: false),
    );
    await f.settle();
    await f.buy();
    expect(await result, InappifyPaywallResult.purchased);
    expect(f.platform.purchaseRequests.single.paywallId, isNull);
    expect(f.platform.purchaseRequests.single.paywallRevision, isNull);
  });

  _uiTest('redirect checkout opens provided URL and returns pending', (
    f,
  ) async {
    final purchase = PurchaseResult(
      purchaseStatus: PurchaseStatus.NEEDTOPAY,
      url: 'https://pay.example.test/checkout',
      checkoutId: 'checkout-1',
    );
    f.platform.purchaseHandler = () async => f.platform.success(purchase);
    final urls = <String>[];
    final pending = <InappifySdkResult<PurchaseResult>>[];
    final completed = <PurchaseResult>[];
    final result = InappifyUI.presentPaywall(
      f.context,
      offering: f.platform.offering,
      onOpenUrl: urls.add,
      onPurchasePending: pending.add,
      onPurchaseCompleted: completed.add,
    );
    await f.settle();
    await f.buy();
    expect(await result, InappifyPaywallResult.pending);
    expect(urls, ['https://pay.example.test/checkout']);
    expect(pending.single.data, same(purchase));
    expect(completed, isEmpty);
  });

  for (final status in [
    InappifyStorePurchaseStatus.processing,
    InappifyStorePurchaseStatus.deliveryRequired,
    InappifyStorePurchaseStatus.consumeRequired,
  ]) {
    _uiTest('DONE with ${status.name} workflow remains pending', (f) async {
      f.platform.purchaseHandler = () async => f.platform.success(
        PurchaseResult(
          purchaseStatus: PurchaseStatus.DONE,
          mobile: InappifyMobilePurchaseData(storePurchaseStatus: status),
        ),
      );
      final completed = <PurchaseResult>[];
      final result = InappifyUI.presentPaywall(
        f.context,
        offering: f.platform.offering,
        onPurchaseCompleted: completed.add,
      );
      await f.settle();
      await f.buy();
      expect(await result, InappifyPaywallResult.pending);
      expect(completed, isEmpty);
    });
  }

  _uiTest('definitive purchase cancellation permits retry on same paywall', (
    f,
  ) async {
    f.platform.purchaseHandler = () async => InappifySdkResult.failure(
      const InappifyFailure(
        code: InappifyFailureCode.purchaseCancelled,
        message: 'Cancelled by customer.',
      ),
    );
    var cancellations = 0;
    final result = InappifyUI.presentPaywall(
      f.context,
      offering: f.platform.offering,
      onPurchaseCancelled: () => cancellations++,
    );
    await f.settle();
    await f.buy();
    expect(cancellations, 1);
    expect(find.byType(InappifyPaywallView), findsOneWidget);
    f.platform.purchaseHandler = null;
    await f.buy();
    expect(await result, InappifyPaywallResult.purchased);
    expect(f.platform.purchaseRequests, hasLength(2));
    expect(
      f.platform.purchaseRequests.map((r) => r.idempotencyKey).toSet(),
      hasLength(2),
    );
  });

  _uiTest('purchase failure reports typed error and never reports completion', (
    f,
  ) async {
    f.platform.purchaseHandler = () async =>
        InappifySdkResult.failure(_networkFailure);
    final errors = <InappifyFailure>[];
    final completed = <PurchaseResult>[];
    final result = InappifyUI.presentPaywall(
      f.context,
      offering: f.platform.offering,
      onPurchaseError: errors.add,
      onPurchaseCompleted: completed.add,
    );
    await f.settle();
    await f.buy();
    expect(await result, InappifyPaywallResult.error);
    expect(errors.single.code, InappifyFailureCode.network);
    expect(completed, isEmpty);
  });

  for (final alreadyProcessed in [false, true]) {
    _uiTest(
      'restore ${alreadyProcessed ? 'existing' : 'new'} purchases completes restored',
      (f) async {
        final restored = InappifyRestoreResult(
          restoredCount: alreadyProcessed ? 0 : 1,
          alreadyProcessedCount: alreadyProcessed ? 1 : 0,
          failedCount: 0,
        );
        f.platform.restoreHandler = () async => f.platform.success(restored);
        final notifications = <InappifyRestoreResult>[];
        final result = InappifyUI.presentPaywall(
          f.context,
          offering: f.platform.offering,
          onRestoreCompleted: notifications.add,
        );
        await f.settle();
        await f.view.onRestore!();
        await f.settle();
        expect(await result, InappifyPaywallResult.restored);
        expect(notifications.single, same(restored));
        expect(f.platform.restoreCalls, 1);
      },
    );
  }

  for (final failedCount in [0, 1]) {
    _uiTest('empty or partial restore $failedCount keeps paywall actionable', (
      f,
    ) async {
      f.platform.restoreHandler = () async => f.platform.success(
        InappifyRestoreResult(
          restoredCount: 0,
          alreadyProcessedCount: 0,
          failedCount: failedCount,
        ),
      );
      final errors = <InappifyFailure>[];
      final result = InappifyUI.presentPaywall(
        f.context,
        offering: f.platform.offering,
        onRestoreError: errors.add,
      );
      await f.settle();
      await f.view.onRestore!();
      await f.settle();
      expect(find.byType(InappifyPaywallView), findsOneWidget);
      expect(errors, hasLength(failedCount));
      await f.buy();
      expect(await result, InappifyPaywallResult.purchased);
    });
  }

  _uiTest('close button and system Back each complete cancelled', (f) async {
    var result = InappifyUI.presentPaywall(
      f.context,
      offering: f.platform.offering,
      displayCloseButton: true,
    );
    await f.settle();
    await f.tester.tap(find.byTooltip('Close'));
    await f.settle();
    expect(await result, InappifyPaywallResult.cancelled);
    result = InappifyUI.presentPaywall(
      f.context,
      offering: f.platform.offering,
    );
    await f.settle();
    await f.tester.binding.handlePopRoute();
    await f.settle();
    expect(await result, InappifyPaywallResult.cancelled);
  });

  _uiTest(
    'concurrent preflight admits one route and releases lock after close',
    (f) async {
      final current = Completer<InappifySdkResult<OfferingModel>>();
      f.platform.offeringHandler = () => current.future;
      final first = InappifyUI.presentPaywall(f.context);
      await f.tester.pump();
      expect(
        await InappifyUI.presentPaywall(f.context),
        InappifyPaywallResult.error,
      );
      expect(f.platform.offeringRequests, hasLength(1));
      current.complete(f.platform.success(f.platform.offering));
      await f.settle();
      expect(find.byType(InappifyPaywallView), findsOneWidget);
      await f.close();
      expect(await first, InappifyPaywallResult.cancelled);
      final next = InappifyUI.presentPaywall(
        f.context,
        offering: f.platform.offering,
      );
      await f.settle();
      await f.close();
      expect(await next, InappifyPaywallResult.cancelled);
    },
  );

  _uiTest('owner change during access fetch cannot show old customer paywall', (
    f,
  ) async {
    final access = Completer<InappifySdkResult<CustomerInfo>>();
    f.platform.customerHandler = () => access.future;
    final errors = <InappifyFailure>[];
    final result = InappifyUI.presentPaywallIfNeeded(
      f.context,
      'pro',
      onError: errors.add,
    );
    await f.tester.pump();
    f.platform.changeOwner();
    access.complete(f.platform.success(f.platform.customer));
    await f.settle();
    expect(await result, InappifyPaywallResult.error);
    expect(errors.single.code, InappifyFailureCode.identityMismatch);
    expect(find.byType(InappifyPaywallView), findsNothing);
    expect(f.platform.offeringRequests, isEmpty);
  });

  _uiTest('owner change while buying prevents late success callback', (
    f,
  ) async {
    final purchase = Completer<InappifySdkResult<PurchaseResult>>();
    f.platform.purchaseHandler = () => purchase.future;
    final completed = <PurchaseResult>[];
    final result = InappifyUI.presentPaywall(
      f.context,
      offering: f.platform.offering,
      onPurchaseCompleted: completed.add,
    );
    await f.settle();
    await f.buy();
    expect(f.platform.purchaseRequests, hasLength(1));
    f.platform.changeOwner();
    await f.settle();
    purchase.complete(
      f.platform.success(PurchaseResult(purchaseStatus: PurchaseStatus.DONE)),
    );
    await f.settle();
    expect(await result, InappifyPaywallResult.error);
    expect(completed, isEmpty);
  });

  _uiTest(
    'duplicate taps and close while purchase pending cannot start second buy',
    (f) async {
      final purchase = Completer<InappifySdkResult<PurchaseResult>>();
      f.platform.purchaseHandler = () => purchase.future;
      final result = InappifyUI.presentPaywall(
        f.context,
        offering: f.platform.offering,
        displayCloseButton: true,
      );
      await f.settle();
      final callback = f.view.onPurchase;
      final first = callback(f.platform.offering.packages!.single);
      final second = callback(f.platform.offering.packages!.single);
      await f.settle();
      expect(f.platform.purchaseRequests, hasLength(1));
      expect(
        f.tester.widget<IconButton>(find.byType(IconButton)).onPressed,
        isNull,
      );
      f.view.onClose!();
      await f.tester.binding.handlePopRoute();
      await f.settle();
      expect(find.byType(InappifyPaywallView), findsOneWidget);
      purchase.complete(
        f.platform.success(PurchaseResult(purchaseStatus: PurchaseStatus.DONE)),
      );
      await first;
      await second;
      await f.settle();
      expect(await result, InappifyPaywallResult.purchased);
    },
  );

  _uiTest('completion callback pushing route does not pop the host new route', (
    f,
  ) async {
    final result = InappifyUI.presentPaywall(
      f.context,
      offering: f.platform.offering,
      onPurchaseCompleted: (_) {
        unawaited(
          f.navigatorKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  const Scaffold(body: Text('Post-purchase destination')),
            ),
          ),
        );
      },
    );
    await f.settle();
    await f.buy();
    expect(await result, InappifyPaywallResult.purchased);
    expect(find.text('Post-purchase destination'), findsOneWidget);
    expect(find.byType(InappifyPaywallView), findsNothing);
  });

  _uiTest('ordinary snapshot revision refresh preserves active presentation', (
    f,
  ) async {
    final result = InappifyUI.presentPaywall(
      f.context,
      offering: f.platform.offering,
    );
    await f.settle();
    f.platform.revision++;
    await InappifySdk.getCustomerInfoResult();
    await f.settle();
    expect(find.byType(InappifyPaywallView), findsOneWidget);
    await f.buy();
    expect(await result, InappifyPaywallResult.purchased);
  });

  _uiTest('queued login from purchase observer rejects old customer purchase', (
    f,
  ) async {
    final errors = <InappifyFailure>[];
    final result = InappifyUI.presentPaywall(
      f.context,
      offering: f.platform.offering,
      onPurchaseStarted: (_) =>
          unawaited(InappifySdk.logInResult('customer-b')),
      onError: errors.add,
    );
    await f.settle();
    await f.buy();
    expect(await result, InappifyPaywallResult.error);
    expect(f.platform.user, 'customer-b');
    expect(f.platform.purchaseRequests, isEmpty);
    expect(errors.single.code, InappifyFailureCode.identityMismatch);
  });

  _uiTest(
    'host removing busy route keeps admission locked until purchase settles',
    (f) async {
      final purchase = Completer<InappifySdkResult<PurchaseResult>>();
      f.platform.purchaseHandler = () => purchase.future;
      final completed = <PurchaseResult>[];
      final result = InappifyUI.presentPaywall(
        f.context,
        offering: f.platform.offering,
        onPurchaseCompleted: completed.add,
      );
      await f.settle();
      await f.buy();
      final route = ModalRoute.of(
        f.tester.element(find.byType(InappifyPaywallView)),
      )!;
      f.navigatorKey.currentState!.removeRoute(route);
      await f.settle();
      expect(
        await InappifyUI.presentPaywall(
          f.context,
          offering: f.platform.offering,
        ),
        InappifyPaywallResult.error,
      );
      expect(f.platform.purchaseRequests, hasLength(1));
      purchase.complete(
        f.platform.success(PurchaseResult(purchaseStatus: PurchaseStatus.DONE)),
      );
      await f.settle();
      expect(await result, InappifyPaywallResult.pending);
      expect(completed, isEmpty);
      final next = InappifyUI.presentPaywall(
        f.context,
        offering: f.platform.offering,
      );
      await f.settle();
      await f.close();
      expect(await next, InappifyPaywallResult.cancelled);
    },
  );

  _uiTest(
    'observer exceptions do not retry or change authoritative purchase result',
    (f) async {
      final result = InappifyUI.presentPaywall(
        f.context,
        offering: f.platform.offering,
        onPurchaseStarted: (_) => throw StateError('Observer failed.'),
        onPurchaseCompleted: (_) => throw StateError('Observer failed.'),
        onReady: (_) => throw StateError('Observer failed.'),
      );
      await f.settle();
      await f.buy();
      expect(await result, InappifyPaywallResult.purchased);
      expect(f.platform.purchaseRequests, hasLength(1));
      expect(f.tester.takeException(), isNull);
    },
  );

  _uiTest(
    'payment host rejection preserves pending checkout without opening URL',
    (f) async {
      f.platform.paymentUrlAllowed = false;
      f.platform.purchaseHandler = () async => f.platform.success(
        PurchaseResult(
          purchaseStatus: PurchaseStatus.NEEDTOPAY,
          url: 'https://untrusted.example.test/checkout',
          checkoutId: 'checkout-1',
        ),
      );
      final urls = <String>[];
      final errors = <InappifyFailure>[];
      final result = InappifyUI.presentPaywall(
        f.context,
        offering: f.platform.offering,
        onOpenUrl: urls.add,
        onError: errors.add,
      );
      await f.settle();
      await f.buy();
      expect(await result, InappifyPaywallResult.pending);
      expect(urls, isEmpty);
      expect(errors, hasLength(1));
      expect(f.platform.purchaseRequests, hasLength(1));
    },
  );

  _uiTest(
    'offering lookup failure reports error without presenting cached catalog',
    (f) async {
      f.platform.offeringHandler = () async =>
          InappifySdkResult.failure(_networkFailure);
      final errors = <InappifyFailure>[];
      expect(
        await InappifyUI.presentPaywall(f.context, onError: errors.add),
        InappifyPaywallResult.error,
      );
      expect(errors.single.code, InappifyFailureCode.network);
      expect(find.byType(InappifyPaywallView), findsNothing);
    },
  );

  _uiTest(
    'mutually exclusive offering and placement reject before platform lookup',
    (f) async {
      expect(
        await InappifyUI.presentPaywall(
          f.context,
          offering: f.platform.offering,
          placementIdentifier: 'onboarding',
        ),
        InappifyPaywallResult.error,
      );
      expect(f.platform.offeringRequests, isEmpty);
      expect(find.byType(InappifyPaywallView), findsNothing);
    },
  );

  _uiTest(
    'empty entitlement identifier rejects before fresh customer request',
    (f) async {
      expect(
        await InappifyUI.presentPaywallIfNeeded(f.context, '   '),
        InappifyPaywallResult.error,
      );
      expect(f.platform.customerRequests, isEmpty);
      expect(f.platform.offeringRequests, isEmpty);
    },
  );
}
