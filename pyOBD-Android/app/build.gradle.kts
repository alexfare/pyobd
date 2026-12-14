plugins {
    id("com.android.application") version "9.5.3"
}

android {
    namespace = "com.farebros.pyobd"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.farebros.pyobd"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"
    }
}
