import java.io.File
import java.util.Properties

plugins {
    id("com.android.application") version "8.11.1"
    id("org.jetbrains.kotlin.android") version "2.0.21"
    id("org.jetbrains.kotlin.plugin.compose") version "2.0.21"
}

android {
    namespace = "ai.pmnotes.farhand.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "ai.pmnotes.farhand.android"
        minSdk = 26
        targetSdk = 36
        // Same rule as the Apple apps: the build number is the commit count (scripts/release-android.sh).
        versionCode = (project.findProperty("farhand.versionCode") as String?)?.toInt() ?: 1
        versionName = (project.findProperty("farhand.versionName") as String?) ?: "0.1.0"
        vectorDrawables.useSupportLibrary = true
        // The build from farhand.pmnotes.ai updates itself; a store build passes -Pfarhand.selfUpdate=false.
        buildConfigField("boolean", "SELF_UPDATE", ((project.findProperty("farhand.selfUpdate") as String?) ?: "true"))
    }

    // The signing key never lives in the repo: scripts/release-android.sh points FARHAND_SIGNING_PROPERTIES at a
    // properties file on BotDisk (storeFile, keyAlias) and passes the password from the login keychain in
    // FARHAND_SIGNING_PASSWORD. Every release must be signed with this same key (android/signing-cert.sha256).
    val signingProps = (System.getenv("FARHAND_SIGNING_PROPERTIES") ?: System.getenv("FARHAND_UPLOAD_PROPERTIES"))?.let { path ->
        Properties().apply { File(path).inputStream().use { load(it) } }
    }
    val signingPassword = System.getenv("FARHAND_SIGNING_PASSWORD")
    signingConfigs {
        if (signingProps != null) create("release") {
            storeFile = file(signingProps.getProperty("storeFile"))
            storePassword = signingPassword ?: signingProps.getProperty("storePassword")
            keyAlias = signingProps.getProperty("keyAlias")
            keyPassword = signingPassword ?: signingProps.getProperty("keyPassword")
        }
    }

    buildTypes {
        release {
            if (signingProps != null) signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        // Google Play: the release build without the website's self-updater (Play updates the app, and its policy
        // doesn't allow REQUEST_INSTALL_PACKAGES for this). src/play/AndroidManifest.xml drops the permissions and
        // the installer receiver. `./gradlew :app:bundlePlay` (scripts/release-android.sh PLAY=1).
        create("play") {
            initWith(getByName("release"))
            matchingFallbacks += "release"
            buildConfigField("boolean", "SELF_UPDATE", "false")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true; buildConfig = true }
    packaging { resources.excludes += "/META-INF/{AL2.0,LGPL2.1}" }
}

dependencies {
    implementation(project(":core"))
    implementation(platform("androidx.compose:compose-bom:2024.12.01"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.navigation:navigation-compose:2.8.5")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.biometric:biometric:1.1.0")
    // biometric 1.1.0 drags in fragment 1.2.5, whose FragmentActivity rejects the Activity Result API's request codes
    // (crash on Scan Code and Send Files); a current fragment fixes it.
    implementation("androidx.fragment:fragment-ktx:1.8.5")
    implementation("androidx.core:core-splashscreen:1.0.1")
    // WebRTC for Android (Apache-2.0 build of libwebrtc), pinned exactly like the Apple apps' pins.
    implementation("io.github.webrtc-sdk:android:150.7871.10")
    // QR scanning for pairing (Apache-2.0; no Google Play services needed).
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    debugImplementation("androidx.compose.ui:ui-tooling")
}
