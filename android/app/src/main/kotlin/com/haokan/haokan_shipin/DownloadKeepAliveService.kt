package com.haokan.haokan_shipin

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

class DownloadKeepAliveService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopInternal()
            return START_NOT_STICKY
        }
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: lastTitle
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: lastText
        val progress = intent?.getIntExtra(EXTRA_PROGRESS, lastProgress) ?: lastProgress
        val maxProgress = intent?.getIntExtra(EXTRA_MAX_PROGRESS, lastMax) ?: lastMax
        lastTitle = title
        lastText = text
        lastProgress = progress
        lastMax = maxProgress
        ensureChannel()
        val notification = buildNotification(title, text, progress, maxProgress)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        running = true
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        super.onDestroy()
    }

    private fun stopInternal() {
        running = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "离线缓存",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "缓存进行中时保持下载"
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(
        title: String,
        text: String,
        progress: Int,
        maxProgress: Int,
    ): Notification {
        val launch = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        launch.flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        val pending = PendingIntent.getActivity(
            this,
            0,
            launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder.setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentIntent(pending)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
        if (maxProgress > 0 && progress >= 0) {
            builder.setProgress(maxProgress, progress.coerceIn(0, maxProgress), false)
        } else {
            builder.setProgress(100, 0, true)
        }
        @Suppress("DEPRECATION")
        builder.setSound(null).setVibrate(longArrayOf())
        return builder.build()
    }

    companion object {
        const val CHANNEL_ID = "offline_download"
        const val NOTIFICATION_ID = 24019
        const val ACTION_START = "com.haokan.haokan_shipin.DOWNLOAD_KEEP_ALIVE_START"
        const val ACTION_STOP = "com.haokan.haokan_shipin.DOWNLOAD_KEEP_ALIVE_STOP"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_PROGRESS = "progress"
        const val EXTRA_MAX_PROGRESS = "maxProgress"

        @Volatile
        var running: Boolean = false
            private set

        @Volatile
        private var lastTitle: String = "正在缓存"

        @Volatile
        private var lastText: String = ""

        @Volatile
        private var lastProgress: Int = -1

        @Volatile
        private var lastMax: Int = 100

        fun start(
            context: Context,
            title: String,
            text: String,
            progress: Int,
            maxProgress: Int,
        ) {
            val intent = Intent(context, DownloadKeepAliveService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
                putExtra(EXTRA_PROGRESS, progress)
                putExtra(EXTRA_MAX_PROGRESS, maxProgress)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            if (!running) {
                val manager = context.getSystemService(NotificationManager::class.java)
                manager?.cancel(NOTIFICATION_ID)
                return
            }
            val intent = Intent(context, DownloadKeepAliveService::class.java).apply {
                action = ACTION_STOP
            }
            try {
                context.startService(intent)
            } catch (_: Exception) {
                running = false
            }
        }
    }
}
