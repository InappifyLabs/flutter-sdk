# Offerings, placements and targeting

Android uses the server selection through Kotlin. The public API is:

```dart
final offerings = await InappifySdk.getOfferings();
final current = await InappifySdk.getCurrentOffering();
final home = await InappifySdk.getCurrentOffering(placementIdentifier: 'home');
final special = await InappifySdk.getOffering('special_offer');
```

Selection follows placement, current Offering, then default Offering. Missing
selections return null. `offerings.current`, `offerings.getOffering(id)` and
`offerings.getCurrentOfferingForPlacement(id)` select from the returned collection.
The default Offering is the project fallback; current may differ due to server
experiments or targeting. Android does not evaluate server rules in Dart.

Update attributes and request a fresh selection when needed:

```dart
await InappifySdk.setAttributes({'family': 'yes'});
final refreshed = await InappifySdk.syncAttributesAndOfferingsIfNeeded();
final selected = await InappifySdk.getCurrentOffering(placementIdentifier: 'home');
```

Android flushes its durable attribute queue, then fetches fresh offerings. Native
quota: five admitted calls per rolling minute, including failed admitted calls.
Excess calls return current-customer cache or a RATE_LIMITED_NO_CACHE failure.
This quota does not limit normal reads or automatic refresh. Automatic Offering
refresh occurs on foreground reads/transitions when missing or five minutes old,
with a thirty-second failure backoff. Do not pre-warm with getOfferings in Android
Application.onCreate; configure handles SDK prefetch.

There is no public manual targeting context or forceRefresh parameter. Country
and host version are collected by Android; the server resolves targeting.

Web keeps its existing JavaScript selection contract. Model evaluation helpers
do not switch Android into local rule evaluation. Native store purchases remain
independent of the presentation UI.

## Managed paywall presentation

After configuring the SDK, use `InappifyUI` to select an offering, display its
paywall and handle purchase and restore actions. No purchase callback is required.
Presentation alone does not start a payment.

```dart
import 'package:inappify_sdk/inappify_sdk.dart';

// Current server-selected offering.
final result = await InappifyUI.presentPaywall(
  context,
  displayCloseButton: true,
  colorScheme: InappifyPaywallColorScheme.system,
  assetHosts: const {'api.inappify.com'},
);
```

To read fresh CustomerInfo and skip presentation when premium is active:

```dart
final conditionalResult = await InappifyUI.presentPaywallIfNeeded(
  context,
  'premium',
  displayCloseButton: true,
);
```

Supply `offering: offering` to use an original offering returned by the SDK.
Alternatively, supply `placementIdentifier: 'home'` to use server targeting.
Do not pass both. The conditional method returns `error` if its fresh access
check fails; it does not assume the customer has lost access.

Both methods also accept `locale`, `assetHosts`, `colorScheme` and
`useRootNavigator` (default true). `displayCloseButton` defaults to false; when
true it adds a Flutter close button. Authored close buttons and Back remain
available, including navigation within the paywall's steps. Closing is blocked
while a managed purchase or restore action is busy.
Package-list fallbacks always include a close control, even when
`displayCloseButton` is false, because they have no authored navigation controls.
Mobile fallbacks also include restore; store restoration is unavailable on Web.

Android displays the canonical Kotlin renderer when available, or the published
Kotlin SDK's native package list. iOS and Web display a Flutter package list.
The managed flow uses the existing SDK session and original selected package;
it does not create another client or change transaction and recovery behavior.

### Outcomes and recovery

| Result | Meaning |
| --- | --- |
| `notPresented` | The required entitlement is active, or the calling screen is no longer available. |
| `cancelled` | The customer closed the paywall without completing a purchase or restore. A cancelled store dialog invokes `onPurchaseCancelled` and leaves the paywall open. |
| `error` | Presentation or an SDK operation failed. Inspect the typed failure; an uncertain payment is not proven unpaid. |
| `purchased` | The SDK returned a completed purchase workflow. Check current entitlements before unlocking access. |
| `restored` | Restoration reported at least one restored or already-processed purchase, with no failed items. Check current entitlements before unlocking access. |
| `pending` | Checkout, store verification, delivery or consumption still requires authoritative completion. |

An empty restore result keeps the paywall open. Partial restoration reports its
counts through `onRestoreCompleted`, reports a failure through `onRestoreError`,
and keeps the paywall open. A restore operation does not grant consumable
inventory in the host application.

For Direct payment, the managed flow validates and opens the returned HTTPS URL,
then returns `pending`. Mobile URL validation also uses the native SDK's payment
host allowlist. Web's purchase adapter requests `redirect: false`, so this managed
opening is the single navigation action. `onOpenUrl` overrides the default
opening for payment and authored external links.

`onPurchasePending` is an optional observer receiving the complete
`InappifySdkResult<PurchaseResult>` **before** URL opening. Retain its checkout ID,
attempt key and original context when your recovery flow needs them. Do not
launch the URL again from this observer. If URL opening fails, the flow reports
`onError` and still returns `pending`; an existing checkout is not cancelled by
a browser error.

The optional observers are `onPurchaseStarted`, `onPurchaseCompleted`,
`onPurchaseCancelled`, `onPurchaseError`, `onPurchasePending`,
`onRestoreCompleted`, `onRestoreError`, `onError` and `onReady`. They are not
required to perform the purchase. Preserve failure details and the original
idempotency key when a network/timeout failure may have committed. Do not retry
with a new key merely because the result is `error` or the browser returned.
Use [purchase history and recovery](STORES_AND_RECOVERY.md) on Android, and the
[Web checkout-return flow](WEB.md) for Web. Do not add a second recovery loop.

Read access independently of the presentation outcome:

```dart
final customer = await InappifySdk.getCustomerInfoResult(
  fetchPolicy: InappifyCacheFetchPolicy.fetchCurrent,
);
final hasPremium = customer.isSuccess &&
    customer.data?.entitlements.active.containsKey('premium') == true;
```

A failed fresh read does not prove access was revoked. Keep your application's
existing session and access policy; the presentation enum is not authorization.

The API names and five familiar presentation outcomes follow
[RevenueCat's display-paywalls API pattern](https://www.revenuecat.com/docs/tools/paywalls/displaying-paywalls),
also documented in its [Flutter UI facade](https://github.com/RevenueCat/purchases-flutter/blob/main/purchases_ui_flutter/lib/purchases_ui_flutter.dart)
and [result enum](https://github.com/RevenueCat/purchases-flutter/blob/main/purchases_ui_flutter/lib/paywall_result.dart).
Inappify adds `pending` for its own payment and fulfillment contracts.

## Canonical paywall display

Use this lower-level widget when the host application needs to own purchase,
restore and link handling itself. For the managed default, use `InappifyUI` above.

`InappifyPaywallView` embeds the Kotlin SDK's existing Android paywall view through
a Flutter PlatformView. It uses the same bundled renderer as Kotlin, including
the authored steps, Selected states, RTL/LTR, images, uploaded fonts and Dark
colors. No second renderer or second SDK session is created.

```dart
final controller = InappifyPaywallController();

// Obtain this offering through the already-configured SDK first.
InappifyPaywallView(
  offering: offering,
  controller: controller,
  locale: 'fa',
  colorScheme: InappifyPaywallColorScheme.system,
  assetHosts: const {'api.inappify.com'},
  onPurchase: (package) => purchaseSelectedPackage(package),
  onRestore: () => restoreFromUserAction(),
  onOpenUrl: (url) => openAuthoredLink(url),
  onClose: () => closePaywallScreen(),
  onError: (error) => showPaywallDiagnostic(error.code),
)
```

Place the widget in a bounded area, for example an `Expanded` or full-screen
`SizedBox`. Gestures inside it belong to the native paywall, so an outer modal
or Flutter scroll view does not steal its scrolling and carousel swipes.
The callbacks above are the host's existing purchase, restore,
navigation and diagnostic handlers. Rendering never configures a client, fetches
another offering, starts a payment, opens a link or grants access automatically.
`onPurchase` receives the exact `PackageModel` object from the supplied offering;
continue through `InappifySdk.purchaseResult` and the application's existing
idempotency/recovery policy. When supplying paywall attribution to purchase,
include positive `offering.paywall.id` and `revision` together or omit both.

`controller.setPurchaseState(loading: true, disabled: false)` controls host-owned
busy state. A purchase callback is also protected against duplicate taps until
its Future completes. Keep host-owned `disabled: true` while an uncertain
purchase still requires reconciliation; completing a callback is not proof of
payment. `controller.handleBack()` forwards a Back action into the current
paywall sheet/step. Dispose the controller when its owning screen is destroyed;
widget disposal releases the native renderer and channel automatically.

The `system` color scheme follows Android configuration; explicit `light` and
`dark` remain available. Color-scheme changes update the existing view without
resetting its flow. Changes to offering/revision, locale or allowed asset hosts
create a new presentation. A document without Dark support continues to use
its Light colors. Uploaded images and fonts require explicit exact HTTPS hosts
in `assetHosts`; bundled decorative assets need none. Flutter `fontFamily` names
are not Android resource IDs: canonical font choices come from the paywall.

`offering.showPaywall(context, onPurchase: purchaseSelectedPackage, ...)` presents
canonical documents in a modal and forwards Android Back actions into the
renderer. Its existing Boolean return is retained; a canonical document without
an `onPurchase` callback returns false. Legacy element paywalls keep their old
Flutter modal and `fontFamily` option.

## Renderer availability and local development

This bridge is an additive working-tree feature. The currently pinned published
Kotlin `v0.2.7` does not contain the new canonical view API. The bridge checks
that public capability dynamically, so existing builds remain compatible and
reuse Kotlin's older native package-list view when it is absent. That native
fallback retains the same session-owner and purchase guards. iOS and Web use the
supplied offering's Flutter package-list fallback; they do not run the Android
Kotlin view or claim canonical-template fidelity. `fallbackBuilder` can replace
that non-Android list, whose owner must still follow the host's session lifecycle.

`onReady` reports whether a fallback is being used. `rendererFallback` is a
nonfatal diagnostic when Kotlin already displays a usable native list. If both
native display APIs are unavailable, `unsupportedRenderer` disables presentation;
identity changes, stale documents and unconfigured sessions do so as well. The native side resolves only
the exact cached offering from the existing configured session. It never trusts
an offering document or price sent from Dart.

The existing optional `inappifyKotlinSdkPath` source override is documented in
[Android setup](ANDROID.md). When Flutter and Kotlin Android toolchain versions
differ, the [isolated bridge verification harness](../android/src/androidTest/README.md)
uses a local Maven publication with full store variants and transitive metadata.
It changes neither the normal dependency nor a source version and publishes
nothing remotely. A coordinated native/Flutter release is required before the
new renderer is available through normal published dependencies.
