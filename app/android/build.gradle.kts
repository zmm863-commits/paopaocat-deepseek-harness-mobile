allprojects {
    repositories {
        // 国内镜像放最前（0.87）：Flutter 的插件子项目（:file_picker 这些）走的就是
        // 这张列表，官方 repo.maven.apache.org 国内实测约 2 KB/s —— 构建表现为
        // "CPU 缓慢递减、gradle-home 不涨、daemon 日志十几分钟不动"，看着像死锁，
        // 其实是网络卡死。阿里云实测约 8 MB/s。官方仓库留在后面作兜底。
        maven { url = uri("https://maven.aliyun.com/repository/public") }
        maven { url = uri("https://maven.aliyun.com/repository/google") }
        google()
        // 不写 mavenCentral()：理由见 settings.gradle.kts 同名注释（官方源国内 40 KB/s）。
        // 免装 Shizuku 那条路要用 libadb-android（adb 协议 + 无线调试配对），
        // 它只发在 JitPack 上。双许可 GPL-3.0 / Apache-2.0，我们按 Apache-2.0 用。
        maven { url = uri("https://jitpack.io") }
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
// ⚠️ 2026-10-19：`file_picker` 插件自己按 **android-34** 编译，而它依赖的
// `flutter_plugin_android_lifecycle` 要求 compileSdk **>= 36** → 构建直接挂在
// `:file_picker:checkReleaseAarMetadata`（"requires ... compile against version 36"）。
// 这是插件源码里 build.gradle 定的，改不了；标准解法是在根 Gradle 里把所有
// Android 子项目的 compileSdk 统一抬高。
//
// ⚠️ 位置很重要：**必须在 `evaluationDependsOn(":app")` 之前**注册 afterEvaluate，
//    否则报 `Cannot run Project.afterEvaluate(Action) when the project is already evaluated`。
subprojects {
    afterEvaluate {
        val androidExt = extensions.findByName("android")
        if (androidExt is com.android.build.gradle.BaseExtension) {
            androidExt.compileSdkVersion(36)
        }
    }
}

subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
