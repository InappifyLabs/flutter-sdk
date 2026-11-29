import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inappify_sdk/models/offering_model.dart';
import 'package:inappify_sdk/models/package_model.dart';
import 'package:inappify_sdk/models/paywall.dart';
import 'package:inappify_sdk/models/store_product_model.dart';
import 'package:inappify_sdk/ui/inappify_paywall_view.dart';

OfferingModel offering({int revision = 1, String product = 'annual-product'}) =>
    OfferingModel(
      identifier: 'main',
      packages: <PackageModel>[
        PackageModel(
          identifier: 'annual',
          name: 'Annual',
          product: StoreProductModel(identifier: product, name: 'Annual plan'),
        ),
      ],
      paywall: Paywall.fromJson(<String, dynamic>{
        'id': 12,
        'revision': revision,
        'schema_version': 3,
      }),
    );

class NativeHarness {
  NativeHarness(this.tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async {
        platformCalls.add(call);
        final arguments = call.arguments is Map
            ? call.arguments as Map
            : const <Object?, Object?>{};
        if (call.method == 'create') {
          final id = arguments['id'] as int;
          ids.add(id);
          final channel = MethodChannel('inappify/paywall/$id');
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            (method) async {
              calls.putIfAbsent(id, () => <MethodCall>[]).add(method);
              await onControl?.call(id, method);
              if (method.method == 'initialize') {
                final error = initializeError;
                if (error != null) throw error;
                await event(id, 'ready', <String, Object?>{
                  'isUsingFallback': isUsingFallback,
                });
              }
              return method.method == 'handleBack' ? true : null;
            },
          );
          return id + 100;
        }
        if (call.method == 'resize') {
          return <String, Object?>{
            'width': arguments['width'],
            'height': arguments['height'],
          };
        }
        return null;
      },
    );
  }

  final WidgetTester tester;
  final List<int> ids = <int>[];
  final Map<int, List<MethodCall>> calls = <int, List<MethodCall>>{};
  final List<MethodCall> platformCalls = <MethodCall>[];
  PlatformException? initializeError;
  bool isUsingFallback = false;
  FutureOr<void> Function(int id, MethodCall call)? onControl;

  List<MethodCall> methods(int id, String name) =>
      (calls[id] ?? const <MethodCall>[])
          .where((call) => call.method == name)
          .toList();

  Future<Object?> event(
    int id,
    String name, [
    Map<String, Object?>? arguments,
  ]) {
    final completed = Completer<Object?>();
    const codec = StandardMethodCodec();
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'inappify/paywall/$id',
      codec.encodeMethodCall(MethodCall(name, arguments)),
      (response) {
        try {
          completed.complete(
            response == null ? null : codec.decodeEnvelope(response),
          );
        } catch (error, stack) {
          completed.completeError(error, stack);
        }
      },
    );
    return completed.future;
  }

  Map<String, Object?> purchase({
    int revision = 1,
    String product = 'annual-product',
  }) => <String, Object?>{
    'offeringIdentifier': 'main',
    'packageIdentifier': 'annual',
    'productIdentifier': product,
    'paywallId': 12,
    'paywallRevision': revision,
  };

  void dispose() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      null,
    );
    for (final id in ids) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel('inappify/paywall/$id'),
        null,
      );
    }
  }
}

Future<void> mount(WidgetTester tester, InappifyPaywallView view) async {
  await tester.pumpWidget(
    MaterialApp(home: SizedBox(width: 390, height: 700, child: view)),
  );
  await tester.pump();
  await tester.pump();
}

void paywallTest(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    final previous = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = previous;
    }
  });
}

void main() {
  paywallTest(
    'native paywall gestures win the arena against an enclosing vertical drag handler',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      var parentDragUpdates = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: GestureDetector(
            onVerticalDragUpdate: (_) {
              parentDragUpdates++;
            },
            child: SizedBox(
              width: 390,
              height: 700,
              child: InappifyPaywallView(
                offering: offering(),
                onPurchase: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(native.ids, hasLength(1));
      await tester.drag(find.byType(AndroidView), const Offset(0, -220));
      await tester.pump();
      expect(parentDragUpdates, 0);
      expect(
        native.platformCalls.where((call) => call.method == 'touch'),
        isNotEmpty,
      );
      // Control: Flutter's default empty recognizer set lets the same parent
      // steal this drag, demonstrating that the arena assertion is effective.
      await tester.pumpWidget(
        MaterialApp(
          home: GestureDetector(
            onVerticalDragUpdate: (_) {
              parentDragUpdates++;
            },
            child: const SizedBox(
              width: 390,
              height: 700,
              child: AndroidView(
                viewType: 'inappify/paywall',
                layoutDirection: TextDirection.ltr,
                creationParams: <String, Object?>{},
                creationParamsCodec: StandardMessageCodec(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.drag(find.byType(AndroidView), const Offset(0, -220));
      await tester.pump();
      expect(parentDragUpdates, greaterThan(0));
    },
  );

  paywallTest(
    'native initialization installs event handling first and sends only identity and display preferences',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      final ready = <bool>[];
      final selected = <PackageModel>[];
      final value = offering();
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          locale: 'fa_IR',
          assetHosts: const <String>{'CDN.EXAMPLE'},
          onPurchase: selected.add,
          onReady: ready.add,
        ),
      );
      final id = native.ids.single;
      expect(ready, <bool>[false]);
      expect(
        native.methods(id, 'initialize').single.arguments,
        <String, Object?>{
          'offeringIdentifier': 'main',
          'locale': 'fa-IR',
          'colorScheme': 'system',
          'assetHosts': <String>['cdn.example'],
          'paywallId': 12,
          'paywallRevision': 1,
        },
      );
      await native.event(id, 'purchase', native.purchase());
      expect(selected.single, same(value.packages!.single));
      expect(
        native.methods(id, 'setPurchaseState').last.arguments,
        <String, Object?>{'loading': false, 'disabled': false},
      );
      expect(tester.takeException(), isNull);
    },
  );

  paywallTest(
    'changing color scheme updates the same native view while locale changes recreate it and ignore old events',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      final value = offering();
      final selected = <PackageModel>[];
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          onPurchase: selected.add,
          locale: 'en',
        ),
      );
      final first = native.ids.single;
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          onPurchase: selected.add,
          locale: 'en',
          colorScheme: InappifyPaywallColorScheme.dark,
        ),
      );
      expect(native.ids, <int>[first]);
      expect(native.methods(first, 'initialize'), hasLength(1));
      expect(
        native.methods(first, 'setColorScheme').last.arguments,
        <String, Object?>{'colorScheme': 'dark'},
      );
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          onPurchase: selected.add,
          locale: 'fa',
          colorScheme: InappifyPaywallColorScheme.dark,
        ),
      );
      expect(native.ids, hasLength(2));
      await native.event(first, 'purchase', native.purchase());
      expect(selected, isEmpty);
      await native.event(native.ids.last, 'purchase', native.purchase());
      expect(selected.single, same(value.packages!.single));
    },
  );

  paywallTest(
    'duplicate purchase callbacks are locked and callback completion preserves host-owned disabled state',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      final controller = InappifyPaywallController();
      final pending = Completer<void>();
      var purchases = 0;
      await mount(
        tester,
        InappifyPaywallView(
          offering: offering(),
          controller: controller,
          onPurchase: (_) async {
            purchases++;
            await controller.setPurchaseState(loading: false, disabled: true);
            await pending.future;
          },
        ),
      );
      final id = native.ids.single;
      final first = native.event(id, 'purchase', native.purchase());
      await tester.pump();
      await native.event(id, 'purchase', native.purchase());
      expect(purchases, 1);
      pending.complete();
      await first;
      expect(
        native.methods(id, 'setPurchaseState').last.arguments,
        <String, Object?>{'loading': false, 'disabled': true},
      );
      await controller.setPurchaseState(loading: false);
      expect(await controller.handleBack(), true);
      expect(native.methods(id, 'handleBack'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
      final count = native.calls[id]!.length;
      await controller.setPurchaseState(loading: true);
      expect(await controller.handleBack(), false);
      controller.dispose();
      controller.dispose();
      expect(native.calls[id], hasLength(count));
    },
  );

  for (final field in <String>[
    'offeringIdentifier',
    'productIdentifier',
    'packageIdentifier',
    'paywallId',
    'paywallRevision',
  ]) {
    paywallTest(
      'purchase events with a mismatched $field never reach the purchase callback',
      (tester) async {
        final native = NativeHarness(tester);
        addTearDown(native.dispose);
        var purchases = 0;
        final errors = <InappifyPaywallError>[];
        await mount(
          tester,
          InappifyPaywallView(
            offering: offering(),
            onPurchase: (_) {
              purchases++;
            },
            onError: errors.add,
          ),
        );
        final event = native.purchase()
          ..[field] = field.startsWith('paywall') ? 99 : 'foreign';
        await native.event(native.ids.single, 'purchase', event);
        await tester.pump();
        expect(purchases, 0);
        expect(errors, hasLength(1));
        expect(find.byType(AndroidView), findsNothing);
        expect(find.byType(ElevatedButton), findsNothing);
      },
    );
  }

  paywallTest(
    'legacy offerings accept native-owned attribution without reconstructing the original Dart package',
    (tester) async {
      final native = NativeHarness(tester)..isUsingFallback = true;
      addTearDown(native.dispose);
      final value = OfferingModel(
        identifier: 'main',
        paywall: Paywall(id: 7),
        packages: <PackageModel>[
          PackageModel(
            identifier: 'annual',
            product: StoreProductModel(
              identifier: 'annual-product',
              name: 'Annual plan',
            ),
          ),
        ],
      );
      final selected = <PackageModel>[];
      final errors = <InappifyPaywallError>[];
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          onPurchase: selected.add,
          onError: errors.add,
        ),
      );
      final id = native.ids.single;
      final initialize =
          native.methods(id, 'initialize').single.arguments as Map;
      expect(initialize.containsKey('paywallId'), false);
      expect(initialize.containsKey('paywallRevision'), false);
      await native.event(
        id,
        'purchase',
        native.purchase(revision: 12)..['paywallId'] = 7,
      );
      expect(selected.single, same(value.packages!.single));
      expect(errors, isEmpty);
    },
  );

  paywallTest(
    'session invalidation is nonactionable and never offers the old package list',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      final errors = <InappifyPaywallError>[];
      var purchases = 0;
      await mount(
        tester,
        InappifyPaywallView(
          offering: offering(),
          onPurchase: (_) {
            purchases++;
          },
          onError: errors.add,
        ),
      );
      final id = native.ids.single;
      await native.event(id, 'error', <String, Object?>{
        'code': 'identityChanged',
        'message': 'The identity changed.',
      });
      await tester.pump();
      expect(errors.single.code, 'identityChanged');
      expect(find.text('Paywall unavailable.'), findsOneWidget);
      expect(find.byType(ElevatedButton), findsNothing);
      await native.event(id, 'purchase', native.purchase());
      expect(purchases, 0);
    },
  );

  paywallTest(
    'rendererFallback keeps the usable native fallback and delivers readiness updates',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      final errors = <InappifyPaywallError>[];
      final ready = <bool>[];
      final selected = <PackageModel>[];
      final value = offering();
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          onPurchase: selected.add,
          onReady: ready.add,
          onError: errors.add,
        ),
      );
      final id = native.ids.single;
      await native.event(id, 'error', <String, Object?>{
        'code': 'rendererFallback',
        'message': 'Using native packages.',
      });
      await native.event(id, 'ready', <String, Object?>{
        'isUsingFallback': true,
      });
      await tester.pump();
      expect(find.byType(AndroidView), findsOneWidget);
      expect(native.ids, <int>[id]);
      expect(ready, <bool>[false, true]);
      expect(errors.single.code, 'rendererFallback');
      await native.event(id, 'purchase', native.purchase());
      expect(selected.single, same(value.packages!.single));
    },
  );

  paywallTest(
    'an Android SDK with neither renderer nor native fallback stays nonactionable',
    (tester) async {
      final native = NativeHarness(tester)
        ..initializeError = PlatformException(code: 'unsupportedRenderer');
      addTearDown(native.dispose);
      final errors = <InappifyPaywallError>[];
      final value = offering();
      final selected = <PackageModel>[];
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          onPurchase: selected.add,
          onError: errors.add,
        ),
      );
      expect(find.byType(AndroidView), findsNothing);
      expect(find.text('Paywall unavailable.'), findsOneWidget);
      expect(find.byType(ElevatedButton), findsNothing);
      await native.event(native.ids.single, 'purchase', native.purchase());
      await tester.pump();
      expect(selected, isEmpty);
      expect(errors.single.code, 'unsupportedRenderer');
    },
  );

  paywallTest(
    'unsupported platforms use original package objects without opening a platform channel',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final value = offering();
      final selected = <PackageModel>[];
      final errors = <InappifyPaywallError>[];
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          onPurchase: selected.add,
          onError: errors.add,
        ),
      );
      await tester.tap(find.byType(ElevatedButton));
      await tester.pump();
      expect(selected.single, same(value.packages!.single));
      expect(find.byType(AndroidView), findsNothing);
      expect(errors.single.code, 'unsupportedRenderer');
    },
  );

  paywallTest(
    'a completed callback from an old view cannot unlock a new view purchase',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      final oldPurchase = Completer<void>();
      final newPurchase = Completer<void>();
      var purchases = 0;
      Future<void> buy(PackageModel _) async {
        purchases++;
        await (purchases == 1 ? oldPurchase.future : newPurchase.future);
      }

      await mount(
        tester,
        InappifyPaywallView(
          offering: offering(),
          locale: 'en',
          onPurchase: buy,
        ),
      );
      final first = native.event(
        native.ids.single,
        'purchase',
        native.purchase(),
      );
      await tester.pump();
      expect(purchases, 1);
      await mount(
        tester,
        InappifyPaywallView(
          offering: offering(revision: 2),
          locale: 'en',
          onPurchase: buy,
        ),
      );
      final id = native.ids.last;
      final second = native.event(id, 'purchase', native.purchase(revision: 2));
      await tester.pump();
      expect(purchases, 2);
      final count = native.calls[id]!.length;
      oldPurchase.complete();
      await first;
      await tester.pump();
      expect(native.calls[id], hasLength(count));
      expect(
        native.methods(id, 'setPurchaseState').last.arguments,
        <String, Object?>{'loading': true, 'disabled': false},
      );
      await native.event(id, 'purchase', native.purchase(revision: 2));
      expect(purchases, 2);
      newPurchase.complete();
      await second;
      expect(
        native.methods(id, 'setPurchaseState').last.arguments,
        <String, Object?>{'loading': false, 'disabled': false},
      );
    },
  );

  paywallTest(
    'close, restore and URL events call host actions without starting a purchase',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      final actions = <String>[];
      var purchases = 0;
      await mount(
        tester,
        InappifyPaywallView(
          offering: offering(),
          onPurchase: (_) {
            purchases++;
          },
          onClose: () => actions.add('close'),
          onRestore: () async {
            actions.add('restore');
          },
          onOpenUrl: (url) async {
            actions.add(url);
          },
        ),
      );
      final id = native.ids.single;
      await native.event(id, 'close');
      await native.event(id, 'restore');
      await native.event(id, 'openUrl', <String, Object?>{
        'url': 'https://example.com/terms',
      });
      expect(actions, <String>[
        'close',
        'restore',
        'https://example.com/terms',
      ]);
      expect(purchases, 0);
    },
  );

  paywallTest(
    'native fallback readiness retains the owner guard and rejects purchases after identity change',
    (tester) async {
      final native = NativeHarness(tester)..isUsingFallback = true;
      addTearDown(native.dispose);
      final ready = <bool>[];
      final errors = <InappifyPaywallError>[];
      var purchases = 0;
      await mount(
        tester,
        InappifyPaywallView(
          offering: offering(),
          onPurchase: (_) {
            purchases++;
          },
          onReady: ready.add,
          onError: errors.add,
        ),
      );
      final id = native.ids.single;
      expect(ready, <bool>[true]);
      expect(find.byType(AndroidView), findsOneWidget);
      expect(find.byType(ElevatedButton), findsNothing);
      await native.event(id, 'error', <String, Object?>{
        'code': 'identityChanged',
        'message': 'The native session changed.',
      });
      await tester.pump();
      expect(errors.single.code, 'identityChanged');
      expect(find.byType(AndroidView), findsNothing);
      expect(find.byType(ElevatedButton), findsNothing);
      await native.event(id, 'purchase', native.purchase());
      expect(purchases, 0);
    },
  );

  paywallTest('an initialization ownership failure remains nonactionable', (
    tester,
  ) async {
    final native = NativeHarness(tester)
      ..initializeError = PlatformException(code: 'notConfigured');
    addTearDown(native.dispose);
    final errors = <InappifyPaywallError>[];
    await mount(
      tester,
      InappifyPaywallView(
        offering: offering(),
        onPurchase: (_) => fail('No purchase is authorized.'),
        onError: errors.add,
      ),
    );
    expect(errors.single.code, 'notConfigured');
    expect(find.byType(AndroidView), findsNothing);
    expect(find.byType(ElevatedButton), findsNothing);
  });

  paywallTest(
    'identity invalidation while setting busy state prevents a not-yet-started callback',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      final errors = <InappifyPaywallError>[];
      var purchases = 0;
      await mount(
        tester,
        InappifyPaywallView(
          offering: offering(),
          onPurchase: (_) {
            purchases++;
          },
          onError: errors.add,
        ),
      );
      final id = native.ids.single;
      native.onControl = (id, call) async {
        if (call.method == 'setPurchaseState' &&
            (call.arguments as Map)['loading'] == true) {
          native.onControl = null;
          await native.event(id, 'error', <String, Object?>{
            'code': 'identityChanged',
            'message': 'Identity changed.',
          });
        }
      };
      await native.event(id, 'purchase', native.purchase());
      await tester.pump();
      expect(purchases, 0);
      expect(errors.single.code, 'identityChanged');
      expect(find.byType(ElevatedButton), findsNothing);
    },
  );

  paywallTest(
    'replacing a controller detaches the old host state without clearing new host-disabled state',
    (tester) async {
      final native = NativeHarness(tester);
      addTearDown(native.dispose);
      final oldController = InappifyPaywallController();
      final newController = InappifyPaywallController();
      final pending = Completer<void>();
      final value = offering();
      Future<void> buy(PackageModel _) => pending.future;
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          controller: oldController,
          onPurchase: buy,
        ),
      );
      final id = native.ids.single;
      final purchase = native.event(id, 'purchase', native.purchase());
      await tester.pump();
      await newController.setPurchaseState(loading: false, disabled: true);
      await mount(
        tester,
        InappifyPaywallView(
          offering: value,
          controller: newController,
          onPurchase: buy,
        ),
      );
      expect(native.ids, <int>[id]);
      final count = native.calls[id]!.length;
      await oldController.setPurchaseState(loading: false);
      expect(native.calls[id], hasLength(count));
      pending.complete();
      await purchase;
      expect(
        native.methods(id, 'setPurchaseState').last.arguments,
        <String, Object?>{'loading': false, 'disabled': true},
      );
    },
  );
}
