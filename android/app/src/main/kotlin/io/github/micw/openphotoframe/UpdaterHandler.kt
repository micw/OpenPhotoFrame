package io.github.micw.openphotoframe

import android.app.PendingIntent
import android.app.admin.DevicePolicyManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Handles app self-update via Flutter Method Channel (GitHub releases, opt-in).
 *
 * Uses [PackageInstaller], which covers both cases with a single code path:
 * - As Device Owner the install runs silently (no system dialog).
 * - Otherwise the system shows its install confirmation, which we launch from
 *   the STATUS_PENDING_USER_ACTION callback.
 *
 * On rooted devices with /system/xbin/su, [installApkAsRoot] installs silently
 * without Device Owner.
 */
class UpdaterHandler(private val context: Context) {
    companion object {
        private const val TAG = "UpdaterHandler"
        private const val CHANNEL = "io.github.micw.openphotoframe/updater"
        private const val INSTALL_ACTION = "io.github.micw.openphotoframe.INSTALL_STATUS"
        private const val SU_PATH = "/system/xbin/su"
    }

    private val devicePolicyManager: DevicePolicyManager by lazy {
        context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
    }

    private var statusReceiverRegistered = false

    fun configureChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isDeviceOwner" -> result.success(isDeviceOwner())
                "canInstallAsRoot" -> result.success(File(SU_PATH).exists())
                "getSupportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                "installApkAsRoot" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("INVALID_ARGUMENT", "path is required", null)
                    } else {
                        installApkAsRoot(path, result)
                    }
                }
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("INVALID_ARGUMENT", "path is required", null)
                    } else {
                        installApk(path, result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun isDeviceOwner(): Boolean {
        return try {
            devicePolicyManager.isDeviceOwnerApp(context.packageName)
        } catch (e: Exception) {
            Log.w(TAG, "isDeviceOwner check failed", e)
            false
        }
    }

    private fun installApk(apkPath: String, result: MethodChannel.Result) {
        try {
            val apk = File(apkPath)
            if (!apk.exists()) {
                result.error("FILE_NOT_FOUND", "APK not found: $apkPath", null)
                return
            }

            registerStatusReceiverOnce()

            val installer = context.packageManager.packageInstaller
            val params = PackageInstaller.SessionParams(
                PackageInstaller.SessionParams.MODE_FULL_INSTALL
            )
            val sessionId = installer.createSession(params)
            installer.openSession(sessionId).use { session ->
                session.openWrite("package", 0, apk.length()).use { out ->
                    apk.inputStream().use { input -> input.copyTo(out) }
                    session.fsync(out)
                }

                val intent = Intent(INSTALL_ACTION).setPackage(context.packageName)
                val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val pending = PendingIntent.getBroadcast(context, sessionId, intent, flags)
                session.commit(pending.intentSender)
            }

            Log.i(TAG, "Install session committed (deviceOwner=${isDeviceOwner()})")
            result.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "installApk failed", e)
            result.error("INSTALL_FAILED", e.message, null)
        }
    }

    /**
     * Installs silently with `pm install` as root, for rooted devices that are
     * not Device Owner. On success Android kills this process to replace the
     * package, so the result usually never arrives.
     *
     * The app cannot rely on MY_PACKAGE_REPLACED to restart it: Android
     * force-stops the package during the install, and the broadcast skips
     * stopped packages. So the root shell restarts the app itself. It first
     * moves into the root cpuacct cgroup, because Android kills the app's
     * whole process group (/acct/uid_N/pid_N) when it replaces the package.
     * Output goes to a file, since the pipe to this process breaks when the
     * app dies. `sync` flushes the new package to storage: on the Pexar
     * PX-110, losing power minutes after an install left /data/app empty
     * while the package record still pointed at it.
     */
    private fun installApkAsRoot(apkPath: String, result: MethodChannel.Result) {
        val mainHandler = Handler(Looper.getMainLooper())
        Thread {
            try {
                if (!File(apkPath).exists()) {
                    mainHandler.post { result.error("FILE_NOT_FOUND", "APK not found: $apkPath", null) }
                    return@Thread
                }
                val component = "${context.packageName}/.MainActivity"
                val script = """
                    echo $$ > /acct/cgroup.procs 2>/dev/null
                    log=/data/local/tmp/openphotoframe-update.log
                    /system/bin/pm install -r "$1" > ${'$'}log 2>&1
                    sync
                    if grep -q Success ${'$'}log; then
                        sleep 3
                        /system/bin/am start -n "$2" > /dev/null 2>&1
                    fi
                    cat ${'$'}log
                """.trimIndent()
                val process = ProcessBuilder(SU_PATH, "0", "/system/bin/sh", "-c", script, "sh", apkPath, component)
                    .redirectErrorStream(true)
                    .start()
                val output = process.inputStream.bufferedReader().readText().trim()
                val exitCode = process.waitFor()
                if (exitCode == 0 && output.contains("Success")) {
                    Log.i(TAG, "Root install succeeded")
                    mainHandler.post { result.success(true) }
                } else {
                    Log.e(TAG, "Root install failed (exit $exitCode): $output")
                    mainHandler.post { result.error("INSTALL_FAILED", output, null) }
                }
            } catch (e: Exception) {
                Log.e(TAG, "installApkAsRoot failed", e)
                mainHandler.post { result.error("INSTALL_FAILED", e.message, null) }
            }
        }.start()
    }

    private fun registerStatusReceiverOnce() {
        if (statusReceiverRegistered) return
        statusReceiverRegistered = true

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) {
                when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, -999)) {
                    PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                        @Suppress("DEPRECATION")
                        val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                        confirm?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        if (confirm != null) {
                            context.startActivity(confirm)
                        } else {
                            Log.w(TAG, "Pending user action but no confirm intent")
                        }
                    }
                    PackageInstaller.STATUS_SUCCESS -> Log.i(TAG, "Update installed successfully")
                    else -> Log.w(
                        TAG,
                        "Install status=$status msg=${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}"
                    )
                }
            }
        }

        val filter = IntentFilter(INSTALL_ACTION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(receiver, filter)
        }
    }
}
