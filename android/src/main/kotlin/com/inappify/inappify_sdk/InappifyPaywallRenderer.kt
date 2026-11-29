package com.inappify.inappify_sdk

import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import com.inappify.sdk.InappifyOffering
import com.inappify.sdk.InappifyPackage
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.util.Locale

internal data class PaywallRendererCallbacks(
  val onPurchase: (InappifyPackage) -> Unit,
  val onClose: () -> Unit,
  val onRestore: () -> Unit,
  val onOpenUrl: (String) -> Unit,
  val onError: (String) -> Unit,
)

internal interface PaywallRendererHandle {
  val view: View
  val isUsingFallback: Boolean
  fun setPurchaseState(loading: Boolean, disabled: Boolean)
  fun setColorScheme(value: String)
  fun handleBack(): Boolean
  fun release()
}

internal fun interface PaywallRendererFactory {
  fun create(context: Context, offering: InappifyOffering, parameters: PaywallViewParameters,
    callbacks: PaywallRendererCallbacks): PaywallRendererHandle
}

internal enum class PaywallRendererCapability { MODERN, LEGACY, UNSUPPORTED }

/** Public optional UI API only; the published 0.2.7 commerce dependency remains compile-compatible. */
internal object ReflectionPaywallRendererFactory : PaywallRendererFactory {
  override fun create(context: Context, offering: InappifyOffering, parameters: PaywallViewParameters,
    callbacks: PaywallRendererCallbacks): PaywallRendererHandle {
    val load: (String) -> Class<*> = { Class.forName(it) }
    val modern = optionalApi { modernApi(load) }
    try {
      if (modern == null) {
        val legacy = optionalApi { legacyApi(load) } ?: throw unsupported()
        val host = LegacyPaywallRenderer(context, parameters.colorScheme, callbacks.onClose)
        val native = legacy.create.invoke(null, context, offering, legacy.typography.getConstructor().newInstance(),
          parameters.locale, resolvesDark(parameters.colorScheme, context.resources.configuration.uiMode),
          { item: InappifyPackage -> if (!host.released) callbacks.onPurchase(item) }) as? View ?: throw unsupported()
        host.attachContent(native)
        return host
      }
      val native = modern.create.invoke(null, context, offering, modern.typography.getConstructor().newInstance(), parameters.locale,
        enumValue(modern.scheme, parameters.colorScheme), parameters.assetHosts, callbacks.onClose,
        callbacks.onRestore, callbacks.onOpenUrl, callbacks.onError, callbacks.onPurchase)
      val view = native as? View ?: throw PaywallBridgeException("unsupportedRenderer", "The installed native SDK has no compatible paywall renderer.")
      return object : PaywallRendererHandle {
        override val view: View = view
        override val isUsingFallback: Boolean get() = modern.fallback.invoke(native) == true
        override fun setPurchaseState(loading: Boolean, disabled: Boolean) { modern.purchaseState.invoke(native, loading, disabled) }
        override fun setColorScheme(value: String) { modern.setScheme.invoke(native, enumValue(modern.scheme, value)) }
        override fun handleBack(): Boolean = modern.back.invoke(native) == true
        override fun release() { modern.release.invoke(native) }
      }
    } catch (_: InvocationTargetException) {
      throw PaywallBridgeException("rendererError", "The native paywall could not be created.")
    }
  }

  /** Probes public signatures only; no renderer, Android UI, or SDK client is created. */
  fun capability(load: (String) -> Class<*> = { Class.forName(it) }): PaywallRendererCapability = when {
    optionalApi { modernApi(load) } != null -> PaywallRendererCapability.MODERN
    optionalApi { legacyApi(load) } != null -> PaywallRendererCapability.LEGACY
    else -> PaywallRendererCapability.UNSUPPORTED
  }

  private fun modernApi(load: (String) -> Class<*>): ModernApi {
    val facade = load("com.inappify.sdk.InappifyPaywall")
    val typography = load("com.inappify.sdk.InappifyPaywallTypography")
    val scheme = load("com.inappify.sdk.InappifyPaywallColorScheme")
    val view = load("com.inappify.sdk.InappifyPaywallView")
    typography.getConstructor()
    return ModernApi(typography, scheme,
      facade.getMethod("createView", Context::class.java, InappifyOffering::class.java,
        typography, Locale::class.java, scheme, Set::class.java, Function0::class.java,
        Function0::class.java, Function1::class.java, Function1::class.java, Function1::class.java),
      view.getMethod("setPurchaseState", Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType),
      view.getMethod("setColorScheme", scheme), view.getMethod("handleBack"),
      view.getMethod("release"), view.getMethod("isUsingFallback"))
  }

  private fun legacyApi(load: (String) -> Class<*>): LegacyApi {
    val facade = load("com.inappify.sdk.InappifyPaywall")
    val typography = load("com.inappify.sdk.InappifyPaywallTypography")
    typography.getConstructor()
    return LegacyApi(typography, facade.getMethod("createPackageView", Context::class.java,
      InappifyOffering::class.java, typography, Locale::class.java, Boolean::class.javaPrimitiveType, Function1::class.java))
  }

  private inline fun <T> optionalApi(block: () -> T): T? = try { block() }
    catch (_: ClassNotFoundException) { null }
    catch (_: NoSuchMethodException) { null }
    catch (_: LinkageError) { null }

  private data class LegacyApi(val typography: Class<*>, val create: Method)
  private data class ModernApi(val typography: Class<*>, val scheme: Class<*>, val create: Method,
    val purchaseState: Method, val setScheme: Method, val back: Method, val release: Method, val fallback: Method)

  private fun enumValue(type: Class<*>, value: String): Any = type.enumConstants
    ?.firstOrNull { (it as? Enum<*>)?.name?.lowercase(Locale.ROOT) == value } ?: throw unsupported()

  private fun unsupported() = PaywallBridgeException("unsupportedRenderer", "The installed native SDK does not support this paywall renderer.")
}

private fun resolvesDark(scheme: String, uiMode: Int): Boolean = when (scheme) {
  "dark" -> true
  "light" -> false
  else -> uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
}

/** Owns the published SDK's native package fallback without rebuilding or replacing its controls. */
private class LegacyPaywallRenderer(context: Context, private var scheme: String,
  private val onClose: () -> Unit) : FrameLayout(context), PaywallRendererHandle {
  override val view: View get() = this
  override val isUsingFallback: Boolean get() = true
  var released = false
    private set
  private var content: View? = null
  private val progress = ProgressBar(context).apply { visibility = View.GONE }
  private var uiMode = resources.configuration.uiMode

  fun attachContent(native: View) {
    content = native
    addView(native, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    val size = (48 * resources.displayMetrics.density).toInt()
    addView(progress, LayoutParams(size, size, Gravity.CENTER))
    updatePalette()
  }

  override fun setPurchaseState(loading: Boolean, disabled: Boolean) {
    if (released) return
    visit(content) { if (it is Button) it.isEnabled = !(loading || disabled) }
    progress.visibility = if (loading) View.VISIBLE else View.GONE
  }

  override fun setColorScheme(value: String) {
    if (released) return
    scheme = value
    updatePalette()
  }

  override fun onConfigurationChanged(newConfig: Configuration) {
    super.onConfigurationChanged(newConfig)
    if (released) return
    uiMode = newConfig.uiMode
    if (scheme == "system") updatePalette()
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    if (released) return
    uiMode = resources.configuration.uiMode
    updatePalette()
  }

  private fun updatePalette() {
    val dark = resolvesDark(scheme, uiMode)
    val background = if (dark) 0xff121212.toInt() else Color.WHITE
    setBackgroundColor(background)
    visit(content) {
      if (it is LinearLayout) it.setBackgroundColor(background)
      if (it is TextView && it !is Button) it.setTextColor(if (dark) Color.WHITE else Color.BLACK)
    }
  }

  override fun handleBack(): Boolean {
    if (released) return false
    onClose()
    return true
  }

  override fun release() {
    if (released) return
    released = true
    visit(content) { if (it is Button) { it.isEnabled = false; it.setOnClickListener(null) } }
    removeAllViews()
    content = null
  }

  private fun visit(root: View?, action: (View) -> Unit) {
    if (root == null) return
    action(root)
    if (root is ViewGroup) for (index in 0 until root.childCount) visit(root.getChildAt(index), action)
  }
}
