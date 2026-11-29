# Android paywall bridge verification

These tests run the actual Flutter `PlatformViewFactory`, per-view method channel,
and bundled Kotlin renderer with a native catalog fixture. They use no production
credentials, network session, store purchase, or external checkout. A fake client
owns the catalog; the real reflected Kotlin view receives that exact offering.

The normal Flutter plugin still depends on the published Kotlin SDK. Version
`v0.2.7` does not contain the new renderer API, so compile the default dependency
separately to verify graceful capability gating. Do not replace a Maven dependency
with a bare AAR: that discards the per-store variants and transitive dependencies.

## Local renderer publication

Use the Kotlin checkout's own Gradle wrapper. Its Gradle/Android plugin versions
differ from the Flutter example, so an included source build is not required.
Choose a local Maven directory inside the Kotlin build directory and supply it
explicitly; no repository or machine-specific path is committed.

```powershell
Set-Location <KotlinSDK checkout>
$paywallTestRepository = Join-Path (Get-Location) 'sdk/build/paywall-test-maven'
.\gradlew.bat "-Dmaven.repo.local=$paywallTestRepository" `
  '-PVERSION_NAME=0.2.7-beta.999' `
  :sdk:publishReleasePublicationToMavenLocal --offline --no-daemon
```

This publishes locally only. It does not change the source version, Git history,
or any remote repository. The publication must contain `.module`, `.pom`, and its
flavor AARs. The test init script rejects a repository without the metadata files.

## Compile the bridge tests

Use the Flutter example's wrapper and the opt-in test init script. Supply the
same directory used above. Do not set `inappifyKotlinSdkPath` in this mode.

For offline verification across the two Gradle versions, materialize the exact
cached Android test dependencies in a separate local repository. This helper
copies unchanged POMs and their cached transitive
artifacts; it performs no downloads or dependency-version substitutions.

```powershell
Set-Location <FlutterSDK checkout>
$paywallTestCacheRepository = Join-Path (Get-Location) 'build/paywall-test-dependencies'
python android/src/androidTest/cache-test-dependencies.py --repository $paywallTestCacheRepository
```

```powershell
Set-Location <FlutterSDK checkout>/example/android
.\gradlew.bat `
  -I ../../android/src/androidTest/paywall-verification.init.gradle `
  "-PinappifyPaywallTestRepository=$paywallTestRepository" `
  "-PinappifyPaywallTestCacheRepository=$paywallTestCacheRepository" `
  '-PinappifyStore=direct' `
  :inappify_sdk:assembleDebug :inappify_sdk:assembleDebugAndroidTest :inappify_sdk:testDebugUnitTest `
  --offline --no-daemon --max-workers=2
```

The init script substitutes the complete local Maven module only when explicitly
loaded, selects the normal store variant, and adds test-only runner dependencies.
The default plugin dependency and its published variant rules remain unchanged.

To verify the published `v0.2.7` native fallback, use the same init script with
`'-PdisableLocalNativeSubstitution=true'` instead of the native repository
property. Keep the cached-test repository property. This disables only the test
substitution and leaves the plugin's normal published dependency intact. Run
`legacyKotlinFallbackKeepsNativeCatalogGuardAcrossBusyThemeAndIdentity` on that
APK; the three modern renderer cases intentionally require the local native API.

```powershell
.\gradlew.bat `
  -I ../../android/src/androidTest/paywall-verification.init.gradle `
  '-PdisableLocalNativeSubstitution=true' `
  "-PinappifyPaywallTestCacheRepository=$paywallTestCacheRepository" `
  '-PinappifyStore=direct' `
  :inappify_sdk:assembleDebug :inappify_sdk:assembleDebugAndroidTest :inappify_sdk:testDebugUnitTest `
  --offline --no-daemon --max-workers=2 --rerun-tasks '-Pkotlin.incremental=false'
```

When switching native artifacts in the same checkout, add
`--rerun-tasks '-Pkotlin.incremental=false'` to refresh test classes that inline
the native `SDK_VERSION` constant.

## Run on an authorized test device

After selecting the intended test device, run the same command with
`:inappify_sdk:connectedDebugAndroidTest` and
`-Pandroid.testInstrumentationRunnerArguments.class=com.inappify.inappify_sdk.PaywallBridgeInstrumentedTest`.
This step requires an already available device; the harness does not start one.

The tests cover initialization from the native catalog, caller-data isolation,
live theme changes, configuration retention, busy-state controls, original package identifiers and paywall
attribution, restore/link/back events, disposal, stale revision rejection, and
identity changes invalidating old callbacks. They also verify that display events
do not automatically call the client's purchase API.
The published-native fallback case keeps the same native owner guard and proves
that customer changes revoke callbacks even without the modern renderer API.
