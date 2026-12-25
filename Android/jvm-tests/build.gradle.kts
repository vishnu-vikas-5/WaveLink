plugins {
    kotlin("jvm") version "1.9.24"
}

repositories { mavenCentral() }

val appSrc = "../app/src/main/java/com/vishnu/vtransfer"

sourceSets {
    main {
        kotlin {
            // Only files that import nothing from android.* belong here.
            srcDir("$appSrc/speedtest")
            srcDir("$appSrc/v2")
            srcDir("$appSrc/networking")
            exclude("**/WifiLinkInfo.kt")
            exclude("**/Android*.kt", "**/DeviceNameProvider.kt")
            exclude("**/android/**")
        }
    }
}

dependencies {
    // org.json ships with Android; on the plain JVM it comes from Maven.
    implementation("org.json:json:20240303")
    testImplementation(kotlin("test"))
    testImplementation("junit:junit:4.13.2")
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }
java { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }

tasks.test {
    useJUnit()
    systemProperty("wavelink.vectors", file("../../protocol/test-vectors").absolutePath)
    systemProperty("wavelink.webpage", file("../../webpage").absolutePath)
    systemProperty("wavelink.rustcli", file("../../Windows/target/release/wavelink-cli").absolutePath)
    maxHeapSize = "2g"
    testLogging { events("passed", "failed"); showStandardStreams = true }
}
