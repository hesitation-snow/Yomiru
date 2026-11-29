import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val sideBySideRelease =
    providers.gradleProperty("sideBySideRelease").orNull == "true" ||
        System.getenv("LKAPP_SIDE_BY_SIDE_RELEASE") == "true"
val sideBySideDebug = System.getenv("YOMIRU_SIDE_BY_SIDE_DEBUG") == "true"
val isolatedDeviceSmoke = System.getenv("YOMIRU_DEVICE_SMOKE") == "true"
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "moe.yutro.yomiru"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "moe.yutro.yomiru"
        minSdk = 24
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String?
            keyPassword = keystoreProperties["keyPassword"] as String?
            storeFile = keystoreProperties["storeFile"]?.let { file(it) }
            storePassword = keystoreProperties["storePassword"] as String?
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
            if (keystorePropertiesFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
            if (sideBySideRelease) applicationIdSuffix = ".release"
        }
        debug {
            if (isolatedDeviceSmoke) applicationIdSuffix = ".smoketest"
            else if (sideBySideDebug) applicationIdSuffix = ".debug"
        }
    }
}

if (!keystorePropertiesFile.exists()) {
    tasks.matching { it.name == "assembleRelease" || it.name == "bundleRelease" }
        .configureEach {
            doFirst {
                throw GradleException(
                    "Missing android/key.properties; configure a release keystore before building a release APK.")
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
