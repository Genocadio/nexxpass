import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing credentials live in android/key.properties and must never be
// committed. A release build must fail rather than use the debug key.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    FileInputStream(keystorePropertiesFile).use(keystoreProperties::load)
}

val releaseBuildRequested = gradle.startParameter.taskNames.any {
    it.contains("release", ignoreCase = true)
}
if (releaseBuildRequested && !hasReleaseKeystore) {
    throw GradleException(
        "Release signing is not configured. Create android/key.properties and " +
            "provide a real release keystore; debug signing is never used for release builds."
    )
}

if (hasReleaseKeystore) {
    val requiredSigningProperties = listOf("keyAlias", "keyPassword", "storeFile", "storePassword")
    val missingSigningProperties = requiredSigningProperties.filter {
        keystoreProperties.getProperty(it).isNullOrBlank()
    }
    if (missingSigningProperties.isNotEmpty()) {
        throw GradleException(
            "android/key.properties is missing required values: " +
                missingSigningProperties.joinToString(", ")
        )
    }
    val configuredKeystore = file(keystoreProperties.getProperty("storeFile"))
    if (!configuredKeystore.isFile) {
        throw GradleException("Release keystore does not exist: $configuredKeystore")
    }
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
            signingConfig = signingConfigs.getByName("release")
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
    // Background sync (sync/BackgroundSync.kt): wakes a still-running app to
    // push queued edits and pull changes; never runs sync without the app.
    implementation("androidx.work:work-runtime-ktx:2.10.1")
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
    // Deprecated by Google. Only security/LegacyEncryptedPrefs.kt uses it now,
    // to move old data into KeystorePrefs once; drop both together later.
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
    // The real org.json for JVM tests (the android.jar stub throws): the
    // browser allow-list and asset-links parsers are tested on it.
    testImplementation("org.json:json:20240303")
}
