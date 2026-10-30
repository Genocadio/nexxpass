# ==============================================================================
# ProGuard / R8 Obfuscation & Shrinking Rules for NexxPass
# ==============================================================================

# 1. Native Methods & Rust FFI Bridge Symbols
# Ensures Java_com_nexxserve_... symbols and JNI methods remain intact.
-keepclasseswithmembernames class * {
    native <methods>;
}

# Retain Android manifest entrypoints while allowing R8 to shrink and obfuscate
# internal helper classes and methods.
-keep class com.nexxserve.nexxpass.MainActivity { *; }
-keep class com.nexxserve.nexxpass.ClipboardClearReceiver { *; }
-keep class com.nexxserve.nexxpass.autofill.NexxPassAutofillService { *; }
-keep class com.nexxserve.nexxpass.autofill.AccessibilityAutofillService { *; }
-keep class com.nexxserve.nexxpass.autofill.AutofillAuthActivity { *; }
-keep class com.nexxserve.nexxpass.autofill.AutofillSearchActivity { *; }
-keep class com.nexxserve.nexxpass.autofill.SaveConfirmActivity { *; }
-keep class com.nexxserve.nexxpass.autofill.SaveFolderActivity { *; }
-keep class com.nexxserve.nexxpass.passkey.NexxPassCredentialProviderService { *; }
-keep class com.nexxserve.nexxpass.passkey.PasskeyTrampolineActivity { *; }
-keep class com.nexxserve.nexxpass.transfer.CredentialExportActivity { *; }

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
