import org.gradle.api.DefaultTask
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.Optional
import org.gradle.api.tasks.OutputDirectory
import org.gradle.api.tasks.TaskAction
import org.gradle.process.ExecOperations
import java.io.File
import javax.inject.Inject

plugins {
    id("opencode.android.library")
}

abstract class RustClientCoreLibsTask : DefaultTask() {
    @get:Inject
    abstract val execOperations: ExecOperations

    @get:Input
    @get:Optional
    abstract val clientCoreDir: Property<String>

    @get:Input
    abstract val devMode: Property<Boolean>

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @TaskAction
    fun syncLibs() {
        val outDir = outputDir.get().asFile
        outDir.deleteRecursively()
        outDir.mkdirs()

        val repoPath = clientCoreDir.orNull?.takeIf { it.isNotBlank() } ?: return
        val repoDir = File(repoPath)
        if (!repoDir.isDirectory) return

        val isDev = devMode.get()
        val sourceDir = File(repoDir, if (isDev) "target/android/jniLibs-dev" else "target/android/jniLibs")
        val requiredLib = File(sourceDir, "arm64-v8a/libopencode_core.so")

        if (!requiredLib.isFile) {
            val buildScript = File(repoDir, "scripts/build-android-libs.sh")
            if (!buildScript.isFile) return
            execOperations.exec {
                workingDir = repoDir
                if (isDev) {
                    commandLine("bash", buildScript.absolutePath, "--dev")
                } else {
                    commandLine("bash", buildScript.absolutePath)
                }
            }
        }

        if (sourceDir.isDirectory) {
            sourceDir.copyRecursively(outDir, overwrite = true)
        }
    }
}

val resolvedClientCoreDir = providers.environmentVariable("CLIENT_CORE_RS_DIR")
    .orElse(
        providers.provider {
            val sibling = project.projectDir.resolve("../../../client-core-rs").canonicalFile
            if (sibling.isDirectory) sibling.absolutePath else ""
        },
    )

val rustClientCoreLibsDev = tasks.register<RustClientCoreLibsTask>("rustClientCoreLibsDev") {
    clientCoreDir.set(resolvedClientCoreDir)
    devMode.set(true)
    outputDir.set(layout.buildDirectory.dir("generated/rustJniLibs/debug"))
}

val rustClientCoreLibsRelease = tasks.register<RustClientCoreLibsTask>("rustClientCoreLibsRelease") {
    clientCoreDir.set(resolvedClientCoreDir)
    devMode.set(false)
    outputDir.set(layout.buildDirectory.dir("generated/rustJniLibs/release"))
}

android {
    namespace = "ai.opencode.server"
    defaultConfig {
        consumerProguardFiles("consumer-rules.pro")
    }
    // Shared test support (WireFixture, the network block's guard plugin) for modules above.
    testFixtures { enable = true }
}

androidComponents {
    onVariants { variant ->
        val taskProvider = if (variant.buildType == "release") {
            rustClientCoreLibsRelease
        } else {
            rustClientCoreLibsDev
        }
        variant.sources.jniLibs?.addGeneratedSourceDirectory(
            taskProvider,
            RustClientCoreLibsTask::outputDir,
        )
    }
}

tasks.withType<Test>().configureEach {
    val nativeLibDir = providers.gradleProperty("opencode.nativeLibDir")
        .orElse(providers.systemProperty("opencode.nativeLibDir"))
        .orNull
        ?.takeIf { it.isNotBlank() }
    val explicitLibraryPath = providers.systemProperty("java.library.path")
        .orNull
        ?.takeIf { it.isNotBlank() }
    if (nativeLibDir != null) {
        systemProperty(
            "java.library.path",
            if (explicitLibraryPath != null) "$nativeLibDir:$explicitLibraryPath" else nativeLibDir,
        )
    } else if (explicitLibraryPath != null) {
        systemProperty("java.library.path", explicitLibraryPath)
    }
    providers.gradleProperty("opencode.requireNativeCore")
        .orElse(providers.systemProperty("opencode.requireNativeCore"))
        .orNull
        ?.takeIf { it.isNotBlank() }
        ?.let { systemProperty("opencode.requireNativeCore", it) }
}

dependencies {
    api(project(":core"))
    api(libs.okhttp)
    implementation(libs.okhttp.sse)
    testImplementation(libs.okhttp.mockwebserver)
    testFixturesApi(testFixtures(project(":core")))
}
