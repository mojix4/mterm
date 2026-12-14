package com.mojix.mterm

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.IBinder

/**
 * Foreground service with a persistent "N SSH sessions active" notification.
 * While it runs Android keeps MTerm's process (and its sockets) alive in the
 * background. The notification opens the app; its Disconnect action closes
 * every session (MainActivity forwards it to Dart) and stops the service.
 */
class SessionService : Service() {
    companion object {
        const val CHANNEL = "mterm_sessions"
        const val ACTION_DISCONNECT = "com.mojix.mterm.DISCONNECT_ALL"
        const val NOTIFICATION_ID = 1
        var onDisconnectAll: (() -> Unit)? = null

        /** True while the service is in the foreground. */
        @Volatile
        var running = false

        /**
         * Updates the text of the running service's notification (session
         * count changed) without starting the service again: Android 12+
         * refuses foreground-service starts from the background.
         */
        fun update(context: Context, count: Int, text: String) {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            nm.notify(NOTIFICATION_ID, build(context, count, text))
        }

        private fun build(context: Context, count: Int, text: String): Notification {
            val nm = context.getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= 26 && nm != null && nm.getNotificationChannel(CHANNEL) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL, "SSH sessions", NotificationManager.IMPORTANCE_LOW)
                )
            }
            val pf = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val open = PendingIntent.getActivity(
                context, 0,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), pf
            )
            val stop = PendingIntent.getService(
                context, 1, Intent(context, SessionService::class.java).setAction(ACTION_DISCONNECT), pf
            )
            val title = if (count == 1) "1 SSH session active" else "$count SSH sessions active"
            val b = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(context, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            val icon: Icon? = null
            return b.setContentTitle(title)
                .setContentText(text)
                .setSmallIcon(android.R.drawable.stat_sys_upload_done)
                .setOngoing(true)
                .setContentIntent(open)
                .addAction(Notification.Action.Builder(icon, "Disconnect", stop).build())
                .build()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_DISCONNECT) {
            onDisconnectAll?.invoke()
            stopForegroundCompat()
            stopSelf()
            return START_NOT_STICKY
        }
        val count = intent?.getIntExtra("count", 1) ?: 1
        val text = intent?.getStringExtra("text") ?: ""
        val n = build(this, count, text)
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
        running = true
        return START_NOT_STICKY
    }

    // The app was swiped away from recents: the Flutter engine and its SSH
    // sockets are gone, so the notification must go too.
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopForegroundCompat()
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    private fun stopForegroundCompat() {
        running = false
        if (Build.VERSION.SDK_INT >= 24) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    override fun onDestroy() {
        running = false
        stopForegroundCompat()
        super.onDestroy()
    }
}
