package com.inappify.inappify_sdk

import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.inappify.sdk.InappifyOffering
import com.inappify.sdk.InappifyPackage
import com.inappify.sdk.InappifyStoreProduct
import io.flutter.plugin.common.FlutterException
import io.flutter.plugin.platform.PlatformView
import org.junit.Assert.*
import org.junit.Assume.assumeFalse
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Tests the Flutter PlatformView channel against the real locally packaged Kotlin renderer. */
@RunWith(AndroidJUnit4::class)
class PaywallBridgeInstrumentedTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private fun parameters(revision: Int = 3): Map<String, Any?> = mapOf(
        "offeringIdentifier" to "bridge-premium", "locale" to "en-US", "colorScheme" to "light",
        "assetHosts" to emptyList<String>(), "paywallId" to 42, "paywallRevision" to revision,
    )

    @Test fun nativePlatformViewUsesCachedCatalogAndRealRendererAcrossControlsEventsAndDisposal() {
        assumeTrue("This case requires the local modern Kotlin renderer.", modernRendererAvailable())
        val activity = startBridgeActivity()
        val catalog = BridgeCatalog()
        val session = InappifyNativeSession { catalog.client }
        val messenger = BridgeMessenger()
        lateinit var factory: InappifyPaywallViewFactory
        lateinit var platform: PlatformView
        lateinit var root: View
        lateinit var native: View
        var factoryCreated = false
        var platformCreated = false
        val channel = "inappify/paywall/41"
        try {
            instrumentation.runOnMainSync {
                session.select(MobileProtocol.GO_V2)
                factory = InappifyPaywallViewFactory(messenger, { session }, { activity })
                factoryCreated = true
                platform = factory.create(activity, 41, null)
                platformCreated = true
                root = requireNotNull(platform.view)
                activity.content.addView(root, FrameLayout.LayoutParams(-1, -1))
            }
            assertTrue(messenger.hasHandler(channel))
            messenger.call(channel, "initialize", parameters() + mapOf(
                // Unknown caller data must never replace the authoritative native catalog.
                "paywall" to mapOf("steps" to emptyList<Any>()),
                "packages" to listOf(mapOf("identifier" to "forged", "price" to 1)),
            ))
            val ready = awaitBridgeEvent(messenger, "ready").arguments as Map<*, *>
            assertEquals(false, ready["isUsingFallback"])
            awaitBridge(root, "document.querySelector('[data-layer-id=title]')?.textContent === 'Native catalog document'")
            awaitBridge(root, "getComputedStyle(document.querySelector('.paywall-screen')).backgroundColor === 'rgb(240, 244, 248)'")
            instrumentation.runOnMainSync {
                native = findNativePaywall(root) ?: error("Expected the real Kotlin PaywallView.")
                val original = native.javaClass.getDeclaredField("offering").apply { isAccessible = true }.get(native)
                assertSame(catalog.offering, original)
            }
            val originalBrowser = findBrowser(root)
            messenger.call(channel, "setColorScheme", mapOf("colorScheme" to "dark"))
            awaitBridge(root, "getComputedStyle(document.querySelector('.paywall-screen')).backgroundColor === 'rgb(16, 24, 32)'")
            instrumentation.runOnMainSync { assertSame(originalBrowser, findBrowser(root)) }

            instrumentation.runOnMainSync { factory.onActivityDetached(forConfigChanges = true) }
            awaitBridge(root, "document.querySelector('[data-layer-id=buy]').disabled")
            evaluateBridge(root, "document.querySelector('[data-layer-id=buy]').click(); true")
            instrumentation.waitForIdleSync()
            assertTrue(messenger.events("purchase").isEmpty())
            instrumentation.runOnMainSync { factory.onActivityAttached() }
            awaitBridge(root, "!document.querySelector('[data-layer-id=buy]').disabled")
            instrumentation.runOnMainSync { assertSame(originalBrowser, findBrowser(root)) }

            messenger.call(channel, "setPurchaseState", mapOf("loading" to true, "disabled" to false))
            awaitBridge(root, "!!document.querySelector('[data-layer-id=buy] .paywall-spinner')")
            evaluateBridge(root, "document.querySelector('[data-layer-id=buy]').click(); true")
            instrumentation.waitForIdleSync()
            assertTrue(messenger.events("purchase").isEmpty())
            messenger.call(channel, "setPurchaseState", mapOf("loading" to false, "disabled" to false))
            awaitBridge(root, "!document.querySelector('[data-layer-id=buy] .paywall-spinner')")
            evaluateBridge(root, "document.querySelector('[data-layer-id=buy]').click(); true")
            val purchase = awaitBridgeEvent(messenger, "purchase").arguments as Map<*, *>
            assertEquals("bridge-premium", purchase["offeringIdentifier"])
            assertEquals("annual", purchase["packageIdentifier"])
            assertEquals("annual-product", purchase["productIdentifier"])
            assertEquals(42L, (purchase["paywallId"] as Number).toLong())
            assertEquals(3L, (purchase["paywallRevision"] as Number).toLong())
            evaluateBridge(root, "document.querySelector('[data-layer-id=buy]').click(); true")
            instrumentation.waitForIdleSync()
            assertEquals(1, messenger.events("purchase").size)
            assertTrue(catalog.purchaseCalls.isEmpty())

            messenger.call(channel, "setPurchaseState", mapOf("loading" to false, "disabled" to false))
            evaluateBridge(root, "document.querySelector('[data-layer-id=restore]').click(); true")
            awaitBridgeEvent(messenger, "restore")
            evaluateBridge(root, "document.querySelector('[data-layer-id=help]').click(); true")
            assertEquals("https://example.invalid/help", (awaitBridgeEvent(messenger, "openUrl").arguments as Map<*, *>)["url"])
            assertEquals(true, messenger.call(channel, "handleBack"))
            awaitBridgeEvent(messenger, "close")

            val originalPurchaseCallback = purchaseCallback(native)
            instrumentation.runOnMainSync { platform.dispose() }
            assertFalse(messenger.hasHandler(channel))
            val eventCount = messenger.events.size
            instrumentation.runOnMainSync { originalPurchaseCallback(catalog.packageFromCatalog) }
            instrumentation.waitForIdleSync()
            assertEquals(eventCount, messenger.events.size)
            assertTrue(messenger.events("error").isEmpty())
        } finally {
            instrumentation.runOnMainSync {
                if (platformCreated) platform.dispose()
                if (factoryCreated) factory.dispose()
                session.close()
                activity.finish()
            }
        }
    }

    @Test fun staleRevisionAndIdentityChangesRejectOldCatalogCallbacks() {
        assumeTrue("This case requires the local modern Kotlin renderer.", modernRendererAvailable())
        val activity = startBridgeActivity()
        val catalog = BridgeCatalog()
        val session = InappifyNativeSession { catalog.client }
        val messenger = BridgeMessenger()
        lateinit var factory: InappifyPaywallViewFactory
        lateinit var platform: PlatformView
        lateinit var stale: PlatformView
        lateinit var root: View
        var factoryCreated = false
        var platformCreated = false
        var staleCreated = false
        try {
            instrumentation.runOnMainSync {
                session.select(MobileProtocol.GO_V2)
                factory = InappifyPaywallViewFactory(messenger, { session }, { activity })
                factoryCreated = true
                stale = factory.create(activity, 51, null)
                staleCreated = true
                activity.content.addView(stale.view, FrameLayout.LayoutParams(-1, -1))
            }
            try {
                messenger.call("inappify/paywall/51", "initialize", parameters(revision = 2))
                fail("An outdated Dart paywall revision must be rejected.")
            } catch (error: FlutterException) {
                assertEquals("stalePaywall", error.code)
            }
            instrumentation.runOnMainSync {
                stale.dispose()
                activity.content.removeAllViews()
                platform = factory.create(activity, 52, null)
                platformCreated = true
                root = requireNotNull(platform.view)
                activity.content.addView(root, FrameLayout.LayoutParams(-1, -1))
            }
            messenger.call("inappify/paywall/52", "initialize", parameters())
            awaitBridgeEvent(messenger, "ready")
            awaitBridge(root, "!!document.querySelector('[data-layer-id=buy]')")
            lateinit var callback: (InappifyPackage) -> Unit
            instrumentation.runOnMainSync {
                callback = purchaseCallback(findNativePaywall(root) ?: error("Expected native renderer"))
                catalog.changeIdentity()
            }
            val failure = awaitBridgeEvent(messenger, "error").arguments as Map<*, *>
            assertEquals("identityChanged", failure["code"])
            instrumentation.runOnMainSync { callback(catalog.packageFromCatalog) }
            instrumentation.waitForIdleSync()
            assertTrue(messenger.events("purchase").isEmpty())
            assertTrue(catalog.purchaseCalls.isEmpty())
        } finally {
            instrumentation.runOnMainSync {
                if (platformCreated) platform.dispose()
                if (staleCreated) stale.dispose()
                if (factoryCreated) factory.dispose()
                session.close()
                activity.finish()
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun purchaseCallback(view: View): (InappifyPackage) -> Unit =
        view.javaClass.getDeclaredField("onPurchase").apply { isAccessible = true }.get(view) as (InappifyPackage) -> Unit

    @Test fun aReconstructedPackageWithMatchingIdentifiersCannotEmitAPurchase() {
        assumeTrue("This case requires the local modern Kotlin renderer.", modernRendererAvailable())
        val activity = startBridgeActivity()
        val catalog = BridgeCatalog()
        val session = InappifyNativeSession { catalog.client }
        val messenger = BridgeMessenger()
        lateinit var factory: InappifyPaywallViewFactory
        lateinit var platform: PlatformView
        var factoryCreated = false
        var platformCreated = false
        try {
            instrumentation.runOnMainSync {
                session.select(MobileProtocol.GO_V2)
                factory = InappifyPaywallViewFactory(messenger, { session }, { activity })
                factoryCreated = true
                platform = factory.create(activity, 61, null)
                platformCreated = true
                activity.content.addView(platform.view, FrameLayout.LayoutParams(-1, -1))
            }
            messenger.call("inappify/paywall/61", "initialize", parameters())
            awaitBridgeEvent(messenger, "ready")
            val foreign = InappifyOffering("bridge-premium", packages = listOf(InappifyPackage("annual",
                product = InappifyStoreProduct("annual-product", "Original product")))).packages!!.single()
            assertNotSame(catalog.packageFromCatalog, foreign)
            instrumentation.runOnMainSync {
                val native = findNativePaywall(requireNotNull(platform.view)) ?: error("Expected native renderer")
                purchaseCallback(native)(foreign)
            }
            val failure = awaitBridgeEvent(messenger, "error").arguments as Map<*, *>
            assertEquals("stalePaywall", failure["code"])
            assertTrue(messenger.events("purchase").isEmpty())
            assertTrue(catalog.purchaseCalls.isEmpty())
        } finally {
            instrumentation.runOnMainSync {
                if (platformCreated) platform.dispose()
                if (factoryCreated) factory.dispose()
                session.close()
                activity.finish()
            }
        }
    }

    @Test fun legacyKotlinFallbackKeepsNativeCatalogGuardAcrossBusyThemeAndIdentity() {
        assumeFalse("This case targets the published Kotlin SDK without the modern renderer.", modernRendererAvailable())
        val activity = startBridgeActivity()
        val catalog = BridgeCatalog()
        val session = InappifyNativeSession { catalog.client }
        val messenger = BridgeMessenger()
        lateinit var factory: InappifyPaywallViewFactory
        lateinit var platform: PlatformView
        lateinit var root: View
        lateinit var scroll: ScrollView
        lateinit var button: Button
        var factoryCreated = false
        var platformCreated = false
        try {
            instrumentation.runOnMainSync {
                session.select(MobileProtocol.GO_V2)
                factory = InappifyPaywallViewFactory(messenger, { session }, { activity })
                factoryCreated = true
                platform = factory.create(activity, 71, null)
                platformCreated = true
                root = requireNotNull(platform.view)
                activity.content.addView(root, FrameLayout.LayoutParams(-1, -1))
            }
            messenger.call("inappify/paywall/71", "initialize", parameters())
            val ready = awaitBridgeEvent(messenger, "ready").arguments as Map<*, *>
            assertEquals(true, ready["isUsingFallback"])
            instrumentation.runOnMainSync {
                assertNull(findBrowser(root))
                scroll = descendants(root).filterIsInstance<ScrollView>().first()
                button = descendants(root).filterIsInstance<Button>().first()
                assertTrue(descendants(root).filterIsInstance<TextView>().any { it.text.toString() == "Original product" })
            }
            messenger.call("inappify/paywall/71", "setPurchaseState", mapOf("loading" to true, "disabled" to false))
            instrumentation.runOnMainSync { assertFalse(button.isEnabled); button.performClick() }
            instrumentation.waitForIdleSync()
            assertTrue(messenger.events("purchase").isEmpty())
            messenger.call("inappify/paywall/71", "setColorScheme", mapOf("colorScheme" to "dark"))
            messenger.call("inappify/paywall/71", "setColorScheme", mapOf("colorScheme" to "light"))
            instrumentation.runOnMainSync {
                assertSame(scroll, descendants(root).filterIsInstance<ScrollView>().first())
                assertSame(button, descendants(root).filterIsInstance<Button>().first())
                assertFalse(button.isEnabled)
            }
            messenger.call("inappify/paywall/71", "setPurchaseState", mapOf("loading" to false, "disabled" to false))
            instrumentation.runOnMainSync { assertTrue(button.isEnabled); button.performClick() }
            val purchase = awaitBridgeEvent(messenger, "purchase").arguments as Map<*, *>
            assertEquals("bridge-premium", purchase["offeringIdentifier"])
            assertEquals("annual", purchase["packageIdentifier"])
            assertEquals("annual-product", purchase["productIdentifier"])
            assertTrue(catalog.purchaseCalls.isEmpty())
            assertTrue(messenger.events("error").isEmpty())
            instrumentation.runOnMainSync { catalog.changeIdentity() }
            val failure = awaitBridgeEvent(messenger, "error").arguments as Map<*, *>
            assertEquals("identityChanged", failure["code"])
            instrumentation.runOnMainSync { button.performClick() }
            instrumentation.waitForIdleSync()
            assertEquals(1, messenger.events("purchase").size)
            assertTrue(catalog.purchaseCalls.isEmpty())
        } finally {
            instrumentation.runOnMainSync {
                if (platformCreated) platform.dispose()
                if (factoryCreated) factory.dispose()
                session.close()
                activity.finish()
            }
        }
    }

    private fun modernRendererAvailable(): Boolean = runCatching { Class.forName("com.inappify.sdk.InappifyPaywallView") }.isSuccess

    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
}
