plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.wearos.ancsbridge.probe"
    compileSdk = 36
    defaultConfig {
        applicationId = "com.wearos.ancsbridge.probe"
        minSdk = 33
        targetSdk = 35
        versionCode = 1
        versionName = "1"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

androidComponents {
    beforeVariants(selector().withBuildType("release")) { it.enable = false }
}

dependencies {
    implementation("androidx.health:health-services-client:1.1.0")
    implementation("androidx.health.connect:connect-client:1.1.0")
    implementation("com.google.guava:guava:32.0.1-android")
}
