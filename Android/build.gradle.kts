plugins { id("com.android.library") }

// The Kotlin half: HttpURLConnection.
android {
    namespace = "dev.swiftmultiplatform.http"
    compileSdk = 37
    defaultConfig { minSdk = 29; consumerProguardFiles("consumer-rules.pro") }
}
