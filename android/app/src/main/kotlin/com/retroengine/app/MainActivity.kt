package com.retroengine.app

import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.savedeck.toolkit/permission"
        private const val LAUNCHER_CHANNEL = "com.savedeck.toolkit/launcher"
        private const val RETROARCH_ACTIVITY =
            "com.retroarch.browser.retroactivity.RetroActivityFuture"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openAllFilesAccessSettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
                                intent.data = Uri.parse("package:$packageName")
                                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                            } else {
                                val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                intent.data = Uri.parse("package:$packageName")
                                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "hasAllFilesAccess" -> {
                        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            Environment.isExternalStorageManager()
                        } else {
                            // API 30 以下不存在 MANAGE_EXTERNAL_STORAGE，交由 Dart 侧
                            // 处理传统的 READ/WRITE_EXTERNAL_STORAGE 权限，避免误报"已有权限"。
                            false
                        }
                        result.success(granted)
                    }
                    // 供 Dart 侧判断是否需要申请传统存储权限（API 30+ 已不适用）。
                    "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LAUNCHER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listApps" -> {
                        try {
                            result.success(listLaunchableApps())
                        } catch (e: Exception) {
                            result.error("list_failed", e.message, null)
                        }
                    }
                    "launch" -> {
                        try {
                            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                            result.success(launchApp(args))
                        } catch (e: Exception) {
                            result.error("launch_failed", e.message ?: e.javaClass.simpleName, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun listLaunchableApps(): List<Map<String, String>> {
        val pm = packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        @Suppress("DEPRECATION")
        val resolved = pm.queryIntentActivities(intent, 0)
        val apps = LinkedHashMap<String, Map<String, String>>()
        for (info in resolved) {
            val pkg = info.activityInfo?.packageName ?: continue
            if (pkg == packageName) continue
            if (apps.containsKey(pkg)) continue
            val label = try {
                info.loadLabel(pm).toString()
            } catch (e: Exception) {
                pkg
            }
            apps[pkg] = mapOf("package" to pkg, "label" to label)
        }
        return apps.values.toList()
    }

    /**
     * 启动游戏，返回 `{direct: bool}`：
     * - true：ROM 已交给模拟器，正常情况下会直接进入游戏；
     * - false：目标应用不支持直接加载，只打开了主界面。
     *
     * 启动方式按 [mode]（Dart 侧传来的小写标识）分派。旧配置里可能还留着
     * ACTION_VIEW，这里对 AetherSX2 系应用自动改用专用启动方式。
     */
    private fun launchApp(args: Map<*, *>): Map<String, Any?> {
        val pkg = (args["package"] as? String)?.trim()
            ?: throw IllegalArgumentException("缺少目标应用包名")
        val mode = (args["mode"] as? String ?: "app").lowercase(Locale.ROOT)
        val activity = (args["activity"] as? String)?.trim().orEmpty()
        val filePath = (args["filePath"] as? String)?.trim()
        val mime = (args["mime"] as? String)?.takeIf { it.isNotBlank() } ?: "*/*"
        val core = (args["core"] as? String)?.trim().orEmpty()
        val cores = (args["cores"] as? List<*>)?.filterIsInstance<String>().orEmpty()
        val pm = packageManager

        val launchIntent = pm.getLaunchIntentForPackage(pkg)
            ?: throw IllegalStateException("应用未安装或没有启动入口")

        fun openMainScreen(): Map<String, Any?> {
            launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(launchIntent)
            return mapOf("direct" to false)
        }

        val rom = if (mode != "app" && !filePath.isNullOrBlank()) File(filePath) else null
        if (rom == null) return openMainScreen()
        if (!rom.exists()) {
            throw IllegalArgumentException("游戏文件不存在：${rom.absolutePath}")
        }

        // 依次尝试可用的启动方式；显式组件或 intent-filter 不匹配时跳过，
        // 而不是把“打不开游戏”当成成功。
        val builders = ArrayList<() -> LaunchAttempt>()
        when (mode) {
            "retroarch" -> builders.add { buildRetroArchIntent(pkg, activity, rom, core, cores) }
            "aethersx2" -> builders.add { buildAetherSx2Intent(pkg, activity, rom) }
            else -> {
                if (isAetherSx2Package(pkg)) {
                    builders.add { buildAetherSx2Intent(pkg, activity, rom) }
                }
                builders.add {
                    LaunchAttempt(
                        Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(contentUri(rom), mime)
                            setPackage(pkg)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        },
                        direct = true
                    )
                }
            }
        }

        for (build in builders) {
            val attempt = try {
                build()
            } catch (e: Exception) {
                continue
            }
            val intent = attempt.intent
            if (pm.resolveActivity(intent, 0) == null) continue
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                startActivity(intent)
                return mapOf("direct" to attempt.direct)
            } catch (e: Exception) {
                // 目标应用拒绝该 intent（未导出/权限不足等），继续尝试下一种。
            }
        }
        return openMainScreen()
    }

    /** 一种启动尝试：[direct] 表示该方式是否真的把 ROM 交给了模拟器。 */
    private class LaunchAttempt(val intent: Intent, val direct: Boolean)

    private fun isAetherSx2Package(pkg: String): Boolean =
        pkg == "xyz.aethersx2.android" || pkg == "org.pcsx2.pcsx2"

    /**
     * AetherSX2 / PCSX2 Android：EmulationActivity 通过 `bootPath` 字符串 extra
     * 接收 ROM。参照 Pegasus 等成熟前端验证过的命令，这里必须传**纯文件系统
     * 绝对路径**（如 /storage/emulated/0/ROM/PS2/game.iso），既不能加 file://
     * 前缀，也不能用 content:// 文档 URI——模拟器只会把 extra 原样当作路径打开，
     * 带上 URI 前缀时无法还原成真实路径，表现为黑屏或停在 BIOS 引导界面。
     * 配合 CLEAR_TASK/CLEAR_TOP/NO_HISTORY 重建任务栈。
     */
    private fun buildAetherSx2Intent(pkg: String, activity: String, rom: File): LaunchAttempt {
        val targetActivity = activity.ifEmpty {
            findEmulationActivity(pkg) ?: "$pkg.EmulationActivity"
        }
        val intent = Intent(Intent.ACTION_MAIN).apply {
            component = ComponentName(pkg, targetActivity)
            // 直接传绝对路径字符串，不要包成 Uri。
            putExtra("bootPath", rom.absolutePath)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
            addFlags(Intent.FLAG_ACTIVITY_NO_HISTORY)
        }
        return LaunchAttempt(intent, direct = true)
    }

    /** 在该应用内查找名为 *EmulationActivity 的 Activity（不同分支类名略有差异）。 */
    private fun findEmulationActivity(pkg: String): String? {
        return try {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(pkg, PackageManager.GET_ACTIVITIES)
                .activities
                ?.mapNotNull { it.name }
                ?.firstOrNull { it.substringAfterLast('.').endsWith("EmulationActivity") }
        } catch (e: Exception) {
            null
        }
    }

    /**
     * RetroArch：RetroActivityFuture 通过 ROM / LIBRETRO / CONFIGFILE 三个
     * extra 接收内容。自 2025 年夜行版起，外部启动必须在 LIBRETRO 里给出核心
     * 的**完整绝对路径**（见 libretro/RetroArch#17433），只传核心文件名会出现
     * “path is not set” 致命错误并黑屏退回主菜单。
     */
    private fun buildRetroArchIntent(
        pkg: String,
        activity: String,
        rom: File,
        core: String,
        cores: List<String>
    ): LaunchAttempt {
        val dataDir = File(packageManager.getApplicationInfo(pkg, 0).dataDir)
        val corePath = resolveRetroArchCore(pkg, dataDir, core, cores)
        // CONFIGFILE 固定指向外部私有目录下的 retroarch.cfg（每个 RetroArch
        // 变体各自独立），仅在文件确实存在时才传。
        val configFile = File(externalFilesRoot(pkg), "retroarch.cfg")

        val intent = Intent(Intent.ACTION_MAIN).apply {
            component = ComponentName(pkg, activity.ifEmpty { RETROARCH_ACTIVITY })
            putExtra("ROM", rom.absolutePath)
            corePath?.let { putExtra("LIBRETRO", it) }
            if (configFile.isFile) {
                putExtra("CONFIGFILE", configFile.absolutePath)
            }
            // 注意：不要加 QUITFOCUS。它会让 RetroArch 在加载内容后立即退出当前
            // 会话，全新启动时表现为黑屏；成熟前端均不使用该 extra。
        }
        // 只要能给出核心完整路径就算“已把 ROM 交给模拟器”。
        return LaunchAttempt(intent, direct = corePath != null)
    }

    /**
     * 按「配置的核心 -> 平台推荐核心」顺序解析出核心的完整绝对路径。
     *
     * 关键：Android 11+ 的分区存储让本应用无法用 [File.isFile] 探测 RetroArch
     * 私有目录 /data/user/0/<pkg>/cores 下的文件（探测恒为 false），但 RetroArch
     * 自己能正常读取该目录。因此对内部 dataDir 直接拼出规范路径返回，不做存在性
     * 检查；只有外部共享存储上的核心目录才真正校验文件是否存在。
     */
    private fun resolveRetroArchCore(
        pkg: String,
        dataDir: File,
        core: String,
        cores: List<String>
    ): String? {
        val externalRoot =
            "${Environment.getExternalStorageDirectory().absolutePath}/Android/data/$pkg"
        // 外部共享存储上的核心目录，本应用持有 MANAGE_EXTERNAL_STORAGE，可真实校验。
        val externalCoreDirs = listOf(
            File(externalRoot, "cores"),
            File(externalFilesRoot(pkg), "cores")
        )
        // RetroArch 私有核心目录的规范位置（运行时由 RetroArch 自身读取）。
        val internalCoreDir = File(dataDir, "cores")

        for (raw in (listOf(core) + cores).map { it.trim() }.filter { it.isNotEmpty() }) {
            // 已经是绝对路径：能访问就校验，访问不到的私有路径直接信任返回。
            if (raw.startsWith("/")) {
                val f = File(raw)
                if (f.isFile || !f.canRead()) return raw
                continue
            }
            // 同时兼容完整文件名（mgba_libretro_android.so）和裸核心名（mgba），
            // 后者按 RetroArch Android 的命名规则补成 <name>_libretro_android.so。
            val names = linkedSetOf(raw)
            if (!raw.endsWith(".so")) {
                names.add("${raw}_libretro_android.so")
            }
            for (name in names) {
                // 优先返回外部共享存储上确实存在的核心。
                for (dir in externalCoreDirs) {
                    val file = File(dir, name)
                    if (file.isFile) return file.absolutePath
                }
                // 回退到内部私有目录的规范完整路径，交给 RetroArch 自行加载。
                return File(internalCoreDir, name).absolutePath
            }
        }
        return null
    }

    /** 目标应用的外部私有目录：/storage/emulated/0/Android/data/<pkg>/files */
    private fun externalFilesRoot(pkg: String): String =
        "${Environment.getExternalStorageDirectory().absolutePath}/Android/data/$pkg/files"

    private fun contentUri(file: File): Uri {
        return try {
            FileProvider.getUriForFile(
                applicationContext,
                "$packageName.fileprovider",
                file
            )
        } catch (e: IllegalArgumentException) {
            throw IllegalStateException("无法把游戏文件共享给模拟器：${e.message}")
        }
    }
}