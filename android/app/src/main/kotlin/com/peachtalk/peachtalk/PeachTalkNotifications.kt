package com.peachtalk.peachtalk

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit

object PeachTalkNotifications {
    private const val CHANNEL_ID = "peachtalk_proactive"
    private const val PERMISSION_REQUEST_CODE = 1001
    private const val WORK_NAME = "peachtalk_proactive_bg"

    fun showNotification(context: Context, title: String, body: String, studentId: String) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "학생 선톡 알림", NotificationManager.IMPORTANCE_HIGH),
            )
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) return

        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else Notification.Builder(context)
        manager.notify(
            studentId.hashCode(),
            builder.setSmallIcon(R.drawable.ic_notification)
                .setColor(0xFFFA7A9B.toInt())
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build(),
        )
    }

    fun cancelNotification(context: Context, studentId: String) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(studentId.hashCode())
    }

    fun cancelAllNotifications(context: Context) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancelAll()
    }

    fun scheduleBackgroundWork(context: Context) {
        val request = PeriodicWorkRequestBuilder<ProactiveBackgroundWorker>(15, TimeUnit.MINUTES)
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .build()
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            WORK_NAME, ExistingPeriodicWorkPolicy.KEEP, request,
        )
    }

    fun cancelBackgroundWork(context: Context) {
        WorkManager.getInstance(context).cancelUniqueWork(WORK_NAME)
    }

    fun registerNotificationChannel(context: Context, messenger: BinaryMessenger, activity: Activity?) {
        MethodChannel(messenger, "com.peachtalk/notifications").setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val granted = ContextCompat.checkSelfPermission(
                            context, Manifest.permission.POST_NOTIFICATIONS,
                        ) == PackageManager.PERMISSION_GRANTED
                        if (!granted && activity != null) {
                            ActivityCompat.requestPermissions(
                                activity, arrayOf(Manifest.permission.POST_NOTIFICATIONS), PERMISSION_REQUEST_CODE,
                            )
                        }
                        result.success(granted)
                    } else result.success(true)
                }
                "showNotification" -> {
                    showNotification(
                        context,
                        call.argument<String>("title") ?: "PeachTalk",
                        call.argument<String>("body") ?: "",
                        call.argument<String>("studentId") ?: "",
                    )
                    result.success(null)
                }
                "cancelNotification" -> {
                    call.argument<String>("studentId")?.let { cancelNotification(context, it) }
                    result.success(null)
                }
                "cancelAllNotifications" -> {
                    cancelAllNotifications(context)
                    result.success(null)
                }
                "setActiveStudentId" -> {
                    MainActivity.activeStudentId = call.argument<String>("studentId")
                    result.success(null)
                }
                "getFcmToken" -> {
                    try {
                        FirebaseMessaging.getInstance().token
                            .addOnSuccessListener { result.success(it) }
                            .addOnFailureListener { result.success(null) }
                    } catch (_: Throwable) {
                        result.success(null)
                    }
                }
                "scheduleBackgroundWork" -> { scheduleBackgroundWork(context); result.success(null) }
                "cancelBackgroundWork" -> { cancelBackgroundWork(context); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }
}
