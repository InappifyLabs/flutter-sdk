import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:inappify_sdk/inappify_sdk.dart';
import 'package:inappify_sdk/models/enums/purchase_status.dart';
import 'package:url_launcher/url_launcher.dart';

/// The outcome of a paywall presentation, not an authorization decision.
enum InappifyPaywallResult {
  notPresented,
  cancelled,
  error,
  purchased,
  restored,

  /// Checkout or store processing still needs authoritative reconciliation.
  pending,
}

/// Managed paywall presentation using the already configured SDK session.
///
/// Purchases only start after the customer selects a package in the view.
/// For custom purchase handling, embed [InappifyPaywallView] instead.
abstract final class InappifyUI {
  static bool _presenting = false;

  /// Shows an offering's paywall and manages purchases and restoration.
  ///
  /// Omitting [offering] selects the current offering, optionally by placement.
  /// Android uses the Kotlin renderer; other platforms use the package fallback.
  /// [onOpenUrl] overrides external URL opening, including browser checkout.
  static Future<InappifyPaywallResult> presentPaywall(
    BuildContext context, {
    OfferingModel? offering,
    String? placementIdentifier,
    bool displayCloseButton = false,
    bool useRootNavigator = true,
    InappifyPaywallColorScheme colorScheme = InappifyPaywallColorScheme.system,
    String? locale,
    Set<String> assetHosts = const <String>{},
    ValueChanged<PackageModel>? onPurchaseStarted,
    ValueChanged<PurchaseResult>? onPurchaseCompleted,
    VoidCallback? onPurchaseCancelled,
    ValueChanged<InappifyFailure>? onPurchaseError,
    ValueChanged<InappifySdkResult<PurchaseResult>>? onPurchasePending,
    ValueChanged<InappifyRestoreResult>? onRestoreCompleted,
    ValueChanged<InappifyFailure>? onRestoreError,
    FutureOr<void> Function(String url)? onOpenUrl,
    ValueChanged<InappifyFailure>? onError,
    ValueChanged<bool>? onReady,
  }) => _present(
    context,
    offering: offering,
    placementIdentifier: placementIdentifier,
    options: _PresentationOptions(
      displayCloseButton: displayCloseButton,
      useRootNavigator: useRootNavigator,
      colorScheme: colorScheme,
      locale: locale,
      assetHosts: Set.unmodifiable(assetHosts),
      onPurchaseStarted: onPurchaseStarted,
      onPurchaseCompleted: onPurchaseCompleted,
      onPurchaseCancelled: onPurchaseCancelled,
      onPurchaseError: onPurchaseError,
      onPurchasePending: onPurchasePending,
      onRestoreCompleted: onRestoreCompleted,
      onRestoreError: onRestoreError,
      onOpenUrl: onOpenUrl,
      onError: onError,
      onReady: onReady,
    ),
  );

  /// Shows a paywall only if a fresh customer response has no active access.
  ///
  /// A failed access check returns [InappifyPaywallResult.error]; it never
  /// assumes the customer has lost access. Check entitlements again before
  /// unlocking application features, including after a purchase or restore.
  static Future<InappifyPaywallResult> presentPaywallIfNeeded(
    BuildContext context,
    String requiredEntitlementIdentifier, {
    OfferingModel? offering,
    String? placementIdentifier,
    bool displayCloseButton = false,
    bool useRootNavigator = true,
    InappifyPaywallColorScheme colorScheme = InappifyPaywallColorScheme.system,
    String? locale,
    Set<String> assetHosts = const <String>{},
    ValueChanged<PackageModel>? onPurchaseStarted,
    ValueChanged<PurchaseResult>? onPurchaseCompleted,
    VoidCallback? onPurchaseCancelled,
    ValueChanged<InappifyFailure>? onPurchaseError,
    ValueChanged<InappifySdkResult<PurchaseResult>>? onPurchasePending,
    ValueChanged<InappifyRestoreResult>? onRestoreCompleted,
    ValueChanged<InappifyFailure>? onRestoreError,
    FutureOr<void> Function(String url)? onOpenUrl,
    ValueChanged<InappifyFailure>? onError,
    ValueChanged<bool>? onReady,
  }) => _present(
    context,
    requiredEntitlementIdentifier: requiredEntitlementIdentifier,
    offering: offering,
    placementIdentifier: placementIdentifier,
    options: _PresentationOptions(
      displayCloseButton: displayCloseButton,
      useRootNavigator: useRootNavigator,
      colorScheme: colorScheme,
      locale: locale,
      assetHosts: Set.unmodifiable(assetHosts),
      onPurchaseStarted: onPurchaseStarted,
      onPurchaseCompleted: onPurchaseCompleted,
      onPurchaseCancelled: onPurchaseCancelled,
      onPurchaseError: onPurchaseError,
      onPurchasePending: onPurchasePending,
      onRestoreCompleted: onRestoreCompleted,
      onRestoreError: onRestoreError,
      onOpenUrl: onOpenUrl,
      onError: onError,
      onReady: onReady,
    ),
  );

  static Future<InappifyPaywallResult> _present(
    BuildContext context, {
    required _PresentationOptions options,
    String? requiredEntitlementIdentifier,
    OfferingModel? offering,
    String? placementIdentifier,
  }) async {
    if (_presenting) {
      _notify(
        options.onError,
        _failure('A paywall is already being presented.'),
      );
      return InappifyPaywallResult.error;
    }
    _presenting = true;
    final owner = _PaywallOwner.capture();
    final lifetime = _PresentationLifetime();
    try {
      if (offering != null && placementIdentifier != null ||
          requiredEntitlementIdentifier?.trim().isEmpty == true) {
        _notify(
          options.onError,
          _failure('Invalid paywall presentation options.'),
        );
        return InappifyPaywallResult.error;
      }
      if (!context.mounted) return InappifyPaywallResult.notPresented;
      final snapshot = InappifySdk.snapshot;
      if (snapshot.isConfigured == false ||
          snapshot.apiKey?.isNotEmpty != true ||
          snapshot.sessionState == InappifySessionState.unconfigured ||
          snapshot.sessionState == InappifySessionState.configuring) {
        _notify(
          options.onError,
          const InappifyFailure(
            code: InappifyFailureCode.notConfigured,
            message: 'Configure the SDK before presenting a paywall.',
            details: {'operation': 'presentPaywall'},
          ),
        );
        return InappifyPaywallResult.error;
      }
      if (requiredEntitlementIdentifier != null) {
        final customer = await InappifySdk.getCustomerInfoResult(
          fetchPolicy: InappifyCacheFetchPolicy.fetchCurrent,
        );
        if (!owner.isCurrent) return _identityError(options);
        if (!customer.isSuccess || customer.data == null) {
          _notify(options.onError, customer.failure ?? _malformed());
          return InappifyPaywallResult.error;
        }
        if (customer.data!.entitlements.active.containsKey(
          requiredEntitlementIdentifier,
        )) {
          return InappifyPaywallResult.notPresented;
        }
      }
      var selected = offering;
      if (selected == null) {
        final current = await InappifySdk.getCurrentOfferingResult(
          placementIdentifier: placementIdentifier,
        );
        if (!owner.isCurrent) return _identityError(options);
        if (!current.isSuccess || current.data == null) {
          _notify(options.onError, current.failure ?? _malformed());
          return InappifyPaywallResult.error;
        }
        selected = current.data;
      }
      if (!context.mounted) return InappifyPaywallResult.notPresented;
      if (!owner.isCurrent) return _identityError(options);
      if (selected!.paywall == null ||
          selected.identifier?.trim().isNotEmpty != true ||
          selected.packages?.isNotEmpty != true) {
        _notify(
          options.onError,
          _failure('The offering has no usable paywall.'),
        );
        return InappifyPaywallResult.error;
      }
      final outcome =
          await Navigator.of(
            context,
            rootNavigator: options.useRootNavigator,
          ).push<InappifyPaywallResult>(
            MaterialPageRoute(
              fullscreenDialog: true,
              builder: (_) => _ManagedPaywall(
                offering: selected!,
                owner: owner,
                lifetime: lifetime,
                options: options,
              ),
            ),
          );
      // Host navigation can remove our route despite its busy close controls.
      // Keep admission locked until the in-flight operation has settled.
      await lifetime.inFlight?.future;
      return outcome ??
          (lifetime.purchaseStarted
              ? InappifyPaywallResult.pending
              : InappifyPaywallResult.cancelled);
    } catch (_) {
      _notify(options.onError, _failure('The paywall could not be presented.'));
      return InappifyPaywallResult.error;
    } finally {
      await lifetime.inFlight?.future;
      await owner.dispose();
      _presenting = false;
    }
  }

  static InappifyPaywallResult _identityError(_PresentationOptions options) {
    _notify(options.onError, _identityFailure);
    return InappifyPaywallResult.error;
  }
}

class _PresentationOptions {
  const _PresentationOptions({
    required this.displayCloseButton,
    required this.useRootNavigator,
    required this.colorScheme,
    required this.locale,
    required this.assetHosts,
    this.onPurchaseStarted,
    this.onPurchaseCompleted,
    this.onPurchaseCancelled,
    this.onPurchaseError,
    this.onPurchasePending,
    this.onRestoreCompleted,
    this.onRestoreError,
    this.onOpenUrl,
    this.onError,
    this.onReady,
  });
  final bool displayCloseButton, useRootNavigator;
  final InappifyPaywallColorScheme colorScheme;
  final String? locale;
  final Set<String> assetHosts;
  final ValueChanged<PackageModel>? onPurchaseStarted;
  final ValueChanged<PurchaseResult>? onPurchaseCompleted;
  final VoidCallback? onPurchaseCancelled;
  final ValueChanged<InappifyFailure>? onPurchaseError;
  final ValueChanged<InappifySdkResult<PurchaseResult>>? onPurchasePending;
  final ValueChanged<InappifyRestoreResult>? onRestoreCompleted;
  final ValueChanged<InappifyFailure>? onRestoreError;
  final FutureOr<void> Function(String)? onOpenUrl;
  final ValueChanged<InappifyFailure>? onError;
  final ValueChanged<bool>? onReady;
}

class _PaywallOwner {
  _PaywallOwner.capture() {
    final snapshot = InappifySdk.snapshot;
    _identity = [snapshot.apiKey, snapshot.appId];
    _appUser = snapshot.appUserIdentifier;
    _originalCustomer = snapshot.customerInfo?.originalAppUserId;
    _authenticated = snapshot.isAuthenticated;
    _events = InappifySdk.events.listen((event) {
      if (!_matches(event.snapshot ?? InappifySdk.snapshot)) {
        _invalidated = true;
      }
    });
  }
  late final List<Object?> _identity;
  String? _appUser, _originalCustomer;
  bool? _authenticated;
  late final StreamSubscription<InappifyPlatformEvent> _events;
  bool _invalidated = false;
  bool get isCurrent => !_invalidated && _matchesCurrent;
  Future<void> dispose() => _events.cancel();
  bool get _matchesCurrent => _matches(InappifySdk.snapshot);
  bool _matches(InappifySdkSnapshot snapshot) {
    final current = [snapshot.apiKey, snapshot.appId];
    if (_appUser != null && _appUser != snapshot.appUserIdentifier ||
        _originalCustomer != null &&
            _originalCustomer != snapshot.customerInfo?.originalAppUserId ||
        _authenticated != null && _authenticated != snapshot.isAuthenticated) {
      return false;
    }
    // A first fresh read may populate metadata that an older adapter omitted.
    _appUser ??= snapshot.appUserIdentifier;
    _originalCustomer ??= snapshot.customerInfo?.originalAppUserId;
    _authenticated ??= snapshot.isAuthenticated;
    return snapshot.isConfigured != false &&
        snapshot.sessionState != InappifySessionState.unconfigured &&
        snapshot.sessionState != InappifySessionState.configuring &&
        snapshot.sessionState != InappifySessionState.recoveryRequired &&
        snapshot.isLogoutPending != true &&
        listEquals(_identity, current);
  }
}

class _PresentationLifetime {
  Completer<void>? inFlight;
  bool purchaseStarted = false;
}

class _ManagedPaywall extends StatefulWidget {
  const _ManagedPaywall({
    required this.offering,
    required this.owner,
    required this.lifetime,
    required this.options,
  });
  final OfferingModel offering;
  final _PaywallOwner owner;
  final _PresentationLifetime lifetime;
  final _PresentationOptions options;
  @override
  State<_ManagedPaywall> createState() => _ManagedPaywallState();
}

class _ManagedPaywallState extends State<_ManagedPaywall> {
  final _controller = InappifyPaywallController();
  StreamSubscription<InappifyPlatformEvent>? _events;
  bool _busy = false, _finished = false;
  bool _usingFallback =
      kIsWeb || defaultTargetPlatform != TargetPlatform.android;
  _PresentationOptions get options => widget.options;

  @override
  void initState() {
    super.initState();
    _events = InappifySdk.events.listen((_) {
      if (!widget.owner.isCurrent) _fail(_identityFailure);
    });
  }

  bool _checkOwner() {
    if (!mounted || _finished) return false;
    if (widget.owner.isCurrent) return true;
    _fail(_identityFailure);
    return false;
  }

  void _finish(InappifyPaywallResult result) {
    if (!mounted || _finished) return;
    _finished = true;
    // A callback may have pushed another route. Remove only our own route.
    final route = ModalRoute.of(context);
    if (route == null) return;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(result);
    } else {
      navigator.removeRoute(route, result);
    }
  }

  void _fail(InappifyFailure error) {
    if (!mounted || _finished) return;
    _notify(options.onError, error);
    _finish(InappifyPaywallResult.error);
  }

  Future<void> _purchase(PackageModel package) async {
    if (_busy || !_checkOwner()) return;
    widget.lifetime.inFlight = Completer<void>();
    setState(() => _busy = true);
    try {
      await _controller.setPurchaseState(loading: true, disabled: true);
      _notify(options.onPurchaseStarted, package);
      if (!_checkOwner()) return;
      final paywall = widget.offering.paywall!;
      final id = paywall.id;
      final revision = paywall.revision;
      final attributed =
          paywall.isCanonical &&
          id != null &&
          id > 0 &&
          revision != null &&
          revision > 0;
      final result = await InappifySdk.purchaseResult(
        InappifyPurchaseParams(
          packageToPurchase: package,
          paywallId: attributed ? id : null,
          paywallRevision: attributed ? revision : null,
        ),
        admissionGuard: () {
          if (!mounted || _finished || !widget.owner.isCurrent) return false;
          widget.lifetime.purchaseStarted = true;
          return true;
        },
      );
      if (!_checkOwner()) return;
      final failure = result.failure;
      if (failure != null) {
        if (failure.code == InappifyFailureCode.purchaseCancelled) {
          widget.lifetime.purchaseStarted = false;
          _call(options.onPurchaseCancelled);
        } else {
          _notify(options.onPurchaseError, failure);
          _finish(InappifyPaywallResult.error);
        }
        return;
      }
      final purchase = result.data;
      if (purchase == null) {
        _notify(options.onPurchaseError, _malformed());
        _finish(InappifyPaywallResult.error);
        return;
      }
      final mobileStatus = purchase.mobile?.storePurchaseStatus;
      if (mobileStatus == InappifyStorePurchaseStatus.rejected) {
        _notify(
          options.onPurchaseError,
          _failure('The store rejected the purchase.'),
        );
        _finish(InappifyPaywallResult.error);
      } else if (purchase.purchaseStatus == PurchaseStatus.DONE &&
          (mobileStatus == null ||
              mobileStatus == InappifyStorePurchaseStatus.completed ||
              mobileStatus == InappifyStorePurchaseStatus.restored ||
              mobileStatus == InappifyStorePurchaseStatus.alreadyProcessed)) {
        _notify(options.onPurchaseCompleted, purchase);
        _finish(InappifyPaywallResult.purchased);
      } else {
        _notify(options.onPurchasePending, result);
        if (purchase.url != null) {
          try {
            // Mobile backends own the payment-host allowlist. A failed URL
            // launch does not turn an already-created checkout into a failure.
            if (!kIsWeb) {
              final allowed = await InappifySdk.isPaymentUrlAllowed(
                purchase.url!,
              );
              if (!_checkOwner()) return;
              if (!allowed.isSuccess || allowed.data != true) {
                throw const FormatException('The payment URL is not allowed.');
              }
            }
            await _openUrl(purchase.url!);
          } catch (_) {
            if (_checkOwner()) {
              _notify(
                options.onError,
                _failure('The payment URL could not be opened.'),
              );
            }
          }
        }
        if (_checkOwner()) _finish(InappifyPaywallResult.pending);
      }
    } catch (_) {
      if (mounted && !_finished) {
        _notify(
          options.onPurchaseError,
          _failure('The purchase could not be completed.'),
        );
        _finish(InappifyPaywallResult.error);
      }
    } finally {
      widget.lifetime.inFlight?.complete();
      if (mounted && !_finished) {
        setState(() => _busy = false);
        await _controller.setPurchaseState(loading: false);
      }
    }
  }

  Future<void> _restore() async {
    if (_busy || !_checkOwner()) return;
    widget.lifetime.inFlight = Completer<void>();
    setState(() => _busy = true);
    try {
      await _controller.setPurchaseState(loading: true, disabled: true);
      final result = await InappifySdk.restoreStorePurchases(
        admissionGuard: () => mounted && !_finished && widget.owner.isCurrent,
      );
      if (!_checkOwner()) return;
      if (!result.isSuccess || result.data == null) {
        _notify(options.onRestoreError, result.failure ?? _malformed());
        _finish(InappifyPaywallResult.error);
        return;
      }
      final restored = result.data!;
      _notify(options.onRestoreCompleted, restored);
      if (restored.failedCount > 0) {
        _notify(
          options.onRestoreError,
          _failure('Some purchases could not be restored.'),
        );
      } else if (restored.restoredCount + restored.alreadyProcessedCount > 0) {
        _finish(InappifyPaywallResult.restored);
      }
    } catch (_) {
      if (mounted && !_finished) {
        _notify(
          options.onRestoreError,
          _failure('Purchases could not be restored.'),
        );
        _finish(InappifyPaywallResult.error);
      }
    } finally {
      widget.lifetime.inFlight?.complete();
      if (mounted && !_finished) {
        setState(() => _busy = false);
        await _controller.setPurchaseState(loading: false);
      }
    }
  }

  Future<void> _openUrl(String value) async {
    if (!_checkOwner()) return;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('A valid HTTPS URL is required.');
    }
    final handler = options.onOpenUrl;
    if (handler != null) {
      await handler(value);
    } else if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      throw StateError('The URL could not be opened.');
    }
  }

  Future<void> _back() async {
    if (_busy || _finished) return;
    final handled = await _controller.handleBack();
    if (!handled && mounted && !_finished) {
      _finish(InappifyPaywallResult.cancelled);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_back());
    },
    child: Scaffold(
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: EdgeInsets.only(top: _usingFallback ? 48 : 0),
              child: InappifyPaywallView(
                offering: widget.offering,
                controller: _controller,
                colorScheme: options.colorScheme,
                locale: options.locale,
                assetHosts: options.assetHosts,
                onPurchase: _purchase,
                onRestore: _restore,
                onOpenUrl: (url) async {
                  try {
                    await _openUrl(url);
                  } catch (_) {
                    if (mounted && !_finished) {
                      _notify(
                        options.onError,
                        _failure('The URL could not be opened.'),
                      );
                    }
                  }
                },
                onClose: () {
                  if (!_busy) _finish(InappifyPaywallResult.cancelled);
                },
                onReady: (fallback) {
                  if (mounted && !_finished) {
                    setState(() => _usingFallback = fallback);
                    _notify(options.onReady, fallback);
                  }
                },
                onError: (error) {
                  if (error.code == 'rendererFallback' ||
                      error.code == 'unsupportedRenderer' &&
                          (kIsWeb ||
                              defaultTargetPlatform !=
                                  TargetPlatform.android)) {
                    return;
                  }
                  _fail(
                    InappifyFailure(
                      code: InappifyFailureCode.bridgeUnavailable,
                      message: error.message,
                      details: {
                        'operation': 'presentPaywall',
                        'rendererCode': error.code,
                      },
                    ),
                  );
                },
              ),
            ),
            if (_usingFallback && !kIsWeb)
              PositionedDirectional(
                top: 0,
                start: 0,
                child: TextButton(
                  onPressed: _busy ? null : _restore,
                  child: Text(
                    Localizations.localeOf(context).languageCode == 'fa'
                        ? 'بازیابی خریدها'
                        : 'Restore purchases',
                  ),
                ),
              ),
            if (options.displayCloseButton || _usingFallback)
              PositionedDirectional(
                top: 0,
                end: 0,
                child: IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: _busy
                      ? null
                      : () => _finish(InappifyPaywallResult.cancelled),
                  icon: const Icon(Icons.close),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  @override
  void dispose() {
    _finished = true;
    unawaited(_events?.cancel());
    _controller.dispose();
    super.dispose();
  }
}

const _identityFailure = InappifyFailure(
  code: InappifyFailureCode.identityMismatch,
  message: 'The SDK session changed during paywall presentation.',
  details: {'operation': 'presentPaywall'},
);

InappifyFailure _failure(String message) => InappifyFailure(
  code: InappifyFailureCode.invalidConfiguration,
  message: message,
  details: const {'operation': 'presentPaywall'},
);

InappifyFailure _malformed() => const InappifyFailure(
  code: InappifyFailureCode.malformedResponse,
  message: 'The SDK returned no paywall operation data.',
  details: {'operation': 'presentPaywall'},
);

// Observer exceptions must never retry or change the result of a transaction.
void _notify<T>(ValueChanged<T>? observer, T value) {
  try {
    observer?.call(value);
  } catch (_) {
    // The SDK operation and its authoritative outcome remain unchanged.
  }
}

void _call(VoidCallback? observer) {
  try {
    observer?.call();
  } catch (_) {
    // Cancellation remains cancellation even when an observer throws.
  }
}
