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
        versionCode = 2
        versionName = "0.7.0"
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
}
