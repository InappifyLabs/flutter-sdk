package com.inappify.inappify_sdk

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import com.inappify.sdk.InappifyPackage
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/** One controller per Flutter view, sharing the plugin's existing native session. */
internal class InappifyPaywallViewFactory(
  private val messenger: BinaryMessenger,
  private val sessionProvider: () -> InappifyNativeSession?,
  private val activityProvider: () -> Activity?,
  private val rendererFactory: PaywallRendererFactory = ReflectionPaywallRendererFactory,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
  private val views = mutableMapOf<Int, InappifyPaywallPlatformView>()
  private var disposed = false

  override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
    views.remove(viewId)?.dispose()
    val controller = InappifyPaywallPlatformView(context, viewId, messenger, sessionProvider,
      activityProvider, rendererFactory) { views.remove(viewId) }
    if (disposed) controller.dispose() else views[viewId] = controller
    return controller
  }

  fun onActivityDetached(forConfigChanges: Boolean) {
    if (forConfigChanges) views.values.toList().forEach { it.suspendForConfiguration() }
    else views.values.toList().forEach {
      it.invalidate(PaywallBridgeException("activityUnavailable", "The paywall activity is no longer available."))
      it.dispose()
    }
  }

  fun onActivityAttached() { views.values.toList().forEach { it.resumeAfterConfiguration() } }

  fun invalidateAll(code: String, message: String) {
    views.values.toList().forEach { it.invalidate(PaywallBridgeException(code, message)) }
  }

  fun dispose() {
    if (disposed) return
    disposed = true
    views.values.toList().forEach { it.dispose() }
    views.clear()
  }

  companion object { const val VIEW_TYPE = "inappify/paywall" }
}

internal class InappifyPaywallPlatformView(
  context: Context,
  viewId: Int,
  messenger: BinaryMessenger,
  private val sessionProvider: () -> InappifyNativeSession?,
  private val activityProvider: () -> Activity?,
  private val rendererFactory: PaywallRendererFactory,
  private val onDisposed: () -> Unit,
) : PlatformView, MethodChannel.MethodCallHandler {
  private val container = FrameLayout(context)
  private val channel = MethodChannel(messenger, "inappify/paywall/$viewId")
  private val main = Handler(Looper.getMainLooper())
  private var owner: PaywallViewOwner? = null
  private var renderer: PaywallRendererHandle? = null
  private var observation: AutoCloseable? = null
  private var initialized = false
  private var disposed = false
  private var suspended = false
  private var failure: PaywallBridgeException? = null
  private var loading = false
  private var disabled = false

  init { channel.setMethodCallHandler(this) }
  override fun getView(): View = container

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    try {
      if (call.method == "dispose") { dispose(); result.success(null); return }
      if (disposed) throw PaywallBridgeException("disposed", "The paywall view has been disposed.")
      if (call.method == "initialize") {
        initialize(call.arguments)
        result.success(null)
        return
      }
      ensureActive()
      val native = renderer ?: throw PaywallBridgeException("notConfigured", "Initialize the paywall view first.")
      when (call.method) {
        "setPurchaseState" -> {
          val values = call.arguments as? Map<*, *>
          val nextLoading = values?.get("loading") as? Boolean ?: invalid("Loading must be a boolean.")
          val nextDisabled = values["disabled"] as? Boolean ?: invalid("Disabled must be a boolean.")
          loading = nextLoading; disabled = nextDisabled
          native.setPurchaseState(loading, disabled || suspended)
          result.success(null)
        }
        "setColorScheme" -> {
          val value = PaywallViewParameters.colorScheme((call.arguments as? Map<*, *>)?.get("colorScheme"))
          native.setColorScheme(value)
          result.success(null)
        }
        "handleBack" -> result.success(if (suspended) false else native.handleBack())
        else -> result.notImplemented()
      }
    } catch (error: PaywallBridgeException) {
      result.error(error.code, error.message, null)
    } catch (_: Exception) {
      val error = PaywallBridgeException("rendererError", "The native paywall operation failed.")
      invalidate(error, notify = false)
      result.error(error.code, error.message, null)
    }
  }

  private fun initialize(arguments: Any?) {
    failure?.let { throw it }
    if (initialized) invalid("The paywall view has already been initialized.")
    val parameters = PaywallViewParameters.decode(arguments)
    if (activityProvider() == null) throw PaywallBridgeException("activityUnavailable", "An attached Android activity is required to show this paywall.")
    val selected = PaywallViewOwner.capture(sessionProvider(), parameters)
    owner = selected
    try {
      val native = rendererFactory.create(container.context, selected.offering, parameters,
        PaywallRendererCallbacks(
          onPurchase = { item -> postEvent { purchase(item) } },
          onClose = { postEvent { channel.invokeMethod("close", null) } },
          onRestore = { postEvent { channel.invokeMethod("restore", null) } },
          onOpenUrl = { url -> postEvent { channel.invokeMethod("openUrl", mapOf("url" to url)) } },
          onError = { postEvent { rendererFallback() } },
        ))
      renderer = native
      container.addView(native.view, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
      initialized = true
      observation = sessionProvider()?.observe { client ->
        client.addEventListener { main.post { if (initialized && !disposed && failure == null) validateOwner() } }
      }
      // Delayed until Dart's initialize call returns and the optional native fallback is attached.
      main.post { if (canEmit()) channel.invokeMethod("ready", mapOf("isUsingFallback" to native.isUsingFallback)) }
    } catch (error: Exception) {
      releaseRenderer()
      owner = null
      if (error is PaywallBridgeException) throw error
      throw PaywallBridgeException("rendererError", "The native paywall could not be created.")
    }
  }

  private fun purchase(item: InappifyPackage) {
    val selected = owner ?: return
    if (loading || disabled || suspended) return
    if (selected.offering.packages.orEmpty().none { it === item } || item.identifier.isNullOrBlank() || item.product?.identifier.isNullOrBlank()) {
      invalidate(PaywallBridgeException("stalePaywall", "The selected package no longer belongs to this offering."))
      return
    }
    loading = true
    renderer?.setPurchaseState(loading = true, disabled = true)
    val (paywallId, paywallRevision) = paywallAttribution(selected.offering)
    channel.invokeMethod("purchase", mapOf(
      "offeringIdentifier" to selected.offering.identifier,
      "packageIdentifier" to item.identifier,
      "productIdentifier" to item.product?.identifier,
      "paywallId" to paywallId,
      "paywallRevision" to paywallRevision,
    ))
  }

  private fun rendererFallback() {
    channel.invokeMethod("error", mapOf("code" to "rendererFallback", "message" to "The native package fallback is being displayed."))
    channel.invokeMethod("ready", mapOf("isUsingFallback" to (renderer?.isUsingFallback == true)))
  }

  private fun postEvent(action: () -> Unit) { main.post { if (canEmit() && !suspended) action() } }
  private fun canEmit(): Boolean = initialized && !disposed && failure == null && validateOwner()

  private fun validateOwner(): Boolean {
    val error = owner?.failure(sessionProvider()) ?: return true
    invalidate(error)
    return false
  }

  private fun ensureActive() {
    failure?.let { throw it }
    if (!initialized) throw PaywallBridgeException("notConfigured", "Initialize the paywall view first.")
    if (!validateOwner()) throw failure!!
  }

  fun suspendForConfiguration() {
    if (disposed || failure != null) return
    suspended = true
    renderer?.setPurchaseState(loading, true)
  }

  fun resumeAfterConfiguration() {
    if (disposed || failure != null || !validateOwner()) return
    suspended = false
    renderer?.setPurchaseState(loading, disabled)
  }

  fun invalidate(error: PaywallBridgeException, notify: Boolean = true) {
    if (disposed || failure != null) return
    failure = error
    releaseRenderer()
    if (notify && initialized) channel.invokeMethod("error", mapOf("code" to error.code, "message" to error.message))
  }

  private fun releaseRenderer() {
    observation?.close(); observation = null
    renderer?.let { native -> runCatching { native.release() } }
    renderer = null
    container.removeAllViews()
  }

  override fun dispose() {
    if (disposed) return
    disposed = true
    channel.setMethodCallHandler(null)
    releaseRenderer()
    owner = null
    main.removeCallbacksAndMessages(null)
    onDisposed()
  }

  private fun invalid(message: String): Nothing = throw PaywallBridgeException("invalidArguments", message)
}
