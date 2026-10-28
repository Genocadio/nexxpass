import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing. Real credentials live in android/key.properties (never
// committed — see .gitignore and README). When it is absent the release build
// falls back to the debug key so local `--release` builds still work; such an
// APK is for development only and must never be distributed.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.nexxserve.nexxpass"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.nexxserve.nexxpass"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (hasReleaseKeystore) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            // Prefer the real release keystore; fall back to the debug key only
            // when key.properties is missing (local development).
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Biometric prompt + FragmentActivity support (Task 3).
    implementation("androidx.biometric:biometric:1.1.0")
    // AppCompat AlertDialog + themed contexts for the autofill prompt dialogs
    // (the autofill activities run under the legacy Theme.Translucent; without
    // this their dialogs and text fields render in the old black-and-white
    // Holo style).
    implementation("androidx.appcompat:appcompat:1.7.0")
    // Material Components: the unlock popup shown over other apps
    // (autofill fill, autofill save, passkey ceremony) uses
    // MaterialAlertDialogBuilder so it matches the app's Material 3 look
    // instead of the dated AppCompat alert.
    implementation("com.google.android.material:material:1.12.0")
    // Android Autofill Inline Suggestions (Keyboard strip).
    implementation("androidx.autofill:autofill:1.1.0")
    // EncryptedSharedPreferences for securing pending autofill saves at rest.
    implementation("androidx.security:security-crypto:1.1.0-alpha06")
    // Credential Provider framework (passkeys, Android 14+): the provider
    // service, entry builders and PendingIntentHandler the passkey plumbing
    // relies on. Version pinned to match the reference implementation.
    implementation("androidx.credentials:credentials:1.6.0")
    // Credential Transfer API (CXP/CXF, Android 8+ per the framework docs):
    // exporter registration (`registerExport`) and the system-mediated
    // import (`ProviderEventsManager.importCredentials`) that move
    // credentials between installed password managers.
    // NB: the Maven group really is `androidx.credentials.providerevents`
    // (double segment) — the developer guide's `androidx.credentials:...`
    // snippet does not resolve.
    implementation("androidx.credentials.providerevents:providerevents:1.0.0-beta01")
    // The API artifact above is only interfaces: `getBestAvailableProvider`
    // reads the app's merged manifest for a service carrying the
    // `PROVIDER_EVENTS_API_PROVIDER_KEY` meta-data and instantiates the
    // class it names. Without this implementation artifact that lookup
    // returns null and every call fails with "no provider dependencies
    // found" on *every* device — the concrete backend for the events API.
    implementation("androidx.credentials.providerevents:providerevents-play-services:1.0.0-beta01")

    // JVM unit tests for pure-Kotlin security helpers (autofill launch guard).
    testImplementation("junit:junit:4.13.2")
}

