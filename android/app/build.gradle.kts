import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "app.yejian.ink_reader"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "app.yejian.ink_reader"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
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

// Flutter sets the compiler entry point when it registers the variant tasks.
afterEvaluate {
    tasks.withType<com.flutter.gradle.tasks.FlutterTask>().configureEach {
        if (name == "compileFlutterBuildRelease") {
            val starter = rootProject.file("../tool/release_frontend.dart")
            inputs.file(starter)
            frontendServerStarterPath = starter.absolutePath
        }
    }
}

// Check the signed APKs before Flutter copies them to outputs/flutter-apk.
val verifyReleaseApkPaths by tasks.registering {
    dependsOn("packageRelease")
    val output = layout.buildDirectory.dir("outputs/apk/release")
    doLast {
        val apks = output.get().asFile.listFiles().orEmpty().filter { it.extension == "apk" }
        check(apks.isNotEmpty()) { "No release APK found for the path check" }
        val paths = listOf("/Users/", "/home/", "\\Users\\", "/.dart_tool/flutter_build/")
        for (apk in apks) {
            ZipFile(apk).use { zip ->
                for (entry in zip.entries()) {
                    val content = zip.getInputStream(entry).use { it.readBytes().toString(Charsets.ISO_8859_1) }
                    check(paths.none { it in content }) {
                        "Local build path in ${apk.name}: ${entry.name}. Do not distribute this APK."
                    }
                }
            }
        }
    }
}

tasks.matching { it.name == "assembleRelease" }.configureEach {
    dependsOn(verifyReleaseApkPaths)
}
