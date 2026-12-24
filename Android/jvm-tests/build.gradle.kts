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
            exclude("**/WifiLinkInfo.kt")
        }
    }
}

dependencies {
    testImplementation(kotlin("test"))
    testImplementation("junit:junit:4.13.2")
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }
java { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }

tasks.test {
    useJUnit()
    testLogging { events("passed", "failed"); showStandardStreams = true }
}
