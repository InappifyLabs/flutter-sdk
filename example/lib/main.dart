import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:inappify_sdk/inappify_sdk.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const InappifyExampleApp());
}

/// Supply the public app key and optional user identifier with --dart-define.
/// No SDK network operation runs until a button is pressed.
class InappifyExampleApp extends StatelessWidget {
  const InappifyExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Inappify example',
    theme: ThemeData(colorSchemeSeed: Colors.teal),
    home: const _ExamplePage(),
  );
}

class _ExamplePage extends StatefulWidget {
  const _ExamplePage();

  @override
  State<_ExamplePage> createState() => _ExamplePageState();
}

class _ExamplePageState extends State<_ExamplePage> {
  static const _appKey = String.fromEnvironment('INAPPIFY_PUBLIC_APP_KEY');
  static const _userId = String.fromEnvironment('INAPPIFY_APP_USER_ID');

  bool _busy = false;
  bool _configured = false;
  String _message = 'Provide a public app key, then configure the SDK.';
  OfferingModel? _offering;
  InappifySdkResult<PurchaseResult>? _pendingPurchase;

  Future<void> _perform(Future<String> Function() operation) async {
    setState(() => _busy = true);
    try {
      final message = await operation();
      if (mounted) setState(() => _message = message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _failure(InappifyFailure? failure) =>
      'Operation failed: ${failure?.code ?? 'unknown'}';

  Future<String> _configure() async {
    if (_appKey.isEmpty) return 'Set INAPPIFY_PUBLIC_APP_KEY first.';
    // Web starts anonymously; authenticated Web users need a backend Identity
    // Ticket through configureAuthenticatedWebSessionResult (see docs/WEB.md).
    final result = await InappifySdk.configureResult(
      apiKey: _appKey,
      appUserIdentifier: kIsWeb || _userId.isEmpty ? null : _userId,
    );
    _configured = result.isSuccess;
    return result.isSuccess
        ? 'Configured. Backend SDK: ${InappifySdk.sdkVersion}'
        : _failure(result.failure);
  }

  Future<String> _loadOffering() async {
    final result = await InappifySdk.getCurrentOfferingResult();
    if (!result.isSuccess) return _failure(result.failure);
    _offering = result.data;
    return _offering == null
        ? 'No offering selected by the server.'
        : 'Current offering: ${_offering!.identifier}';
  }

  Future<String> _showPaywall({bool onlyIfNeeded = false}) async {
    final offering = _offering;
    if (offering == null) return 'Load an offering first.';
    InappifyFailure? failure;
    void retainPending(InappifySdkResult<PurchaseResult> result) {
      // This observer does not launch checkout. InappifyUI opens the URL once.
      // A production host should preserve its existing durable recovery context.
      _pendingPurchase = result;
    }

    void recordError(InappifyFailure value) {
      failure = value;
      if (value.details['outcomeMayHaveCommitted'] == true) {
        retainPending(
          InappifySdkResult<PurchaseResult>.failure(
            value,
            snapshot: InappifySdk.snapshot,
          ),
        );
      }
    }

    final outcome = onlyIfNeeded
        ? await InappifyUI.presentPaywallIfNeeded(
            context,
            'premium',
            offering: offering,
            displayCloseButton: true,
            assetHosts: const {'api.inappify.com'},
            onPurchasePending: retainPending,
            onPurchaseError: recordError,
            onError: recordError,
          )
        : await InappifyUI.presentPaywall(
            context,
            offering: offering,
            displayCloseButton: true,
            assetHosts: const {'api.inappify.com'},
            onPurchasePending: retainPending,
            onPurchaseError: recordError,
            onError: recordError,
          );
    if (outcome == InappifyPaywallResult.pending) {
      return 'Payment is pending. Reconcile it before trying to pay again.';
    }
    if (outcome == InappifyPaywallResult.error) {
      return _pendingPurchase != null
          ? 'Payment status is uncertain. Check it before trying to pay again.'
          : _failure(failure);
    }
    if (outcome == InappifyPaywallResult.cancelled) return 'Paywall closed.';
    // A presentation result never substitutes for current entitlement access.
    final customer = await InappifySdk.getCustomerInfoResult(
      fetchPolicy: InappifyCacheFetchPolicy.fetchCurrent,
    );
    if (!customer.isSuccess) return _failure(customer.failure);
    return customer.data?.entitlements.active.containsKey('premium') == true
        ? 'Premium access is active.'
        : 'Paywall result: ${outcome.name}. Premium access is not active.';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Inappify example')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(_message),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _busy ? null : () => _perform(_configure),
          child: const Text('Configure'),
        ),
        OutlinedButton(
          onPressed: _busy || !_configured
              ? null
              : () => _perform(_loadOffering),
          child: const Text('Load current offering'),
        ),
        OutlinedButton(
          onPressed: _busy || !_configured
              ? null
              : () => _perform(() async {
                  final result = await InappifySdk.getCustomerInfoResult();
                  return result.isSuccess
                      ? 'Customer refreshed. Entitlements: '
                            '${result.data?.entitlements.length ?? 0}'
                      : _failure(result.failure);
                }),
          child: const Text('Refresh customer'),
        ),
        OutlinedButton(
          onPressed: _busy || !_configured || kIsWeb
              ? null
              : () => _perform(() async {
                  final result = await InappifySdk.syncStorePurchases();
                  return result.isSuccess
                      ? 'Purchase sync completed.'
                      : _failure(result.failure);
                }),
          child: const Text('Sync store purchases'),
        ),
        if (_offering != null)
          FilledButton(
            onPressed: _busy || _pendingPurchase != null
                ? null
                : () => _perform(_showPaywall),
            child: const Text('Show paywall'),
          ),
        if (_offering != null)
          OutlinedButton(
            onPressed: _busy || _pendingPurchase != null
                ? null
                : () => _perform(() => _showPaywall(onlyIfNeeded: true)),
            child: const Text('Show only without premium access'),
          ),
        const SizedBox(height: 20),
        const Text(
          'Choosing a purchase on the paywall starts a real purchase. '
          'Nothing runs until you press a button. Use your app\'s recovery '
          'and durable consumable delivery flow for pending payments. '
          'Web also requires the JavaScript provider bundle described in docs/WEB.md.',
        ),
      ],
    ),
  );
}
