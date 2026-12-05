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
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.TimeUnit

object PeachTalkNotifications {
    private const val CHANNEL_ID = "peachtalk_proactive"
    private const val PERMISSION_REQUEST_CODE = 1001
    private const val WORK_NAME = "peachtalk_proactive_bg"
    private const val STACK_PREFERENCES = "peachtalk_notif_stack"
    private const val GROUP_KEY = "com.peachtalk.MESSAGES"
    private const val SUMMARY_ID = 0x50540001
    private const val DUPLICATE_WINDOW_MS = 30_000L
    private const val MAX_STACK_SIZE = 8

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

        val notificationId = studentId.hashCode()
        val preferences = context.getSharedPreferences(STACK_PREFERENCES, Context.MODE_PRIVATE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            manager.activeNotifications.none { it.id == notificationId }
        ) {
            preferences.edit().remove(studentId).apply()
        }
        val now = System.currentTimeMillis()
        val stack = try {
            JSONArray(preferences.getString(studentId, null) ?: "[]")
        } catch (_: Throwable) {
            JSONArray()
        }
        val incomingLines = body.split('\n')
            .map(String::trim)
            .filter(String::isNotEmpty)
            .ifEmpty { listOf(body.trim()) }
        for (line in incomingLines) {
            val last = stack.optJSONObject(stack.length() - 1)
            val isDuplicate = last?.optString("m") == line &&
                now - last.optLong("t", 0L) <= DUPLICATE_WINDOW_MS
            if (!isDuplicate) {
                stack.put(JSONObject().put("t", now).put("m", line))
            }
        }
        val trimmedStack = JSONArray()
        val firstKeptIndex = (stack.length() - MAX_STACK_SIZE).coerceAtLeast(0)
        for (index in firstKeptIndex until stack.length()) {
            trimmedStack.put(stack.getJSONObject(index))
        }
        preferences.edit().putString(studentId, trimmedStack.toString()).apply()
        val lines = (0 until trimmedStack.length()).map {
            trimmedStack.getJSONObject(it).optString("m")
        }

        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            context, notificationId, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else Notification.Builder(context)
        val style = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val user = android.app.Person.Builder().setName("선생님").build()
            val sender = android.app.Person.Builder().setName(title).build()
            Notification.MessagingStyle(user).also { messagingStyle ->
                for (index in 0 until trimmedStack.length()) {
                    val entry = trimmedStack.getJSONObject(index)
                    messagingStyle.addMessage(
                        entry.optString("m"), entry.optLong("t", now), sender,
                    )
                }
            }
        } else {
            Notification.InboxStyle().setBigContentTitle(title).also { inboxStyle ->
                lines.forEach(inboxStyle::addLine)
            }
        }
        manager.notify(notificationId, builder
            .setSmallIcon(R.drawable.ic_notification)
            .setColor(0xFFFA7A9B.toInt())
            .setContentTitle(title)
            .setContentText(lines.lastOrNull().orEmpty())
            .setStyle(style)
            .setGroup(GROUP_KEY)
            .setNumber(lines.size)
            .setOnlyAlertOnce(false)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build())

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val count = manager.activeNotifications.count { it.id != SUMMARY_ID }
            if (count >= 2) {
                val summaryBuilder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Notification.Builder(context, CHANNEL_ID)
                } else Notification.Builder(context)
                manager.notify(SUMMARY_ID, summaryBuilder
                    .setSmallIcon(R.drawable.ic_notification)
                    .setColor(0xFFFA7A9B.toInt())
                    .setContentTitle("PeachTalk")
                    .setContentText("새 메시지 ${count}건")
                    .setStyle(Notification.InboxStyle()
                        .setBigContentTitle("PeachTalk")
                        .setSummaryText("새 메시지 ${count}건"))
                    .setGroup(GROUP_KEY)
                    .setGroupSummary(true)
                    .setOnlyAlertOnce(true)
                    .setAutoCancel(true)
                    .setContentIntent(pendingIntent)
                    .build())
            }
        }
    }

    fun cancelNotification(context: Context, studentId: String) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        context.getSharedPreferences(STACK_PREFERENCES, Context.MODE_PRIVATE)
            .edit().remove(studentId).apply()
        manager.cancel(studentId.hashCode())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            manager.activeNotifications.count { it.id != SUMMARY_ID } <= 1
        ) {
            manager.cancel(SUMMARY_ID)
        }
    }

    fun cancelAllNotifications(context: Context) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        context.getSharedPreferences(STACK_PREFERENCES, Context.MODE_PRIVATE).edit().clear().apply()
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
