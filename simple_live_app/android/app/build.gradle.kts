import java.util.Properties
import java.io.FileInputStream
import org.gradle.api.tasks.Copy

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.xycz.simple_live"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications 19.5.0 需要，不改变现有 Java / AGP 版本。
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.xycz.simple_live"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }


    signingConfigs {
        // 没有 android/key.properties（本地开发、或 CI 未配置签名 secrets）时不注册 release 签名，
        // 构建照常进行（退回默认 debug 签名），不会因为 as String 抛 null 崩溃。
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = keystoreProperties["storeFile"]?.let { file(it) }
                storePassword = keystoreProperties["storePassword"] as String
                isV1SigningEnabled = true
                isV2SigningEnabled = true
            }
        }
    }

    buildTypes {
        release {
            // 有 key.properties 就用 release 签名，否则退回默认（debug）签名
            if (keystorePropertiesFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                // Default file with automatically generated optimization rules.
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    testImplementation("junit:junit:4.13.2")
}

flutter {
    source = "../.."
}

tasks.withType<Copy>().configureEach {
    if (name.startsWith("copyFlutterAssets")) {
        doLast {
            val flutterAssets = destinationDir.resolve("flutter_assets")
            val emojiFont = flutterAssets.resolve(
                "packages/canvas_danmaku/fonts/NotoColorEmoji.ttf"
            )
            val fontManifest = flutterAssets.resolve("FontManifest.json")

            if (emojiFont.exists()) {
                emojiFont.delete()
            }
            if (fontManifest.exists()) {
                @Suppress("UNCHECKED_CAST")
                val fonts = groovy.json.JsonSlurper().parse(fontManifest)
                    as List<Map<String, Any?>>
                val filteredFonts = fonts.filterNot {
                    it["family"] == "packages/canvas_danmaku/LiveEmoji"
                }
                fontManifest.writeText(groovy.json.JsonOutput.toJson(filteredFonts))
            }
        }
    }
}
