plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

import java.util.Properties
import java.io.FileInputStream

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")

if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "pw.rustyraven.ghost"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "pw.rustyraven.ghost"
        // The VPN plumbing (foreground service notifications, tun APIs) only
        // needs a modern enough API; 24 keeps a wide device range supported.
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
            keyAlias = keystoreProperties["keyAlias"] as String
            keyPassword = keystoreProperties["keyPassword"] as String
            storeFile = file(keystoreProperties["storeFile"] as String)
            storePassword = keystoreProperties["storePassword"] as String
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }

    packaging {
        jniLibs {
            // libbox.so is a ~100 MB Go shared library per ABI and compresses
            // to roughly one third of that. Legacy packaging stores it
            // compressed in the APK instead of copying it byte-for-byte.
            useLegacyPackaging = true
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

// Optional local libbox AAR (built by tool/build_libbox_android.sh into
// android/app/libs/libbox.aar). The dependency is guarded so the app still
// builds before the AAR exists; LibboxCore.kt binds to the classes
// reflectively at runtime and reports libbox as unavailable without it.
dependencies {
    // ZXing core generates QR PNGs locally before Flutter displays/shares
    // them; scanning happens inside the app through the camera.
    implementation("com.google.zxing:core:3.5.3")
    if (file("libs/libbox.aar").exists()) {
        implementation(files("libs/libbox.aar"))
    }
}
