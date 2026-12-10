plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// Remote Desk TV: a small helper that downloads IPTV *inside* the VPN for Remote Desk Host.
// It's a separate app on purpose: Surfshark's Bypasser works per app, and Remote Desk Host
// has to bypass the VPN (to be reachable from the phone) while TV downloads must not.
android {
    namespace = "com.remotedesk.tv"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.remotedesk.tv"
        minSdk = 29
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }

    // Same key as Remote Desk Host, so only these two apps can talk to each other.
    signingConfigs {
        getByName("debug") {
            storeFile = rootProject.file("remotedesk-debug.keystore")
            storePassword = "android"
            keyAlias = "remotedesk"
            keyPassword = "android"
        }
    }

    buildTypes {
        release { isMinifyEnabled = false }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions { jvmTarget = "17" }
}
