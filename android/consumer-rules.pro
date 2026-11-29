# Optional public renderer APIs are resolved reflectively so older native SDKs remain supported.
# Missing optional classes are allowed; no commerce implementation or private state is retained.
-keep class com.inappify.sdk.InappifyPaywall {
    public static *** createView(...);
    public static *** createPackageView(...);
    public static final int SCHEMA_VERSION;
    public static final int RENDERER_VERSION;
}
-keep class com.inappify.sdk.InappifyPaywallView {
    public void release();
    public boolean handleBack();
    public void setPurchaseState(boolean, boolean);
    public void setColorScheme(com.inappify.sdk.InappifyPaywallColorScheme);
    public boolean isUsingFallback();
}
-keep class com.inappify.sdk.InappifyPaywallTypography {
    public <init>(...);
}
-keep enum com.inappify.sdk.InappifyPaywallColorScheme {
    public static **[] values();
    public static ** valueOf(java.lang.String);
    public static final ** SYSTEM;
    public static final ** LIGHT;
    public static final ** DARK;
}
