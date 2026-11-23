package com.haokan.haokan_shipin

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class DownloadKeepAliveChannel(private val activity: MainActivity) : MethodChannel.MethodCallHandler {
    private var pendingPermission: MethodChannel.Result? = null

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ensureNotificationPermission" -> ensureNotificationPermission(result)
            "start" -> {
                val title = call.argument<String>("title") ?: "正在缓存"
                val text = call.argument<String>("text") ?: ""
                val progress = call.argument<Int>("progress") ?: -1
                val maxProgress = call.argument<Int>("maxProgress") ?: 100
                try {
                    DownloadKeepAliveService.start(
                        activity.applicationContext,
                        title,
                        text,
                        progress,
                        maxProgress,
                    )
                    result.success(true)
                } catch (error: Exception) {
                    result.error(
                        "keep_alive_start_failed",
                        error.message ?: "无法启动后台缓存",
                        null,
                    )
                }
            }
            "stop" -> {
                DownloadKeepAliveService.stop(activity.applicationContext)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != PERMISSION_REQUEST) return false
        val pending = pendingPermission ?: return true
        pendingPermission = null
        pending.success(grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED)
        return true
    }

    private fun ensureNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        val granted = activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        if (granted) {
            result.success(true)
            return
        }
        val previous = pendingPermission
        pendingPermission = result
        previous?.success(false)
        activity.requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            PERMISSION_REQUEST,
        )
    }

    companion object {
        const val CHANNEL = "haokan_shipin/download_keep_alive"
        const val PERMISSION_REQUEST = 24019
    }
}
