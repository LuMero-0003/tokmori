import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The release key: storeFile, storePassword, keyAlias and keyPassword, in a
// file that git ignores.
val keyFile = rootProject.file("key.properties")
val key = Properties().apply {
    if (keyFile.exists()) keyFile.inputStream().use { load(it) }
}

// Why there is no signing with it; never says what the file holds.
val keyProblem = if (!keyFile.exists()) {
    "android/key.properties is missing"
} else {
    listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
        .firstOrNull { key.getProperty(it).isNullOrBlank() }
        ?.let { "android/key.properties has no $it" }
        ?: if (file(key.getProperty("storeFile")).isFile) null else "the key store of android/key.properties is not there"
}

// Every task that makes, signs or installs a release package. None goes out
// unsigned or signed with another key: a phone takes no update signed
// differently from the app it has.
val releasePackaging = Regex(
    "(assemble|install|package|bundle|sign|validateSigning)Release(Bundle|UniversalApk)?" +
        "|(makeApkFromBundle|extractApks|extractApksFromBundle|zipApks)ForRelease",
)
gradle.taskGraph.whenReady {
    val release = allTasks.any { it.project == project && releasePackaging.matches(it.name) }
    if (release && keyProblem != null) {
        throw GradleException("A release build needs the signing key: $keyProblem.")
    }
}

android {
    namespace = "io.github.lumero.tokmori"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.lumero.tokmori"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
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
        if (keyProblem == null) {
            create("release") {
                storeFile = file(key.getProperty("storeFile"))
                storePassword = key.getProperty("storePassword")
                keyAlias = key.getProperty("keyAlias")
                keyPassword = key.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
        }
    }
}

// Flutter leaves its own libraries out by --target-platform, but not those of
// the plugins: with only these an x86_64 device would take the app and crash.
val platforms = (findProperty("target-platform") as String?)?.split(",")
if (platforms != null && "android-x64" !in platforms) {
    androidComponents.onVariants { it.packaging.jniLibs.excludes.add("lib/x86_64/**") }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // The QR scanner (ScannerView.kt): no Google services, nothing sent.
    implementation("androidx.camera:camera-camera2:1.6.2")
    implementation("androidx.camera:camera-lifecycle:1.6.2")
    implementation("androidx.camera:camera-view:1.6.2")
    implementation("com.google.zxing:core:3.5.4")
    testImplementation("junit:junit:4.13.2")
    // Reads real JSON where Android's own parser is only a stub.
    testImplementation("com.google.code.gson:gson:2.11.0")
}
