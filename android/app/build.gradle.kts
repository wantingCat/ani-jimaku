import com.android.build.api.dsl.LibraryExtension
import java.security.KeyStore
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Force older plugin subprojects (e.g. file_picker / network_info_plus on android-34, jni on android-35)
// up to compileSdk 36 so checkReleaseAarMetadata against flutter_plugin_android_lifecycle succeeds.
rootProject.subprojects {
    if (name != "app") {
        val enforceMinCompileSdk: Project.() -> Unit = {
            extensions.findByType(LibraryExtension::class.java)?.let { libExt ->
                if ((libExt.compileSdk ?: 0) < 36) {
                    libExt.compileSdk = 36
                }
            }
        }
        if (state.executed) {
            enforceMinCompileSdk()
        } else {
            afterEvaluate { enforceMinCompileSdk() }
        }
    }
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

android {
    namespace = "com.kyomi.kyomi"
    compileSdk = maxOf(flutter.compileSdkVersion, 36)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.kyomi.kyomi"
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = maxOf(flutter.targetSdkVersion, 36)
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
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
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
