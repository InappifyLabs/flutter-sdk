package com.inappify.inappify_sdk

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import android.widget.FrameLayout
import androidx.test.platform.app.InstrumentationRegistry
import com.inappify.sdk.*
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.*

class PaywallBridgeTestActivity : Activity() {
    lateinit var content: FrameLayout
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        content = FrameLayout(this)
        setContentView(content)
    }
}

internal class BridgeMessenger : BinaryMessenger {
    private val codec = StandardMethodCodec.INSTANCE
    private val handlers = ConcurrentHashMap<String, BinaryMessenger.BinaryMessageHandler>()
    val events = CopyOnWriteArrayList<MethodCall>()

    override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
    override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
        if (message != null) events.add(codec.decodeMethodCall(incoming(message)))
        callback?.reply(incoming(codec.encodeSuccessEnvelope(null)))
    }
    override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
        if (handler == null) handlers.remove(channel) else handlers[channel] = handler
    }

    fun hasHandler(channel: String) = handlers.containsKey(channel)
    fun events(type: String): List<MethodCall> = events.filter { it.method == type }

    fun call(channel: String, method: String, arguments: Any? = null): Any? {
        val done = CountDownLatch(1)
        var reply: ByteBuffer? = null
        val handler = handlers[channel] ?: error("No native channel handler for $channel")
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            handler.onMessage(incoming(codec.encodeMethodCall(MethodCall(method, arguments)))) {
                reply = it?.let(::incoming)
                done.countDown()
            }
        }
        assertTrue("Native $method did not reply", done.await(10, TimeUnit.SECONDS))
        return reply?.let(codec::decodeEnvelope)
    }

    private fun incoming(value: ByteBuffer): ByteBuffer = value.duplicate().apply {
        if (position() > 0) limit(position())
        position(0)
    }
}

/** Native catalog fixture; no network, real credentials, checkout or store adapter is used. */
internal class BridgeCatalog {
    val offering = InappifyOffering("bridge-premium", isDefault = true,
        packages = listOf(InappifyPackage("annual", name = "Original annual package",
            product = InappifyStoreProduct("annual-product", "Original product"))), paywall = document())
    val packageFromCatalog = offering.packages!!.single()
    private val listeners = CopyOnWriteArrayList<InappifyEventListener>()
    @Volatile var snapshot = snapshot("bridge-customer", 1)
        private set
    val purchaseCalls = CopyOnWriteArrayList<InappifyPurchaseParams>()
    @Volatile var closed = false
    val client: InappifyV2Client = Proxy.newProxyInstance(InappifyV2Client::class.java.classLoader,
        arrayOf(InappifyV2Client::class.java)) { proxy, method, arguments ->
        when (method.name) {
            "getSnapshot" -> snapshot
            "isLogoutPending", "getIsLogoutPending" -> false
            "getOffering", "getCurrentOffering" -> InappifyResult.Success(
                offering.takeIf { method.name != "getOffering" || arguments?.firstOrNull() == offering.identifier }, snapshot)
            "getOfferings", "offerings" -> InappifyResult.Success(snapshot.offerings!!, snapshot)
            "addEventListener" -> {
                val listener = arguments!![0] as InappifyEventListener
                listeners.add(listener)
                InappifyListenerRegistration::class.java.declaredConstructors.first { it.parameterTypes.size == 1 }.apply { isAccessible = true }
                    .newInstance(Runnable { listeners.remove(listener) })
            }
            "purchase" -> {
                val params = arguments!![0] as InappifyPurchaseParams
                purchaseCalls.add(params)
                error("Presentation must not initiate a purchase without the Flutter host purchase flow.")
            }
            "close" -> { closed = true; null }
            "toString" -> "BridgeCatalogClient"
            "hashCode" -> System.identityHashCode(proxy)
            "equals" -> proxy === arguments?.firstOrNull()
            else -> error("Unexpected native client call ${method.name}")
        }
    } as InappifyV2Client

    fun changeIdentity() {
        snapshot = snapshot("different-customer", snapshot.revision + 1)
        val event = InappifyEvent::class.java.declaredConstructors.first { it.parameterTypes.size == 4 }
            .apply { isAccessible = true }.newInstance(InappifyEventType.AUTHENTICATION_CHANGED, snapshot, null, null) as InappifyEvent
        listeners.forEach { it.onEvent(event) }
    }

    // SDK constructors are module-internal; reflection here creates test-only state,
    // without adding a production session injection API.
    private fun snapshot(user: String, revision: Long): InappifySnapshot =
        InappifySnapshot::class.java.declaredConstructors.first { it.parameterTypes.size == 15 }
            .apply { isAccessible = true }.newInstance(revision, true, true, user, null, "IR", "1.0",
                "0.2.7-beta.999", null, 7L, null, InappifyOfferings(offerings = listOf(offering)),
                false, false, "DirectAndroid") as InappifySnapshot

    companion object {
        private fun common() = mapOf<String, Any?>("width" to "Fill", "height" to "Fit", "axis" to "vertical",
            "alignment" to "center", "distribution" to "Start", "spacing" to 8,
            "padding" to listOf(12, 16, 12, 16), "margin" to listOf(0, 0, 0, 0))
        private fun layer(id: String, type: String, parent: String?, settings: Map<String, Any?>,
            selected: Map<String, Any?>? = null): Map<String, Any?> {
            val copy = mutableMapOf<String, Any?>()
            (settings["text"] as? String)?.let { copy["settings.text"] = it }
            (selected?.get("text") as? String)?.let { copy["selectedSettings.text"] = it }
            return mapOf("id" to id, "type" to type, "parent_id" to parent, "settings" to (common() + settings),
                "localizations" to mapOf("en" to copy)) + (selected?.let { mapOf("selected_settings" to (common() + it)) } ?: emptyMap())
        }
        private fun text(id: String, parent: String, value: String) = layer(id, "text", parent,
            mapOf("text" to value, "fontFamily" to "Arial", "fontSize" to 18, "color" to "#17212b", "colorOpacity" to 100,
                "darkColors" to mapOf("color" to "#ffffff")))
        private fun document(): Map<String, Any?> = mapOf(
            "id" to 42, "revision" to 3, "schema_version" to 3, "minimum_renderer_version" to 3,
            "initial_step_id" to "main", "localization" to mapOf("default_locale" to "en", "locales" to listOf("en")),
            "appearance" to mapOf("dark_mode_enabled" to true), "assets" to emptyList<Any>(),
            "commerce" to mapOf("offering_id" to 7, "package_bindings" to mapOf("plan" to 11),
                "package_identifiers" to mapOf("plan" to "annual")),
            "steps" to listOf(mapOf("id" to "main", "name" to "Bridge", "layers" to listOf(
                layer("screen", "screen", null, mapOf("height" to "Fill", "fill" to true, "fillType" to "Color",
                    "fillColor" to "#f0f4f8", "fillOpacity" to 100, "darkColors" to mapOf("fillColor" to "#101820"))),
                text("title", "screen", "Native catalog document"),
                layer("plan", "package", "screen", mapOf("selected" to true, "fill" to true, "fillType" to "Color",
                    "fillColor" to "#ffffff", "fillOpacity" to 100)), text("plan-title", "plan", "Original annual package"),
                layer("buy", "purchase-button", "screen", mapOf("fill" to true, "fillType" to "Color", "fillColor" to "#3060e0", "fillOpacity" to 100)),
                text("buy-title", "buy", "Continue"),
                layer("restore", "button", "screen", mapOf("action" to "Restore purchases")), text("restore-title", "restore", "Restore"),
                layer("help", "button", "screen", mapOf("action" to "Navigate to", "actionOption" to "URL", "actionUrl" to "https://example.invalid/help")),
                text("help-title", "help", "Help"))))
        )
    }
}

internal fun startBridgeActivity(): PaywallBridgeTestActivity = InstrumentationRegistry.getInstrumentation().startActivitySync(
    Intent(InstrumentationRegistry.getInstrumentation().targetContext, PaywallBridgeTestActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as PaywallBridgeTestActivity

internal fun findBrowser(view: View): WebView? {
    if (view is WebView) return view
    if (view is ViewGroup) for (index in 0 until view.childCount) findBrowser(view.getChildAt(index))?.let { return it }
    return null
}

internal fun findNativePaywall(view: View): View? {
    if (view.javaClass.name == "com.inappify.sdk.InappifyPaywallView") return view
    if (view is ViewGroup) for (index in 0 until view.childCount) findNativePaywall(view.getChildAt(index))?.let { return it }
    return null
}

internal fun evaluateBridge(root: View, script: String): String {
    val done = CountDownLatch(1)
    var result = ""
    InstrumentationRegistry.getInstrumentation().runOnMainSync {
        val browser = findBrowser(root) ?: error("The native bundled renderer was not created.")
        browser.evaluateJavascript(script) { result = it; done.countDown() }
    }
    assertTrue("Renderer did not answer", done.await(5, TimeUnit.SECONDS))
    return result
}

internal fun awaitBridge(root: View, condition: String) {
    val deadline = System.currentTimeMillis() + 15000
    do {
        if (evaluateBridge(root, "Boolean($condition)") == "true") return
        Thread.sleep(50)
    } while (System.currentTimeMillis() < deadline)
    fail("Bundled renderer condition was not reached: $condition")
}

internal fun awaitBridgeEvent(messenger: BridgeMessenger, name: String): MethodCall {
    val deadline = System.currentTimeMillis() + 10000
    do {
        messenger.events(name).lastOrNull()?.let { return it }
        Thread.sleep(50)
    } while (System.currentTimeMillis() < deadline)
    error("Native bridge event $name was not received")
}
