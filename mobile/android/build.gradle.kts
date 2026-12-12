allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)

    // file_picker 11.x skips `org.jetbrains.kotlin.android` on AGP >= 9 without checking
    // `android.builtInKotlin=false`, leaving `FilePickerPlugin.kt` uncompiled.
    val builtInKotlinFlag = project.findProperty("android.builtInKotlin")?.toString()
    if (project.name == "file_picker" && builtInKotlinFlag == "false") {
        project.plugins.withId("com.android.library") {
            if (!project.plugins.hasPlugin("org.jetbrains.kotlin.android") &&
                !project.plugins.hasPlugin("kotlin-android")
            ) {
                project.plugins.apply("org.jetbrains.kotlin.android")
                project.tasks.configureEach {
                    if (name.startsWith("compile") && name.endsWith("Kotlin")) {
                        runCatching {
                            val opts = javaClass.getMethod("getCompilerOptions").invoke(this)
                            val jvmProp = opts.javaClass.getMethod("getJvmTarget").invoke(opts)
                            val jvmTargetClass = Class.forName(
                                "org.jetbrains.kotlin.gradle.dsl.JvmTarget",
                                true,
                                opts.javaClass.classLoader,
                            )
                            val jvm17 = jvmTargetClass.getField("JVM_17").get(null)
                            jvmProp.javaClass.getMethod("set", Any::class.java).invoke(jvmProp, jvm17)
                        }
                    }
                }
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
