# ==============================================================================
# ProGuard / R8 Obfuscation & Shrinking Rules for NexxPass
# ==============================================================================

# 1. Native Methods & Rust FFI Bridge Symbols
# Ensures Java_com_nexxserve_... symbols and JNI methods remain intact.
-keepclasseswithmembernames class * {
    native <methods>;
}

# Retain all NexxPass package classes, JNI callbacks, and Rust FFI bridge
-keep class com.nexxserve.nexxpass.** { *; }
-keepclassmembers class com.nexxserve.nexxpass.** { *; }

# Retain flutter_rust_bridge generated JNI entrypoints and memory free symbols
-keep class com.nexxserve.nexxpass.RustLib* { *; }
-keepclassmembers class com.nexxserve.nexxpass.RustLib* { *; }
-keepclasseswithmembers class * {
    static void frb_initialize_rust(*);
}

# 2. General Reflection & Keep Annotations
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod,Exceptions
-keep @androidx.annotation.Keep class * { *; }
-keepclassmembers class * {
    @androidx.annotation.Keep *;
}

# 3. AndroidX Security & Hardware Keystore
# Protect EncryptedSharedPreferences, MasterKey, and KeyStore wrappers
-keep class androidx.security.crypto.** { *; }
-keepclassmembers class androidx.security.crypto.** { *; }

# 4. AndroidX Biometric Prompt & Fragment Components
-keep class androidx.biometric.** { *; }
-keepclassmembers class androidx.biometric.** { *; }

# 5. AndroidX Credentials & Passkey Providers
-keep class androidx.credentials.** { *; }
-keepclassmembers class androidx.credentials.** { *; }
-keep class androidx.credentials.providerevents.** { *; }

# 6. Android Autofill Framework
-keep class androidx.autofill.** { *; }
-keepclassmembers class androidx.autofill.** { *; }

# 7. Flutter Engine & Plugin Architecture
-keep class io.flutter.** { *; }
-keepclassmembers class io.flutter.** { *; }
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }

# 8. Suppress harmless warnings from optional runtime dependencies
-dontwarn io.flutter.**
-dontwarn androidx.**
-dontwarn com.google.android.material.**
