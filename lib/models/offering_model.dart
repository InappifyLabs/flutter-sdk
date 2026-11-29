import 'dart:async';

import 'package:inappify_sdk/src/logging/sdk_logger.dart';
import 'package:inappify_sdk/models/package_model.dart';
import 'package:inappify_sdk/models/paywall.dart';
import 'package:inappify_sdk/ui/paywall_modal.dart';
import 'package:inappify_sdk/ui/inappify_paywall_view.dart';
import 'package:flutter/material.dart';
import 'package:json_annotation/json_annotation.dart';

part 'offering_model.g.dart';

@JsonSerializable()
class OfferingModel {
  OfferingModel({
    this.identifier,
    this.isDefault,
    this.serverDescription,
    this.trialDays,
    this.metadata,
    List<PackageModel>? packages,
    this.paywall,
  }) : packages = packages
           ?.map((item) => item.withOfferingIdentifier(identifier))
           .toList(growable: false);

  final String? identifier;
  final bool? isDefault;
  final String? serverDescription;
  final int? trialDays;
  final dynamic metadata;
  final List<PackageModel>? packages;
  final Paywall? paywall;

  /// Shows the paywall modal for this offering
  ///
  /// This method will display the paywall UI if a paywall is available for this offering.
  /// Canonical documents use the Android bridge and require an explicit purchase
  /// callback. [fontFamily] remains a legacy Dart-renderer option; canonical fonts
  /// are authored in the paywall document. Returns false when no paywall or
  /// required canonical purchase callback is available.
  bool showPaywall(
    BuildContext context, {
    String? fontFamily,
    FutureOr<void> Function(PackageModel package)? onPurchase,
    InappifyPaywallController? controller,
    InappifyPaywallColorScheme colorScheme = InappifyPaywallColorScheme.system,
    String? locale,
    Set<String> assetHosts = const <String>{},
    VoidCallback? onClose,
    FutureOr<void> Function()? onRestore,
    FutureOr<void> Function(String url)? onOpenUrl,
    ValueChanged<InappifyPaywallError>? onError,
  }) {
    if (paywall == null) {
      SdkLogger.debug('No paywall available for this offering');
      return false;
    }

    if (paywall!.isCanonical) {
      if (onPurchase == null) {
        SdkLogger.debug(
          'A purchase callback is required to present a canonical paywall.',
        );
        return false;
      }
      final nativeController = controller ?? InappifyPaywallController();
      var closing = false;
      void closeSheet(BuildContext sheetContext) {
        if (closing) return;
        closing = true;
        if (sheetContext.mounted) Navigator.of(sheetContext).pop();
        onClose?.call();
      }

      final closed = showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) => SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height,
          child: PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, result) async {
              if (didPop) return;
              final handled = await nativeController.handleBack();
              if (!handled && sheetContext.mounted) {
                closeSheet(sheetContext);
              }
            },
            child: SafeArea(
              top: false,
              child: InappifyPaywallView(
                offering: this,
                controller: nativeController,
                onPurchase: onPurchase,
                colorScheme: colorScheme,
                locale: locale,
                assetHosts: assetHosts,
                onClose: () => closeSheet(sheetContext),
                onRestore: onRestore,
                onOpenUrl: onOpenUrl,
                onError: onError,
              ),
            ),
          ),
        ),
      );
      if (controller == null) {
        unawaited(closed.whenComplete(nativeController.dispose));
      }
      return true;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        return PaywallModal(paywall: paywall!, fontFamily: fontFamily);
      },
    );

    return true;
  }

  factory OfferingModel.fromJson(Map<String, dynamic> json) =>
      _$OfferingModelFromJson(json);
  Map<String, dynamic> toJson() => _$OfferingModelToJson(this);
}

extension OfferingModelListExtension on List<OfferingModel> {
  OfferingModel? get current {
    return firstWhere((offering) => offering.isDefault ?? false);
  }
}
