import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inappify_sdk/models/offering_model.dart';
import 'package:inappify_sdk/models/package_model.dart';

/// Host appearance preference. System follows Android's current configuration.
enum InappifyPaywallColorScheme { system, light, dark }

/// A rendering or callback failure. Rendering never starts a purchase itself.
class InappifyPaywallError implements Exception {
  const InappifyPaywallError({required this.code, required this.message});

  final String code;
  final String message;

  @override
  String toString() => 'InappifyPaywallError($code): $message';
}

/// Controls the existing view without recreating its selection or step history.
class InappifyPaywallController {
  _InappifyPaywallViewState? _view;
  bool _loading = false;
  bool _disabled = false;
  bool _disposed = false;

  /// Host-owned busy state, independent of the temporary purchase callback lock.
  Future<void> setPurchaseState({
    required bool loading,
    bool disabled = false,
  }) {
    if (_disposed) return Future<void>.value();
    _loading = loading;
    _disabled = disabled;
    return _view?._syncPurchaseState() ?? Future<void>.value();
  }

  /// Lets the renderer close an open sheet or return to its previous step.
  Future<bool> handleBack() {
    if (_disposed) return Future<bool>.value(false);
    return _view?._handleBack() ?? Future<bool>.value(false);
  }

  void _attach(_InappifyPaywallViewState view) {
    if (_disposed) return;
    if (_view != null && !identical(_view, view)) {
      throw StateError('A paywall controller can attach to only one view.');
    }
    _view = view;
  }

  void _detach(_InappifyPaywallViewState view) {
    if (identical(_view, view)) _view = null;
  }

  /// Safe to repeat. Calls after disposal do not reach a native view.
  void dispose() {
    _disposed = true;
    _view = null;
  }
}

/// Displays the supplied offering using the Android SDK's canonical renderer.
///
/// Purchase callbacks receive an original package from [offering.packages]. The
/// host continues its existing purchase flow and owns restore and URL actions.
/// Other platforms use the supplied offering's host-owned package list. Android
/// keeps native session ownership for its renderer and native package fallback.
/// Changing offering attribution, locale or asset hosts creates a new view;
/// changing [colorScheme] preserves its current flow.
class InappifyPaywallView extends StatefulWidget {
  const InappifyPaywallView({
    required this.offering,
    required this.onPurchase,
    this.controller,
    this.colorScheme = InappifyPaywallColorScheme.system,
    this.locale,
    this.assetHosts = const <String>{},
    this.onClose,
    this.onRestore,
    this.onOpenUrl,
    this.onError,
    this.onReady,
    this.fallbackBuilder,
    this.errorBuilder,
    super.key,
  });

  final OfferingModel offering;
  final FutureOr<void> Function(PackageModel package) onPurchase;
  final InappifyPaywallController? controller;
  final InappifyPaywallColorScheme colorScheme;
  final String? locale;
  final Set<String> assetHosts;
  final VoidCallback? onClose;
  final FutureOr<void> Function()? onRestore;
  final FutureOr<void> Function(String url)? onOpenUrl;
  final ValueChanged<InappifyPaywallError>? onError;
  final ValueChanged<bool>? onReady;
  final Widget Function(BuildContext context, OfferingModel offering)?
  fallbackBuilder;
  final Widget Function(BuildContext context, InappifyPaywallError error)?
  errorBuilder;

  @override
  State<InappifyPaywallView> createState() => _InappifyPaywallViewState();
}

class _InappifyPaywallViewState extends State<InappifyPaywallView> {
  late InappifyPaywallController _controller;
  late bool _ownsController;
  MethodChannel? _channel;
  int _generation = 0;
  bool _initialized = false;
  bool _portableFallback = false;
  bool _purchasePending = false;
  bool? _lastReady;
  List<Object?>? _configuration;
  String? _effectiveLocale;
  InappifyPaywallError? _fatalError;
  final Set<String> _reportedErrors = <String>{};

  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get _busy => _purchasePending || _controller._loading;
  bool get _disabled => _busy || _controller._disabled || _fatalError != null;
  List<String> get _assetHosts =>
      widget.assetHosts
          .map((host) => host.trim().toLowerCase())
          .where((host) => host.isNotEmpty)
          .toSet()
          .toList()
        ..sort();

  (int?, int?) get _attribution {
    final id = widget.offering.paywall?.id;
    final revision = widget.offering.paywall?.revision;
    return id != null && id > 0 && revision != null && revision > 0
        ? (id, revision)
        : (null, null);
  }

  @override
  void initState() {
    super.initState();
    _attachController();
  }

  void _attachController() {
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? InappifyPaywallController();
    _controller._attach(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refreshConfiguration();
  }

  @override
  void didUpdateWidget(InappifyPaywallView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _controller._detach(this);
      if (_ownsController) _controller.dispose();
      _attachController();
    }
    final changed = _refreshConfiguration();
    if (!changed && oldWidget.colorScheme != widget.colorScheme) {
      unawaited(_setColorScheme());
    }
    unawaited(_syncPurchaseState());
  }

  bool _refreshConfiguration() {
    _effectiveLocale =
        (widget.locale ?? Localizations.maybeLocaleOf(context)?.toLanguageTag())
            ?.trim()
            .replaceAll('_', '-');
    final (id, revision) = _attribution;
    final next = <Object?>[
      widget.offering.identifier,
      id,
      revision,
      _effectiveLocale,
      ..._assetHosts,
    ];
    if (listEquals(_configuration, next)) return false;
    _configuration = next;
    _invalidateChannel();
    _reportedErrors.clear();
    _fatalError = null;
    _portableFallback = !_android;
    if (widget.offering.identifier?.trim().isNotEmpty != true) {
      _fail(
        const InappifyPaywallError(
          code: 'invalidOffering',
          message: 'An offering identifier is required.',
        ),
      );
    } else if (_portableFallback) {
      _notifyError(
        const InappifyPaywallError(
          code: 'unsupportedRenderer',
          message: 'The canonical renderer is unavailable on this platform.',
        ),
      );
      _notifyReady(true);
    }
    return true;
  }

  void _invalidateChannel() {
    _generation++;
    _purchasePending = false;
    _channel?.setMethodCallHandler(null);
    _channel = null;
    _initialized = false;
    _lastReady = null;
  }

  Map<String, Object?> _initializeArguments() {
    final (id, revision) = _attribution;
    return <String, Object?>{
      'offeringIdentifier': widget.offering.identifier,
      if (_effectiveLocale?.isNotEmpty == true) 'locale': _effectiveLocale,
      'colorScheme': widget.colorScheme.name,
      'assetHosts': _assetHosts,
      if (id != null && revision != null) 'paywallId': id,
      if (id != null && revision != null) 'paywallRevision': revision,
    };
  }

  Future<void> _platformCreated(int id, int generation) async {
    if (!mounted ||
        generation != _generation ||
        _fatalError != null ||
        _portableFallback) {
      return;
    }
    final channel = MethodChannel('inappify/paywall/$id');
    _channel = channel;
    channel.setMethodCallHandler(
      (call) => _nativeEvent(call, generation, channel),
    );
    try {
      await channel.invokeMethod<void>('initialize', _initializeArguments());
      if (!_current(generation, channel)) return;
      _initialized = true;
      await _setColorScheme();
      await _syncPurchaseState();
    } on MissingPluginException {
      if (_current(generation, channel)) {
        _fail(
          const InappifyPaywallError(
            code: 'unsupportedRenderer',
            message: 'The native paywall renderer is unavailable.',
          ),
        );
      }
    } on PlatformException catch (error) {
      if (_current(generation, channel)) {
        _fail(
          InappifyPaywallError(
            code: error.code,
            message: error.message ?? 'The paywall could not be initialized.',
          ),
        );
      }
    }
  }

  bool _current(int generation, MethodChannel channel) =>
      mounted && generation == _generation && identical(channel, _channel);

  Future<dynamic> _nativeEvent(
    MethodCall call,
    int generation,
    MethodChannel channel,
  ) async {
    if (!_current(generation, channel)) return null;
    final raw = call.arguments;
    final values = raw is Map ? raw : const <Object?, Object?>{};
    switch (call.method) {
      case 'ready':
        _notifyReady(values['isUsingFallback'] == true);
      case 'purchase':
        await _nativePurchase(values);
      case 'close':
        await _hostAction(widget.onClose);
      case 'restore':
        await _hostAction(widget.onRestore);
      case 'openUrl':
        final url = values['url'];
        if (url is String && url.isNotEmpty && widget.onOpenUrl != null) {
          await _hostAction(() => widget.onOpenUrl!(url));
        }
      case 'error':
        _fail(
          InappifyPaywallError(
            code: values['code'] is String
                ? values['code'] as String
                : 'nativeError',
            message: values['message'] is String
                ? values['message'] as String
                : 'The paywall is unavailable.',
          ),
        );
    }
    return null;
  }

  Future<void> _nativePurchase(Map<dynamic, dynamic> values) async {
    if (_disabled) return;
    final (id, revision) = _attribution;
    if (values['offeringIdentifier'] != widget.offering.identifier ||
        (id != null &&
            (values['paywallId'] != id ||
                values['paywallRevision'] != revision))) {
      _fail(
        const InappifyPaywallError(
          code: 'stalePaywall',
          message: 'The paywall no longer matches this offering.',
        ),
      );
      return;
    }
    final matches =
        widget.offering.packages
            ?.where(
              (package) =>
                  package.identifier?.isNotEmpty == true &&
                  package.identifier == values['packageIdentifier'] &&
                  package.offeringIdentifier == widget.offering.identifier &&
                  package.product?.identifier?.isNotEmpty == true &&
                  package.product?.identifier == values['productIdentifier'],
            )
            .toList(growable: false) ??
        const <PackageModel>[];
    if (matches.length != 1) {
      _fail(
        const InappifyPaywallError(
          code: 'invalidPackage',
          message: 'The selected package is not in this offering.',
        ),
      );
      return;
    }
    await _purchase(matches.single);
  }

  Future<void> _purchase(PackageModel package) async {
    if (_disabled || !mounted) return;
    final generation = _generation;
    final callback = widget.onPurchase;
    _purchasePending = true;
    await _syncPurchaseState();
    try {
      if (!mounted || generation != _generation || _fatalError != null) return;
      await callback(package);
    } catch (_) {
      if (mounted && generation == _generation) {
        _notifyError(
          const InappifyPaywallError(
            code: 'purchaseCallbackFailed',
            message: 'The purchase callback failed.',
          ),
        );
      }
    } finally {
      if (mounted && generation == _generation) {
        _purchasePending = false;
        await _syncPurchaseState();
      }
    }
  }

  Future<void> _hostAction(FutureOr<void> Function()? action) async {
    if (action == null || _fatalError != null) return;
    try {
      await action();
    } catch (_) {
      _notifyError(
        const InappifyPaywallError(
          code: 'actionCallbackFailed',
          message: 'The paywall action callback failed.',
        ),
      );
    }
  }

  Future<void> _syncPurchaseState() async {
    if (!mounted) return;
    setState(() {});
    await _control('setPurchaseState', <String, Object?>{
      'loading': _busy,
      'disabled': _controller._disabled,
    });
  }

  Future<void> _setColorScheme() => _control(
    'setColorScheme',
    <String, Object?>{'colorScheme': widget.colorScheme.name},
  );

  Future<bool> _handleBack() async {
    if (!mounted || _fatalError != null) return false;
    if (_portableFallback) {
      await _hostAction(widget.onClose);
      return true;
    }
    final channel = _channel;
    if (channel == null || !_initialized) return false;
    try {
      return await channel.invokeMethod<bool>('handleBack') ?? false;
    } on PlatformException catch (error) {
      _fail(
        InappifyPaywallError(
          code: error.code,
          message: error.message ?? 'The paywall is unavailable.',
        ),
      );
    } on MissingPluginException {
      _fail(
        const InappifyPaywallError(
          code: 'unsupportedRenderer',
          message: 'The native renderer is unavailable.',
        ),
      );
    }
    return false;
  }

  Future<void> _control(String method, Map<String, Object?> arguments) async {
    final channel = _channel;
    final generation = _generation;
    if (!mounted || channel == null || !_initialized || _fatalError != null) {
      return;
    }
    try {
      await channel.invokeMethod<void>(method, arguments);
    } on PlatformException catch (error) {
      if (_current(generation, channel)) {
        _fail(
          InappifyPaywallError(
            code: error.code,
            message: error.message ?? 'The paywall is unavailable.',
          ),
        );
      }
    } on MissingPluginException {
      if (_current(generation, channel)) {
        _fail(
          const InappifyPaywallError(
            code: 'unsupportedRenderer',
            message: 'The native renderer is unavailable.',
          ),
        );
      }
    }
  }

  void _fail(InappifyPaywallError error) {
    if (!mounted) return;
    if (error.code == 'rendererFallback') {
      _notifyError(error);
      return;
    }
    _invalidateChannel();
    setState(() {
      _portableFallback = false;
      _fatalError = error;
    });
    _notifyError(error);
  }

  void _notifyError(InappifyPaywallError error) {
    if (!_reportedErrors.add('${error.code}\u0000${error.message}')) return;
    final generation = _generation;
    scheduleMicrotask(() {
      if (mounted && generation == _generation) widget.onError?.call(error);
    });
  }

  void _notifyReady(bool fallback) {
    if (_lastReady == fallback) return;
    _lastReady = fallback;
    final generation = _generation;
    scheduleMicrotask(() {
      if (mounted && generation == _generation) widget.onReady?.call(fallback);
    });
  }

  @override
  void dispose() {
    _invalidateChannel();
    _controller._detach(this);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final error = _fatalError;
    if (error != null) {
      return widget.errorBuilder?.call(context, error) ??
          Center(
            child: Text(
              Localizations.maybeLocaleOf(context)?.languageCode == 'fa'
                  ? 'نمایش پیشنهادها در دسترس نیست.'
                  : 'Paywall unavailable.',
            ),
          );
    }
    if (_portableFallback) {
      return widget.fallbackBuilder?.call(context, widget.offering) ??
          _packageList(context);
    }
    final generation = _generation;
    return AndroidView(
      key: ValueKey<int>(generation),
      viewType: 'inappify/paywall',
      layoutDirection: Directionality.of(context),
      creationParams: const <String, Object?>{},
      creationParamsCodec: const StandardMessageCodec(),
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new),
      },
      onPlatformViewCreated: (id) {
        unawaited(_platformCreated(id, generation));
      },
    );
  }

  Widget _packageList(BuildContext context) {
    final packages =
        widget.offering.packages
            ?.where(
              (package) =>
                  package.identifier?.isNotEmpty == true &&
                  package.product?.identifier?.isNotEmpty == true,
            )
            .toList(growable: false) ??
        const <PackageModel>[];
    if (packages.isEmpty) {
      return Center(
        child: Text(
          Localizations.maybeLocaleOf(context)?.languageCode == 'fa'
              ? 'طرحی در دسترس نیست.'
              : 'No plans available.',
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        for (final package in packages)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ElevatedButton(
              onPressed: _disabled
                  ? null
                  : () {
                      unawaited(_purchase(package));
                    },
              child: Text(
                package.product?.name ?? package.name ?? package.identifier!,
              ),
            ),
          ),
      ],
    );
  }
}
