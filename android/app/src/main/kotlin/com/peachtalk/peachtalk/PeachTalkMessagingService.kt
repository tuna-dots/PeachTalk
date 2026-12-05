package com.peachtalk.peachtalk

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

class PeachTalkMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        getSharedPreferences("peachtalk_push", MODE_PRIVATE)
            .edit()
            .putString("fcm_token", token)
            .apply()
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val data = message.data
        val type = data["type"] ?: return
        val studentId = data["studentId"] ?: return

        if (type == "read") {
            PeachTalkNotifications.cancelNotification(applicationContext, studentId)
            return
        }

        if (type == "message") {
            if (MainActivity.isForeground && MainActivity.activeStudentId == studentId) return

            val title = data["title"]?.takeIf { it.isNotBlank() } ?: "PeachTalk"
            val body = data["body"] ?: ""
            PeachTalkNotifications.showNotification(applicationContext, title, body, studentId)
        }
    }
}
