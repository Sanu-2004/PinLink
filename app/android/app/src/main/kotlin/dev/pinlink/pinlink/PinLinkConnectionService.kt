package dev.pinlink.phaseonecheck

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.util.Log

class PinLinkConnectionService : Service() {
    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP || !PinLinkRuntime.enabled(this) ||
            !PinLinkRuntime.allowed(this)
        ) {
            PinLinkRuntime.disable(this)
            return START_NOT_STICKY
        }

        try {
            val notification = notification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (error: RuntimeException) {
            Log.w("PinLinkBackground", "Could not start Bluetooth foreground service.", error)
            PinLinkRuntime.disable(this)
            return START_NOT_STICKY
        }
        PinLinkRuntime.serviceState(this, true)
        PinLinkRuntime.engine(this)
        return START_STICKY
    }

    override fun onDestroy() {
        PinLinkRuntime.serviceState(this, false)
        super.onDestroy()
    }

    private fun notification(): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "Background Bluetooth", NotificationManager.IMPORTANCE_LOW),
            )
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val stop = PendingIntent.getService(
            this, 0, Intent(this, PinLinkConnectionService::class.java).setAction(STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return builder
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentTitle("PinLink background reconnect")
            .setContentText("Ready to reconnect to your remembered controller.")
            .setContentIntent(open)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(null, "Turn off", stop).build())
            .build()
    }

    private companion object {
        const val STOP = "dev.pinlink.STOP_BACKGROUND_CONNECTION"
        const val CHANNEL = "pinlink_bluetooth"
        const val NOTIFICATION_ID = 721
    }
}

class PinLinkBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED &&
            intent.action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) return
        if (PinLinkRuntime.enabled(context) && PinLinkRuntime.allowed(context)) {
            try {
                PinLinkRuntime.start(context)
            } catch (error: RuntimeException) {
                Log.w("PinLinkBackground", "Android deferred background reconnect.", error)
            }
        }
    }
}
