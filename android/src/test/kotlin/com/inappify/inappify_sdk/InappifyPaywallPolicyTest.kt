package com.inappify.inappify_sdk

import com.inappify.sdk.*
import java.lang.reflect.Proxy
import kotlin.test.*

/** Pure presentation admission tests: no HTTP, Android UI, transactions, or private production access. */
class InappifyPaywallPolicyTest {
  @Test fun parametersKeepOnlyDisplayConfigurationAndExactAttribution() {
    val value = PaywallViewParameters.decode(arguments + mapOf("locale" to "fa-IR", "colorScheme" to "dark",
      "assetHosts" to listOf("media.example.com"), "paywallId" to 42.0, "paywallRevision" to 3L,
      "paywall" to mapOf("id" to 999), "packages" to listOf(mapOf("identifier" to "forged"))))
    assertEquals("premium", value.offeringIdentifier)
    assertEquals("fa-IR", value.locale.toLanguageTag())
    assertEquals("dark", value.colorScheme)
    assertEquals(setOf("media.example.com"), value.assetHosts)
    assertEquals(42L, value.paywallId)
    assertEquals(3L, value.paywallRevision)
    assertEquals("system", PaywallViewParameters.decode(arguments).colorScheme)
  }

  @Test fun invalidAttributionSchemesAndRemoteHostPatternsAreRejected() {
    for (bad in listOf(mapOf("offeringIdentifier" to " "), mapOf("locale" to ""),
      mapOf("colorScheme" to "SYSTEM"), mapOf("paywallId" to 1.5), mapOf("paywallRevision" to 0),
      mapOf("assetHosts" to listOf("*.example.com")), mapOf("assetHosts" to listOf("https://example.com")))) {
      assertEquals("invalidArguments", assertFailsWith<PaywallBridgeException> {
        PaywallViewParameters.decode(arguments + bad)
      }.code)
    }
  }

  @Test fun exactCachedOfferingAndOriginalPackageAreRetainedWithoutClientFetch() {
    val catalog = Catalog()
    val owner = PaywallViewOwner.capture(catalog.session, PaywallViewParameters.decode(arguments))
    assertSame(catalog.offering, owner.offering)
    assertSame(catalog.offering.packages!!.single(), owner.offering.packages!!.single())
    assertEquals("stalePaywall", assertFailsWith<PaywallBridgeException> {
      PaywallViewOwner.capture(catalog.session, PaywallViewParameters.decode(arguments + ("offeringIdentifier" to "missing")))
    }.code)
    assertTrue(catalog.calls.all { it in setOf("getSnapshot", "isLogoutPending", "getIsLogoutPending") })
  }

  @Test fun suppliedRevisionMustMatchCurrentNativeDocument() {
    val catalog = Catalog()
    assertEquals("stalePaywall", assertFailsWith<PaywallBridgeException> {
      PaywallViewOwner.capture(catalog.session, PaywallViewParameters.decode(arguments + mapOf("paywallId" to 42, "paywallRevision" to 2)))
    }.code)
    assertNotNull(PaywallViewOwner.capture(catalog.session,
      PaywallViewParameters.decode(arguments + mapOf("paywallId" to 42, "paywallRevision" to 3))))
  }

  @Test fun ordinarySnapshotRefreshKeepsTheViewButChangedCatalogInvalidatesIt() {
    val catalog = Catalog()
    val owner = PaywallViewOwner.capture(catalog.session, PaywallViewParameters.decode(arguments))
    catalog.state = catalog.snapshot(revision = 99, offerings = listOf(catalog.offering))
    assertNull(owner.failure(catalog.session))
    catalog.state = catalog.snapshot(offerings = listOf(InappifyOffering("premium", paywall = mapOf("id" to 42, "revision" to 4))))
    assertEquals("stalePaywall", owner.failure(catalog.session)?.code)
  }

  @Test fun identityApplicationPendingLogoutAndClientChangesInvalidateTheOldView() {
    for (change in listOf<(Catalog) -> Unit>(
      { it.state = it.snapshot(user = "another-customer") },
      { it.state = it.snapshot(appId = 8) },
      { it.state = it.snapshot(configured = false) },
      { it.logoutPending = true },
    )) {
      val catalog = Catalog()
      val owner = PaywallViewOwner.capture(catalog.session, PaywallViewParameters.decode(arguments))
      change(catalog)
      assertEquals("identityChanged", owner.failure(catalog.session)?.code)
    }
    val catalog = Catalog()
    val owner = PaywallViewOwner.capture(catalog.session, PaywallViewParameters.decode(arguments))
    assertEquals("identityChanged", owner.failure(Catalog().session)?.code)
    catalog.session.close()
    assertEquals("identityChanged", owner.failure(catalog.session)?.code)
  }

  @Test fun unconfiguredOrPendingLogoutCannotCreateAPaywall() {
    assertEquals("notConfigured", assertFailsWith<PaywallBridgeException> {
      PaywallViewOwner.capture(null, PaywallViewParameters.decode(arguments))
    }.code)
    val catalog = Catalog()
    catalog.logoutPending = true
    assertEquals("notConfigured", assertFailsWith<PaywallBridgeException> {
      PaywallViewOwner.capture(catalog.session, PaywallViewParameters.decode(arguments))
    }.code)
  }

  @Test fun legacyFallbackOmitsBothAttributionFieldsWhenRevisionIsMissing() {
    assertEquals(null to null, paywallAttribution(InappifyOffering("legacy", paywall = mapOf("id" to 42))))
    assertEquals(42L to 3L, paywallAttribution(Catalog().offering))
  }

  @Test fun identityAdmissionRevokesBothEnginesAndRemovedObserversCannotFireAgain() {
    val session = InappifyNativeSession { error("Presentation notices must not create a client.") }
    var firstEngine = 0
    var secondEngine = 0
    val first = session.observePaywallInvalidation { firstEngine++ }
    session.observePaywallInvalidation { error("One engine must not prevent another engine's revocation.") }
    val second = session.observePaywallInvalidation { secondEngine++ }
    session.invalidatePaywalls()
    assertEquals(1, firstEngine); assertEquals(1, secondEngine)
    first.close()
    session.invalidatePaywalls()
    assertEquals(1, firstEngine); assertEquals(2, secondEngine)
    session.close()
    session.invalidatePaywalls()
    second.close()
    assertEquals(2, secondEngine)
  }

  @Test fun missingModernPublicApiStillSelectsThePublishedNativePackageFallback() {
    val legacyOnly: (String) -> Class<*> = { name ->
      if (name.endsWith("InappifyPaywallView") || name.endsWith("InappifyPaywallColorScheme")) throw ClassNotFoundException(name)
      Class.forName(name)
    }
    assertEquals(PaywallRendererCapability.LEGACY, ReflectionPaywallRendererFactory.capability(legacyOnly))
    assertEquals(PaywallRendererCapability.UNSUPPORTED, ReflectionPaywallRendererFactory.capability { throw ClassNotFoundException(it) })
  }

  private class Catalog {
    val calls = mutableListOf<String>()
    var logoutPending = false
    val offering = InappifyOffering("premium", isDefault = true,
      packages = listOf(InappifyPackage("annual", product = InappifyStoreProduct("annual-product", "Annual"))),
      paywall = mapOf("id" to 42, "revision" to 3))
    var state = snapshot()
    val client = Proxy.newProxyInstance(InappifyClient::class.java.classLoader,
      arrayOf(InappifyV2Client::class.java)) { proxy, method, args ->
      calls.add(method.name)
      when (method.name) {
        "getSnapshot" -> state
        "isLogoutPending", "getIsLogoutPending" -> logoutPending
        "close" -> null
        "equals" -> proxy === args?.firstOrNull()
        "hashCode" -> System.identityHashCode(proxy)
        "toString" -> "PaywallCatalogFixture"
        else -> error("Presentation must not call ${method.name}")
      }
    } as InappifyV2Client
    val session = InappifyNativeSession { client }.also { it.select(MobileProtocol.GO_V2) }

    // Both published and local SDKs expose immutable snapshots with internal constructors.
    fun snapshot(revision: Long = 1, user: String = "customer", appId: Long = 7,
      configured: Boolean = true, offerings: List<InappifyOffering> = listOf(offering)): InappifySnapshot {
      val values = mutableListOf<Any?>(revision, configured, true, user, null, "IR", "1.0", "test",
        null, appId, null, InappifyOfferings(offerings), false, false, "DirectAndroid")
      val constructors = InappifySnapshot::class.java.declaredConstructors
      val constructor = constructors.firstOrNull { it.parameterCount == 15 &&
        it.parameterTypes[10].name == "com.inappify.sdk.InappifyCustomerInfo" }
        ?: constructors.first { it.parameterCount == 16 }.also { values.add(9, null) }
      return constructor.apply { isAccessible = true }.newInstance(*values.toTypedArray()) as InappifySnapshot
    }
  }

  companion object { private val arguments = mapOf<String, Any?>("offeringIdentifier" to "premium") }
}
