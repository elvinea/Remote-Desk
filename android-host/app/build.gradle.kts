plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.remotedesk.host"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.remotedesk.host"
        // Android 10+: needed to capture app sound and for the encoder options used.
        minSdk = 29
        targetSdk = 35
        versionCode = 10
        versionName = "0.8.4"
    }

    // A fixed signing key (committed on purpose: it's a debug key, not a secret) so each new
    // build installs over the old one and keeps the box's identity and paired devices.
    signingConfigs {
        getByName("debug") {
            storeFile = rootProject.file("remotedesk-debug.keystore")
            storePassword = "android"
            keyAlias = "remotedesk"
            keyPassword = "android"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    // QR code for pairing
    implementation("com.google.zxing:core:3.5.3")
    // Talks to the box's own ADB service (no PC needed) for control setup and real key presses
    implementation("dev.mobile:dadb:1.2.10")
}
