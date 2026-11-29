package com.inappify.inappify_sdk

import com.inappify.sdk.InappifyClient
import com.inappify.sdk.InappifyOffering
import com.inappify.sdk.InappifyV2Client
import com.inappify.sdk.InappifyV2SessionScope
import com.inappify.sdk.verifiedSessionScope
import java.util.Locale

internal class PaywallBridgeException(val code: String, override val message: String) : IllegalStateException(message)

internal data class PaywallViewParameters(
  val offeringIdentifier: String,
  val locale: Locale,
  val colorScheme: String,
  val assetHosts: Set<String>,
  val paywallId: Long?,
  val paywallRevision: Long?,
) {
  companion object {
    fun decode(raw: Any?): PaywallViewParameters {
      val values = raw as? Map<*, *> ?: invalid("Paywall settings must be a map.")
      val identifier = values["offeringIdentifier"] as? String ?: invalid("An offering identifier is required.")
      if (identifier.isBlank() || identifier.length > 256) invalid("The offering identifier is invalid.")
      val locale = when (val value = values["locale"]) {
        null -> Locale.getDefault()
        is String -> {
          if (value.isBlank() || value.length > 35) invalid("The paywall locale is invalid.")
          Locale.forLanguageTag(value.replace('_', '-')).also { if (it.language.isBlank()) invalid("The paywall locale is invalid.") }
        }
        else -> invalid("The paywall locale must be a language tag.")
      }
      val scheme = colorScheme(values["colorScheme"] ?: "system")
      val hosts = when (val value = values["assetHosts"]) {
        null -> emptySet()
        is List<*> -> value.map {
          val host = it as? String ?: invalid("Asset hosts must be exact host names.")
          if (!host.matches(Regex("[a-z0-9]+(?:[.-][a-z0-9]+)*")) || !host.contains('.')) invalid("Asset hosts must be exact lowercase host names.")
          host
        }.toSet()
        else -> invalid("Asset hosts must be a list.")
      }
      fun optionalId(name: String): Long? {
        val value = values[name] ?: return null
        return exactLong(value)?.takeIf { it > 0 } ?: invalid("Paywall attribution must use positive integer identifiers.")
      }
      return PaywallViewParameters(identifier, locale, scheme, hosts, optionalId("paywallId"), optionalId("paywallRevision"))
    }

    fun colorScheme(value: Any?): String = (value as? String)?.takeIf { it in setOf("system", "light", "dark") }
      ?: invalid("The color scheme must be system, light, or dark.")

    private fun invalid(message: String): Nothing = throw PaywallBridgeException("invalidArguments", message)
  }
}

internal fun paywallIdentifier(offering: InappifyOffering, key: String): Long? =
  offering.paywall?.get(key)?.let(::exactLong)?.takeIf { it > 0 }

/** Legacy fallback documents without a published revision have no canonical attribution pair. */
internal fun paywallAttribution(offering: InappifyOffering): Pair<Long?, Long?> {
  val id = paywallIdentifier(offering, "id")
  val revision = paywallIdentifier(offering, "revision")
  return if (id != null && revision != null) id to revision else null to null
}

/** Retains the original catalog object and private owner checks, never credentials or prices from Dart. */
internal class PaywallViewOwner private constructor(
  val client: InappifyClient,
  val offering: InappifyOffering,
  private val appId: Long?,
  private val appUserIdentifier: String?,
  private val authenticated: Boolean,
  private val market: Any?,
  private val storePlatform: String?,
  private val scope: InappifyV2SessionScope?,
) {
  fun failure(session: InappifyNativeSession?): PaywallBridgeException? {
    val current = session?.currentClient ?: return identityChanged()
    if (current !== client) return identityChanged()
    val snapshot = current.snapshot
    val v2 = current as? InappifyV2Client
    if (!snapshot.isConfigured || snapshot.appId != appId || snapshot.appUserIdentifier != appUserIdentifier ||
      snapshot.isAuthenticated != authenticated || snapshot.market != market || snapshot.storePlatform != storePlatform ||
      v2?.isLogoutPending == true || v2?.verifiedSessionScope != scope) return identityChanged()
    val latest = offering.identifier?.let { snapshot.offerings?.getOffering(it) }
    if (latest != offering) return PaywallBridgeException("stalePaywall", "The paywall no longer matches the current native catalog.")
    return null
  }

  companion object {
    fun capture(session: InappifyNativeSession?, parameters: PaywallViewParameters): PaywallViewOwner {
      val client = session?.currentClient ?: throw PaywallBridgeException("notConfigured", "Configure Inappify before displaying a paywall.")
      val snapshot = client.snapshot
      val v2 = client as? InappifyV2Client
      if (!snapshot.isConfigured || v2?.isLogoutPending == true) {
        throw PaywallBridgeException("notConfigured", "The native Inappify session is not ready.")
      }
      val offering = snapshot.offerings?.getOffering(parameters.offeringIdentifier)
        ?: throw PaywallBridgeException("stalePaywall", "This offering is not available in the current native catalog.")
      if ((parameters.paywallId != null && paywallIdentifier(offering, "id") != parameters.paywallId) ||
        (parameters.paywallRevision != null && paywallIdentifier(offering, "revision") != parameters.paywallRevision)) {
        throw PaywallBridgeException("stalePaywall", "The paywall revision no longer matches the supplied offering.")
      }
      return PaywallViewOwner(client, offering, snapshot.appId, snapshot.appUserIdentifier, snapshot.isAuthenticated,
        snapshot.market, snapshot.storePlatform, v2?.verifiedSessionScope)
    }

    private fun identityChanged() = PaywallBridgeException("identityChanged", "The native SDK session changed. Reopen the paywall with the current offering.")
  }
}
