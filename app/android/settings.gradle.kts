pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        // 国内镜像放最前（0.87）：plugins.gradle.org 国内 303 且 0 B/s，
        // Gradle 配置阶段会直接挂住（症状像死锁）。阿里云实测约 8 MB/s。
        maven { url = uri("https://maven.aliyun.com/repository/gradle-plugin") }
        maven { url = uri("https://maven.aliyun.com/repository/public") }
        maven { url = uri("https://maven.aliyun.com/repository/google") }
        google()
        // ⚠️ **刻意不写 mavenCentral() / gradlePluginPortal()**（0.87）：
        // 这两个官方源国内分别是 40 KB/s 与 303 卡死，而 Gradle 在多仓库之间
        // 的选取并不总是"第一个能用的" —— 实测配了阿里云在前，它照样去打
        // repo.maven.apache.org，构建表现成"CPU 缓慢递减、几分钟无进展"。
        // 阿里云 public/gradle-plugin 是 Maven Central 与 Plugin Portal 的全量镜像，
        // 实测同文件快 10 倍（371 vs 40 KB/s），所以官方那两条直接不进列表。
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.1.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
}

include(":app")
