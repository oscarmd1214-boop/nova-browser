import java.util.Properties

plugins { id("com.android.application") }

val signingDir = rootProject.file("signing")
val keyProps = Properties().apply { val f = File(signingDir, "keystore.properties"); if (f.exists()) f.inputStream().use { load(it) } }

android {
    namespace = "app.nova.browser"
    compileSdk = 37
    defaultConfig {
        applicationId = "app.nova.browser"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "1.0.0"
    }
    signingConfigs {
        if (keyProps.isNotEmpty()) create("release") {
            storeFile = File(signingDir, keyProps.getProperty("storeFile"))
            storePassword = keyProps.getProperty("storePassword")
            keyAlias = keyProps.getProperty("keyAlias")
            keyPassword = keyProps.getProperty("keyPassword")
        }
    }
    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = if (keyProps.isNotEmpty()) signingConfigs.getByName("release") else signingConfigs.getByName("debug")
        }
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    androidResources { noCompress += listOf("json", "bin") }
}

dependencies {
    implementation("androidx.core:core-ktx:1.19.1")
    implementation("androidx.activity:activity:1.13.0")
    implementation("androidx.webkit:webkit:1.14.0")
}
