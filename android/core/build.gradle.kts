plugins {
    id("org.jetbrains.kotlin.jvm") version "2.0.21"
    id("com.google.protobuf") version "0.9.4"
}

kotlin { jvmToolchain(21) }

// One contract for every client: the protos and test vectors live in /protocol.
sourceSets {
    main { proto { srcDir("../../protocol/proto") } }
}

dependencies {
    api("com.google.protobuf:protobuf-javalite:4.28.3")
    api("com.squareup.okhttp3:okhttp:4.12.0")
    // Ed25519 and X25519 work on every Android version (the platform has them only from API 33).
    api("org.bouncycastle:bcprov-jdk18on:1.78.1")
    api("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.9.0")
    implementation("org.json:json:20240303")

    testImplementation(kotlin("test"))
}

protobuf {
    protoc { artifact = "com.google.protobuf:protoc:4.28.3" }
    generateProtoTasks { all().forEach { it.builtins { getByName("java") { option("lite") } } } }
}

tasks.test { useJUnitPlatform() }
