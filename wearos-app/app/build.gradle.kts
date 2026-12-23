plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("com.google.devtools.ksp")
}

android {
    namespace = "com.wearos.ancsbridge"
    compileSdk = 36 // connect-client 1.1.0 requires compiling against API 36+

    defaultConfig {
        applicationId = "com.wearos.ancsbridge"
        minSdk = 33 // Wear OS 4
        targetSdk = 35
        versionCode = 5
        versionName = "2.2.0"
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    testOptions {
        // Pure-JVM unit tests: android.util.Log calls become no-ops instead of
        // throwing "not mocked" (upstream's DataSourceAssembler tests hit Log.d).
        unitTests.isReturnDefaultValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
    }

}

ksp {
    arg("room.schemaLocation", "$projectDir/schemas")
}

// The shared vectors live outside src/test. Include them in Gradle's test cache key.
tasks.withType<Test>().configureEach {
    inputs.files(rootProject.fileTree("../docs/health/fixtures") { include("*.json") })
        .withPathSensitivity(PathSensitivity.RELATIVE)
    inputs.files(fileTree("schemas") { include("**/*.json") })
        .withPathSensitivity(PathSensitivity.RELATIVE)
}

dependencies {
    implementation("androidx.room:room-runtime:2.6.1")
    implementation("androidx.room:room-ktx:2.6.1")
    ksp("androidx.room:room-compiler:2.6.1")
    // Wear OS
    implementation("androidx.wear.tiles:tiles:1.6.2")
    implementation("androidx.wear.protolayout:protolayout-material3:1.4.2")
    implementation("androidx.wear.watchface:watchface-complications-data-source:1.2.1")
    implementation("com.google.android.gms:play-services-wearable:18.2.0")
    // Ongoing activity chip on the watch face for a call in progress
    implementation("androidx.wear:wear-ongoing:1.0.0")

    // Compose for Wear OS
    implementation(platform("androidx.compose:compose-bom:2026.03.00"))
    implementation("androidx.wear.compose:compose-material3:1.6.2")
    implementation("androidx.wear.compose:compose-foundation:1.6.2")
    implementation("androidx.wear.compose:compose-navigation3:1.6.2")
    implementation("androidx.wear.compose:compose-ui-tooling:1.6.2")
    implementation("androidx.navigation3:navigation3-ui:1.2.2")
    implementation("androidx.navigation3:navigation3-runtime:1.2.2")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    debugImplementation("androidx.compose.ui:ui-tooling")

    // Activity + Lifecycle
    implementation("androidx.activity:activity-compose:1.9.3")
    // play-services-basement drags in fragment 1.1.0; registerForActivityResult needs >= 1.3.0
    // (lintVitalRelease fails the release build otherwise)
    implementation("androidx.fragment:fragment:1.8.5")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.10.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.10.0")
    implementation("androidx.lifecycle:lifecycle-service:2.8.7")

    // Health bridge: passive HR/steps (Health Services) + sleep/workouts (Health Connect)
    implementation("androidx.health:health-services-client:1.1.0")
    implementation("androidx.health.connect:connect-client:1.1.0")
    // health-services-client declares guava runtime-scope only; referencing
    // ListenableFuture return types (clearPassiveListenerCallbackAsync) needs it
    // on the compile classpath. Version matches the health-services POM.
    implementation("com.google.guava:guava:32.0.1-android")

    // Coroutines
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.9.0")

    // Media3 session — exposes the iPhone's playback (AMS) to the watch's media controls
    implementation("androidx.media3:media3-session:1.5.1")

    // Core
    implementation("androidx.core:core-ktx:1.15.0")

    // Testing
    testImplementation("junit:junit:4.13.2")
    // Exercise the Room migration against an isolated, in-memory SQLite database.
    testImplementation("org.xerial:sqlite-jdbc:3.41.2.2")
    // Android's org.json implementation for Room metadata round trips on the JVM.
    testImplementation("com.vaadin.external.google:android-json:0.0.20131108.vaadin1")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.9.0")
}
