import java.security.KeyStore
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

android {
    namespace = "com.kyomi.kyomi"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.kyomi.kyomi"
        minSdk = maxOf(flutter.minSdkVersion, 21)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                val ksFile = file(keystoreProperties.getProperty("storeFile"))
                val ksPass = keystoreProperties.getProperty("storePassword")
                val kPass = keystoreProperties.getProperty("keyPassword") ?: ksPass
                val configuredAlias = keystoreProperties.getProperty("keyAlias") ?: "kyomi"

                val ks = KeyStore.getInstance(ksFile, ksPass.toCharArray())
                val resolvedAlias = if (ks.containsAlias(configuredAlias)) {
                    configuredAlias
                } else {
                    ks.aliases().nextElement()
                }

                storeFile = ksFile
                storePassword = ksPass
                keyAlias = resolvedAlias
                keyPassword = kPass
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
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

flutter {
    source = "../.."
}
