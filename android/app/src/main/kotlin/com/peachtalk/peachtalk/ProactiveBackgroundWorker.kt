package com.peachtalk.peachtalk

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.work.Worker
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class ProactiveBackgroundWorker(appContext: Context, params: WorkerParameters) :
    Worker(appContext, params) {
    override fun doWork(): Result {
        if (MainActivity.isForeground) return Result.success()
        val latch = CountDownLatch(1)
        var engine: FlutterEngine? = null
        try {
            Handler(Looper.getMainLooper()).post {
                try {
                    val loader = FlutterInjector.instance().flutterLoader()
                    loader.startInitialization(applicationContext)
                    loader.ensureInitializationComplete(applicationContext, null)
                    engine = FlutterEngine(applicationContext)
                    val currentEngine = engine ?: return@post
                    PeachTalkNotifications.registerNotificationChannel(
                        applicationContext, currentEngine.dartExecutor.binaryMessenger, null,
                    )
                    MethodChannel(
                        currentEngine.dartExecutor.binaryMessenger, "com.peachtalk/background",
                    ).setMethodCallHandler { call, result ->
                        if (call.method == "complete") {
                            latch.countDown()
                            result.success(null)
                        } else result.notImplemented()
                    }
                    currentEngine.dartExecutor.executeDartEntrypoint(
                        DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "proactiveBackgroundMain"),
                    )
                } catch (_: Throwable) {
                    latch.countDown()
                }
            }
            latch.await(50, TimeUnit.SECONDS)
        } finally {
            val currentEngine = engine
            if (currentEngine != null) {
                Handler(Looper.getMainLooper()).post { currentEngine.destroy() }
            }
        }
        return Result.success()
    }
}
