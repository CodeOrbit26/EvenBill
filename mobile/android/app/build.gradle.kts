import java.io.File
import java.io.FileInputStream
import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
var releaseSigningError: String? = null
var releaseStoreFile: File? = null

if (!keystorePropertiesFile.exists()) {
    releaseSigningError =
        "Missing Android release signing config at ${keystorePropertiesFile.absolutePath}. " +
            "Create key.properties referencing your upload keystore before building a release APK/AAB."
} else {
    FileInputStream(keystorePropertiesFile).use { stream ->
        keystoreProperties.load(stream)
    }
    val requiredKeys = listOf("storePassword", "keyPassword", "keyAlias", "storeFile")
    val missingKeys = requiredKeys.filter {
        keystoreProperties.getProperty(it)?.trim().isNullOrEmpty()
    }
    if (missingKeys.isNotEmpty()) {
        releaseSigningError =
            "Android release signing config in key.properties is missing required key(s): ${missingKeys.joinToString(", ")}."
    } else {
        val rawStoreFile = keystoreProperties.getProperty("storeFile").trim()
        val expandedPath = if (rawStoreFile.startsWith("~/")) {
            File(System.getProperty("user.home"), rawStoreFile.removePrefix("~/")).path
        } else {
            rawStoreFile
        }
        val candidate = File(expandedPath)
        val resolved = if (candidate.isAbsolute) candidate else rootProject.file(expandedPath)
        if (!resolved.isFile) {
            releaseSigningError =
                "Configured release keystore file does not exist: ${resolved.absolutePath}."
        } else {
            releaseStoreFile = resolved
        }
    }
}

android {
    namespace = "com.evenbill.evenbill"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.evenbill.evenbill"
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseSigningError == null && releaseStoreFile != null) {
            create("release") {
                storeFile = releaseStoreFile
                storePassword = keystoreProperties.getProperty("storePassword").trim()
                keyAlias = keystoreProperties.getProperty("keyAlias").trim()
                keyPassword = keystoreProperties.getProperty("keyPassword").trim()
            }
        }
    }

    buildTypes {
        getByName("debug") {
            signingConfig = signingConfigs.getByName("debug")
        }
        getByName("release") {
            // Release builds must use the upload keystore and never silently fall back to debug signing.
            signingConfig = signingConfigs.findByName("release")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

gradle.taskGraph.whenReady {
    val err = releaseSigningError
    if (err != null) {
        val runsReleaseTask = allTasks.any { task ->
            task.project == project &&
                (task.name.contains("Release", ignoreCase = false) ||
                    task.name.equals("bundle", ignoreCase = true) ||
                    task.name.equals("assemble", ignoreCase = true))
        }
        if (runsReleaseTask) {
            throw GradleException(err)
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}

// Enable Google Services / Firebase native config automatically once google-services.json is added.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}
