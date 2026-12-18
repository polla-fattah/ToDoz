import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing. The key lives outside git: android/key.properties (see key.properties.example) names the
// keystore and its passwords. With no such file a release build is signed with the debug key, so
// `flutter run --release` still works on a developer machine, but that build must never be published.
// With the file present it must be complete: a mistake stops the build instead of quietly using the debug key.
val keyPropertiesFile = rootProject.file("key.properties")
val keyProperties = Properties()
if (keyPropertiesFile.exists()) keyPropertiesFile.inputStream().use { keyProperties.load(it) }

fun signingValue(name: String): String =
    keyProperties.getProperty(name)?.trim()?.takeIf { it.isNotEmpty() }
        ?: throw GradleException("android/key.properties is missing \"$name\" (see android/key.properties.example)")

android {
    namespace = "com.taskflow.taskflow"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Needed by flutter_local_notifications for scheduled reminders on older Android.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        // The permanent name of the app on Google Play and on every phone. The Kotlin package (namespace above)
        // stays com.taskflow.taskflow: it is only the code's folder name and is unrelated to this.
        applicationId = "dev.polla.todoz"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keyPropertiesFile.exists()) {
            create("release") {
                val store = rootProject.file(signingValue("storeFile")) // absolute, or relative to the android folder
                if (!store.exists()) throw GradleException("The keystore in android/key.properties was not found: $store")
                storeFile = store
                storePassword = signingValue("storePassword")
                keyAlias = signingValue("keyAlias")
                keyPassword = signingValue("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keyPropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                logger.warn("WARNING: android/key.properties not found: this release build is signed with the DEBUG key. Do not publish it.")
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // The biometric prompt (app lock) needs the AppCompat themes the activity uses.
    implementation("androidx.appcompat:appcompat:1.7.0")
}

flutter {
    source = "../.."
}
