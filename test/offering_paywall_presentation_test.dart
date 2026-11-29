import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inappify_sdk/models/offering_model.dart';
import 'package:inappify_sdk/models/paywall.dart';
import 'package:inappify_sdk/ui/inappify_paywall_view.dart';
import 'package:inappify_sdk/ui/paywall_modal.dart';

void main() {
  void testPresentation(String name, WidgetTesterCallback body) {
    testWidgets(name, (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await body(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  Future<BuildContext> host(WidgetTester tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const Scaffold(body: Text('Host'));
          },
        ),
      ),
    );
    return context;
  }

  OfferingModel canonical() => OfferingModel.fromJson({
    'identifier': 'premium',
    'packages': [
      {
        'identifier': 'annual',
        'name': 'Annual',
        'product': {'identifier': 'product-year'},
      },
    ],
    'paywall': {
      'id': 7,
      'revision': 12,
      'schema_version': 3,
      'minimum_renderer_version': 3,
      'initial_step_id': 'main',
      'steps': [
        {
          'id': 'main',
          'layers': [
            {
              'id': 'screen',
              'type': 'screen',
              'parent_id': null,
              'settings': {},
            },
          ],
        },
      ],
    },
  });

  testPresentation(
    'canonical convenience presentation uses the bridge widget and preserves the supplied offering',
    (tester) async {
      final context = await host(tester);
      final offering = canonical();
      expect(offering.showPaywall(context, onPurchase: (_) {}), isTrue);
      await tester.pumpAndSettle();
      final view = tester.widget<InappifyPaywallView>(
        find.byType(InappifyPaywallView),
      );
      expect(identical(view.offering, offering), isTrue);
      expect(find.byType(PaywallModal), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(InappifyPaywallView), findsNothing);
    },
  );

  testPresentation(
    'canonical presentation cannot silently start purchases without a host callback',
    (tester) async {
      final context = await host(tester);
      expect(canonical().showPaywall(context), isFalse);
      expect(OfferingModel(identifier: 'none').showPaywall(context), isFalse);
      await tester.pumpAndSettle();
      expect(find.byType(InappifyPaywallView), findsNothing);
      expect(find.byType(PaywallModal), findsNothing);
    },
  );

  testPresentation(
    'legacy documents keep their existing modal and custom font option',
    (tester) async {
      final context = await host(tester);
      final offering = OfferingModel(
        identifier: 'legacy',
        paywall: Paywall(id: 3, assets: [], localizations: [], elements: []),
      );
      expect(offering.showPaywall(context, fontFamily: 'HostFont'), isTrue);
      await tester.pumpAndSettle();
      expect(
        tester.widget<PaywallModal>(find.byType(PaywallModal)).fontFamily,
        'HostFont',
      );
      expect(find.byType(InappifyPaywallView), findsNothing);
    },
  );
}
