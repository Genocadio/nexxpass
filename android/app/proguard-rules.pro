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
# MasterKey, EncryptedSharedPreferences, and AndroidX libraries already bundle
# their own consumer ProGuard rules; keep only reflection-loaded Tink primitives.
-keep class com.google.crypto.tink.** { *; }

# 4. Flutter Engine & Plugin Architecture
# Retain @Keep-annotated and JNI-facing Flutter engine classes while allowing R8
# to shrink unused internal helpers in androidx.biometric / credentials / autofill.
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.JNI* { *; }

# 8. Suppress harmless warnings from optional runtime dependencies
-dontwarn io.flutter.**
-dontwarn androidx.**
-dontwarn com.google.android.material.**
