import java.util.Properties

// ============ 版本号唯一来源（工程文档 §2）============
val appVersionName = "1.10.0"
val appVersionCode = 32
// ====================================================

plugins {
    id("com.android.application")   // AGP 9 内置 Kotlin 支持，不再应用 kotlin-android
}

// R5：正式发布签名（keystore/keystore.properties 本地保留，不入库；缺失时回退 debug 签名保证可构建）
val keystorePropsFile = rootProject.file("keystore/keystore.properties")
val keystoreProps = Properties().apply {
    if (keystorePropsFile.exists()) keystorePropsFile.inputStream().use { load(it) }
}

android {
    namespace = "com.kmlens.app"
    compileSdk = 36

    defaultConfig {
        applicationId = "io.github.kmlens"   // D16：随 GitHub 发布改为 github 命名空间；namespace（源码包）保持 com.kmlens.app 不变
        minSdk = 24
        targetSdk = 36
        versionCode = appVersionCode
        versionName = appVersionName
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    // R5：正式发布签名配置（见文件头 keystoreProps）
    signingConfigs {
        if (keystorePropsFile.exists()) {
            create("release") {
                storeFile = rootProject.file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false        // R1 不开混淆；R8 keep 规则随 JS 桥（R2）落地
            signingConfig = signingConfigs.getByName(
                if (keystorePropsFile.exists()) "release" else "debug"
            )
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        // R9 规范（用户约定）：仪器测试只测正式版——debug 变体同样用正式签名，
        // 使 app-debug.apk 与 app-debug-androidTest.apk 同签名，可直接对已装的正式包跑仪器测试，
        // 不再 debug/正式签名来回卸装。keystore 缺失时回退 debug 签名保证可构建。
        debug {
            if (keystorePropsFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    packaging { resources.excludes += "META-INF/*.md" }
}

dependencies {
    implementation(project(":domain"))
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("androidx.webkit:webkit:1.11.0")
    implementation("androidx.activity:activity-ktx:1.9.3")

    androidTestImplementation("androidx.test:core-ktx:1.6.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test:rules:1.6.1")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.6.1")
}

val releaseApk = layout.buildDirectory.file("outputs/apk/release/app-release.apk")

// UTP 常驻服务会持续持有 utp.0.log.lck，状态跟踪无法哈希；仪器冒烟强制每次执行
tasks.matching { it.name.endsWith("connectedDebugAndroidTest") || it.name.endsWith("connectedAndroidTest") }
    .configureEach { doNotTrackState("UTP lock file churn") }

// ============ verifyReleaseBudget（决策 D10：APK ≤ 8MB）============
val verifyReleaseBudget = tasks.register("verifyReleaseBudget") {
    group = "verification"
    description = "Release APK 包体预算门禁 (<=8MB)"
    dependsOn("assembleRelease")
    doLast {
        val apk = releaseApk.get().asFile
        if (!apk.exists()) throw GradleException("未找到 release APK: $apk")
        val limit = 8L * 1024 * 1024
        val size = apk.length()
        println("verifyReleaseBudget: ${apk.name} = ${"%.2f".format(size / 1024.0 / 1024)} MB / 8 MB")
        if (size > limit) throw GradleException("包体超预算：$apk")
    }
}
tasks.named("check") { dependsOn(verifyReleaseBudget) }

// ============ stageRelease：产物唯一出口 dist/（决策 D4/D5）============
val stageRelease = tasks.register<Copy>("stageRelease") {
    group = "build"
    description = "assemble + 预算校验 + 规范命名 → dist/，并清理旧包"
    dependsOn(verifyReleaseBudget)
    from(releaseApk)
    rename { "kmlens-release-$appVersionName.apk" }
    into(rootProject.layout.projectDirectory.dir("dist"))
    doLast {
        val dist = rootProject.layout.projectDirectory.dir("dist").asFile
        dist.listFiles { f: java.io.File -> f.isFile && f.name.endsWith(".apk") }
            ?.filter { it.name != "kmlens-release-$appVersionName.apk" }
            ?.forEach { it.delete() }
    }
}
