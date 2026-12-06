package com.peachtalk.peachtalk

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var voiceAudioEngine: AndroidVoiceAudioEngine? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        voiceAudioEngine = AndroidVoiceAudioEngine(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )

        PeachTalkNotifications.registerNotificationChannel(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
            this,
        )
        PeachTalkNotifications.scheduleBackgroundWork(this)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        voiceAudioEngine?.onRequestPermissionsResult(requestCode, grantResults)
    }

    @Deprecated("Deprecated in Android")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        voiceAudioEngine?.onActivityResult(requestCode, resultCode, data)
    }

    override fun onResume() {
        super.onResume()
        isForeground = true
    }

    override fun onPause() {
        isForeground = false
        super.onPause()
    }

    override fun onDestroy() {
        voiceAudioEngine?.dispose()
        voiceAudioEngine = null
        super.onDestroy()
    }

    companion object {
        @Volatile
        var isForeground = false

        @Volatile
        var activeStudentId: String? = null
    }
}
