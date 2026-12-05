-keep class * extends androidx.room.RoomDatabase { *; }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }
-keep class * extends androidx.work.ListenableWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep class com.peachtalk.peachtalk.ProactiveBackgroundWorker { *; }
-keep class androidx.work.** { *; }
-keep class com.peachtalk.peachtalk.PeachTalkMessagingService { *; }
-keep class com.google.firebase.messaging.** { *; }
