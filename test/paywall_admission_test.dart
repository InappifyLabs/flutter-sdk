import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:inappify_sdk/inappify_sdk_platform_interface.dart';
import 'package:inappify_sdk/models/enums/purchase_status.dart';
import 'package:inappify_sdk/models/purchase_result.dart';
import 'package:inappify_sdk/src/application/inappify_coordinator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late InappifySdkPlatform previous;
  late _AdmissionPlatform platform;
  late InappifyCoordinator coordinator;

  const request = InappifyPurchaseRequest(
    productIdentifier: 'annual-product',
    offeringIdentifier: 'premium',
    packageIdentifier: 'annual',
    idempotencyKey: 'same-purchase-attempt',
    paywallId: 7,
    paywallRevision: 3,
  );

  setUp(() async {
    previous = InappifySdkPlatform.instance;
    platform = _AdmissionPlatform();
    InappifySdkPlatform.instance = platform;
    coordinator = InappifyCoordinator(fallbackPlatform: platform);
    final configured = await coordinator.configure(
      const InappifyConfigureRequest(
        apiKey: 'synthetic-app-key',
        appUserIdentifier: 'customer-a',
      ),
    );
    expect(configured.isSuccess, isTrue);
  });

  tearDown(() async {
    platform.releaseLogin();
    await coordinator.resetForTesting();
    InappifySdkPlatform.instance = previous;
  });

  test(
    'queued purchase rechecks admission after an identity transition',
    () async {
      platform.blockLogin = true;
      final transition = coordinator.login(
        const InappifyLoginRequest(appUserIdentifier: 'customer-b'),
      );
      await platform.loginStarted.future;
      final checkedOwners = <String?>[];
      final purchase = coordinator.purchase(
        request,
        admissionGuard: () {
          checkedOwners.add(coordinator.state.appUserIdentifier);
          return coordinator.state.appUserIdentifier == 'customer-a';
        },
      );

      expect(checkedOwners, isEmpty);
      expect(platform.purchases, isEmpty);
      platform.releaseLogin();
      expect((await transition).isSuccess, isTrue);
      final result = await purchase;

      expect(checkedOwners, ['customer-b']);
      expect(result.failure?.code, InappifyFailureCode.identityMismatch);
      expect(result.failure?.details['outcomeMayHaveCommitted'], isFalse);
      expect(result.snapshot?.appUserIdentifier, 'customer-b');
      expect(platform.purchases, isEmpty);
    },
  );

  test(
    'queued restore rechecks admission after an identity transition',
    () async {
      platform.blockLogin = true;
      final transition = coordinator.login(
        const InappifyLoginRequest(appUserIdentifier: 'customer-b'),
      );
      await platform.loginStarted.future;
      final checkedOwners = <String?>[];
      final restore = coordinator.restoreStorePurchases(
        admissionGuard: () {
          checkedOwners.add(coordinator.state.appUserIdentifier);
          return coordinator.state.appUserIdentifier == 'customer-a';
        },
      );

      expect(checkedOwners, isEmpty);
      expect(platform.restoreOwners, isEmpty);
      platform.releaseLogin();
      expect((await transition).isSuccess, isTrue);
      final result = await restore;

      expect(checkedOwners, ['customer-b']);
      expect(result.failure?.code, InappifyFailureCode.identityMismatch);
      expect(result.failure?.details['outcomeMayHaveCommitted'], isFalse);
      expect(result.snapshot?.appUserIdentifier, 'customer-b');
      expect(platform.restoreOwners, isEmpty);
    },
  );

  test(
    'true guards dispatch the original request and preserve operation data',
    () async {
      var purchaseChecks = 0;
      var restoreChecks = 0;
      final purchase = await coordinator.purchase(
        request,
        admissionGuard: () {
          purchaseChecks++;
          return true;
        },
      );
      final restored = await coordinator.restoreStorePurchases(
        admissionGuard: () {
          restoreChecks++;
          return true;
        },
      );

      expect(purchaseChecks, 1);
      expect(restoreChecks, 1);
      expect(platform.purchases.single, same(request));
      expect(platform.purchaseOwners, ['customer-a']);
      expect(platform.restoreOwners, ['customer-a']);
      expect(purchase.data, same(platform.purchaseData));
      expect(restored.data, same(platform.restoreData));
      expect(purchase.failure, isNull);
      expect(restored.failure, isNull);
    },
  );

  test(
    'existing unguarded purchase and restore dispatch without new restrictions',
    () async {
      final purchase = await coordinator.purchase(request);
      final restored = await coordinator.restoreStorePurchases();

      expect(platform.purchases.single, same(request));
      expect(platform.purchaseOwners, ['customer-a']);
      expect(platform.restoreOwners, ['customer-a']);
      expect(purchase.data, same(platform.purchaseData));
      expect(restored.data, same(platform.restoreData));
      expect(purchase.isSuccess, isTrue);
      expect(restored.isSuccess, isTrue);
    },
  );
}

class _AdmissionPlatform extends InappifySdkPlatform {
  final loginStarted = Completer<void>();
  final _loginRelease = Completer<void>();
  final purchases = <InappifyPurchaseRequest>[];
  final purchaseOwners = <String>[];
  final restoreOwners = <String>[];
  final purchaseData = PurchaseResult(purchaseStatus: PurchaseStatus.DONE);
  final restoreData = const InappifyRestoreResult(
    restoredCount: 1,
    alreadyProcessedCount: 0,
    failedCount: 0,
  );
  String _user = 'customer-a';
  int _revision = 1;
  bool blockLogin = false;

  InappifySdkSnapshot get _snapshot => InappifySdkSnapshot(
    appId: 7,
    appUserIdentifier: _user,
    isConfigured: true,
    isAuthenticated: true,
    isLogoutPending: false,
    revision: _revision,
    sessionState: InappifySessionState.authenticated,
    mobileProtocol: InappifyMobileProtocol.goV2,
  );

  @override
  Future<InappifyBackendCapabilities> getCapabilities() async =>
      InappifyBackendCapabilities(
        backendKind: InappifyBackendKind.methodChannel,
        protocolVersion: InappifyBackendCapabilities.currentProtocolVersion,
        ownsSession: true,
        supportedOperations: Set<InappifyOperation>.of(
          InappifyOperation.values,
        ),
      );

  @override
  Future<InappifySdkResult<void>> configure(
    InappifyConfigureRequest request,
  ) async {
    _user = request.appUserIdentifier!;
    return InappifySdkResult.success(snapshot: _snapshot);
  }

  @override
  Future<InappifySdkResult<void>> login(InappifyLoginRequest request) async {
    if (blockLogin) {
      loginStarted.complete();
      await _loginRelease.future;
    }
    _user = request.appUserIdentifier;
    _revision++;
    return InappifySdkResult.success(snapshot: _snapshot);
  }

  void releaseLogin() {
    if (!_loginRelease.isCompleted) _loginRelease.complete();
  }

  @override
  Future<InappifySdkResult<PurchaseResult>> purchase(
    InappifyPurchaseRequest request,
  ) async {
    purchases.add(request);
    purchaseOwners.add(_user);
    return InappifySdkResult.success(data: purchaseData, snapshot: _snapshot);
  }

  @override
  Future<InappifySdkResult<InappifyRestoreResult>>
  restoreStorePurchases() async {
    restoreOwners.add(_user);
    return InappifySdkResult.success(data: restoreData, snapshot: _snapshot);
  }
}
