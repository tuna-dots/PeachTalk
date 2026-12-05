package com.peachtalk.peachtalk

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        PeachTalkNotifications.registerNotificationChannel(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
            this,
        )
        PeachTalkNotifications.scheduleBackgroundWork(this)
    }

    override fun onResume() {
        super.onResume()
        isForeground = true
    }

    override fun onPause() {
        isForeground = false
        super.onPause()
    }

    companion object {
        @Volatile
        var isForeground = false

        @Volatile
        var activeStudentId: String? = null
    }
}
