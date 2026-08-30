# Keep ML Kit Barcode Scanning
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.** { *; }

# Keep OkHttp
-keepclassmembers class okhttp3.internal.publicsuffix.PublicSuffixDatabase {
    public static *** get();
}
-dontwarn okhttp3.internal.platform.**
