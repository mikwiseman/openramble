import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

val signingProps = Properties()
val signingFile = file("signing.properties")
if (signingFile.exists()) {
    FileInputStream(signingFile).use { signingProps.load(it) }
}

android {
    namespace = "com.waiwai.openramble"
    compileSdk = 36

    defaultConfig {
        applicationId = "is.waiwai.dictation"
        minSdk = 29
        // With target 37 the manifest declares ACCESS_LOCAL_NETWORK. The app asks for it then, see LocalNetwork.kt.
        targetSdk = 36
        versionCode = (project.findProperty("openrambleVersionCode") as String?)?.toIntOrNull() ?: 28
        versionName = (project.findProperty("openrambleVersionName") as String?) ?: "1.14.0"

        // What runs on a phone: SpeedTest.kt says how to start it, scripts/test-android-start.sh asks for
        // PlacedWidget and scripts/test-android-microphone.sh for RealMicrophone. A test build can name only one.
        testInstrumentationRunner = "com.waiwai.openramble.${project.findProperty("openramblePhoneTest") ?: "SpeedTest"}"
        ndk {
            abiFilters += listOf("arm64-v8a", "x86_64")
        }
    }

    signingConfigs {
        create("release") {
            val ksPath = System.getenv("OPENRAMBLE_KEYSTORE")
                ?: signingProps.getProperty("storeFile")
            val ksPass = System.getenv("OPENRAMBLE_KEYSTORE_PASSWORD")
                ?: signingProps.getProperty("storePassword")
            val alias = System.getenv("OPENRAMBLE_KEY_ALIAS")
                ?: signingProps.getProperty("keyAlias")
                ?: "openramble"
            val keyPass = System.getenv("OPENRAMBLE_KEY_PASSWORD")
                ?: signingProps.getProperty("keyPassword")
                ?: ksPass
            if (!ksPath.isNullOrBlank() && file(ksPath).exists()) {
                storeFile = file(ksPath)
                storePassword = ksPass
                keyAlias = alias
                keyPassword = keyPass
            }
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            val rel = signingConfigs.getByName("release")
            if (rel.storeFile != null) {
                signingConfig = rel
            }
        }
        // Android runs a debug build several times slower than what people have, so another one is timed.
        if (project.hasProperty("openrambleSpeed")) {
            create("speed") {
                initWith(getByName("debug"))
                isDebuggable = false
            }
        }
    }
    if (project.hasProperty("openrambleSpeed")) testBuildType = "speed"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    androidResources {
        // Only the app's own languages are packaged (Hebrew under its resource
        // code "iw"), so a device whose first language the app lacks falls
        // through to its next one, not to a library's stray translation.
        localeFilters += listOf(
            "en", "ru", "bg", "hr", "cs", "da", "nl", "et", "fi", "fr", "de", "el", "iw",
            "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "uk",
        )
    }
    bundle {
        // From an App Bundle, Play installs only the device's own languages.
        // The app has its own language choice (on Android 10 to 12 a file Play
        // never sees), so every language travels in the base APK.
        language {
            enableSplit = false
        }
    }
    packaging {
        jniLibs {
            // Uncompressed 16 KB page-aligned native libs for Android 15+ / Google Play.
            useLegacyPackaging = false
        }
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

// StringsTest and LanguageTest read the app's words, its list of languages and
// the text pipeline's phrase lists from the files themselves, so a change to
// any of them runs the tests again.
tasks.withType<Test>().configureEach {
    inputs.dir("src/main/res")
    inputs.file("build.gradle.kts")
    inputs.files(
        "../../../core/ramble-text/src/clean.rs",
        "../../../core/ramble-text/src/lists.rs",
        "../../../core/ramble-text/src/shape.rs",
        "../../../design/motion/golden.json",
        "../../ios/OpenRambleTests/CursorCases.txt",
    )
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2025.04.01")
    implementation(composeBom)
    androidTestImplementation(composeBom)

    implementation("androidx.core:core-ktx:1.16.0")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.9.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.9.0")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.8.1")

    debugImplementation("androidx.compose.ui:ui-tooling")
    debugImplementation("androidx.compose.ui:ui-test-manifest")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")
}
