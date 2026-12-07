plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

// Set these in gradle.properties or on the command line:
//   ./gradlew :app:assembleDebug -PTAPLOGIN_LINK_HOST=links.example.com
val linkHost = (findProperty("TAPLOGIN_LINK_HOST") as String?)?.lowercase() ?: "taplogin.example.com"
val appId = (findProperty("TAPLOGIN_APPLICATION_ID") as String?) ?: "com.taplogin.android"

android {
    namespace = "com.taplogin.android"
    compileSdk = 35

    defaultConfig {
        applicationId = appId
        minSdk = 28 // Android 9: framework BiometricPrompt, StrongBox, ChaCha20-Poly1305
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
        manifestPlaceholders["linkHost"] = linkHost
        buildConfigField("String", "TAPLOGIN_LINK_HOST", "\"$linkHost\"")
    }

    signingConfigs {
        // A fixed debug key shipped with the project, so every debug APK (from
        // your computer or from the cloud build) has the same signature and
        // installs as an update over the last one. It is for testing only;
        // never publish an app signed with it.
        getByName("debug") {
            storeFile = file("debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(project(":core"))

    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation(platform("androidx.compose:compose-bom:2024.12.01"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.compose.ui:ui-tooling-preview")
    debugImplementation("androidx.compose.ui:ui-tooling")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")

    // QR scanning for pairing (ZXing; no Google Play services needed).
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
}
