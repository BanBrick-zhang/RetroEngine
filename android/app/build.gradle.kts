plugins {
    id("com.android.application")
    // Flutter Gradle 插件必须在 Android / Kotlin 插件之后应用。
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.retroengine.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.retroengine.app"
        // 加密存储（EncryptedSharedPreferences）要求 API 23+；从 24 起覆盖更完整。
        minSdk = 24
        // Google Play 2026 年的目标 API 要求为 Android 16（API 36）。
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // 第三方 AAR（如 androidx.datastore）会自带多架构 so，
        // 这里限定只打 arm64-v8a，保证产物是纯 arm64 包。
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    buildTypes {
        release {
            // TODO: 换成自己的正式签名配置。
            // 目前用 debug 签名，保证 `flutter run --release` 可运行。
            signingConfig = signingConfigs.getByName("debug")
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