package com.peachtalk.peachtalk

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.ArrayDeque
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.ZipInputStream
import kotlin.concurrent.thread
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

class AndroidVoiceAudioEngine(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private val audioManager = activity.getSystemService(Activity.AUDIO_SERVICE) as AudioManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private val playbackQueue = LinkedBlockingQueue<PlaybackItem>()
    private val sessionRunning = AtomicBoolean(false)
    private val captureEnabled = AtomicBoolean(false)

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var speakerphone = false

    @Volatile
    private var micMuted = false

    @Volatile
    private var bargeInEnabled = false

    @Volatile
    private var sensitivity = 0.5

    @Volatile
    private var silenceEndMs = 700

    @Volatile
    private var isPlaying = false

    @Volatile
    private var playbackLevel = 0.0

    private var audioRecord: AudioRecord? = null
    private var audioTrack: AudioTrack? = null
    private var echoCanceler: AcousticEchoCanceler? = null
    private var noiseSuppressor: NoiseSuppressor? = null
    private var captureThread: Thread? = null
    private var playbackThread: Thread? = null
    private var pendingStart: PendingStart? = null
    private var pendingImportResult: MethodChannel.Result? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var speechResult: MethodChannel.Result? = null
    private var restoreCaptureAfterRecognition = false

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startSession" -> handleStartSession(call, result)
            "setSpeakerphone" -> {
                speakerphone = call.argument<Boolean>("enabled") ?: false
                val outputName = applyAudioRouting()
                emitSessionInfo(outputName)
                result.success(outputName)
            }
            "setMicMuted" -> {
                micMuted = call.argument<Boolean>("muted") ?: false
                result.success(null)
            }
            "updateConfig" -> {
                bargeInEnabled = call.argument<Boolean>("bargeInEnabled") ?: bargeInEnabled
                sensitivity = (call.argument<Number>("sensitivity")?.toDouble() ?: sensitivity).coerceIn(0.0, 1.0)
                silenceEndMs = max(0, call.argument<Number>("silenceEndMs")?.toInt() ?: silenceEndMs)
                result.success(null)
            }
            "pushPcm" -> {
                val bytes = call.argument<ByteArray>("bytes")
                if (bytes == null) {
                    result.error("INVALID_ARGUMENT", "PCM bytes are required.", null)
                } else {
                    playbackQueue.offer(PlaybackItem.PcmChunk(bytes.copyOf()))
                    result.success(null)
                }
            }
            "finishPlayback" -> {
                playbackQueue.offer(PlaybackItem.EndOfStream)
                result.success(null)
            }
            "stopPlayback" -> {
                stopPlaybackInternal()
                result.success(null)
            }
            "stopSession" -> {
                stopSessionInternal()
                result.success(null)
            }
            "listAudioDevices" -> result.success(listAudioDevices())
            "getAndroidVoiceDirs" -> result.success(getAndroidVoiceDirs())
            "importVoicePackModule" -> beginVoicePackImport(result)
            "clearVoicePackModule" -> result.success(clearVoicePackModule())
            "recognizeNativeSpeech" -> recognizeNativeSpeech(result)
            "unprotectDpapi", "findRunningProcessPath" -> result.success(null)
            else -> result.notImplemented()
        }
    }

    private fun handleStartSession(call: MethodCall, result: MethodChannel.Result) {
        val arguments = StartArguments(
            captureMic = call.argument<Boolean>("captureMic") ?: false,
            bargeInEnabled = call.argument<Boolean>("bargeInEnabled") ?: false,
            sensitivity = (call.argument<Number>("sensitivity")?.toDouble() ?: 0.5).coerceIn(0.0, 1.0),
            silenceEndMs = max(0, call.argument<Number>("silenceEndMs")?.toInt() ?: 700),
            inputDeviceId = call.argument<String>("inputDeviceId") ?: "",
            outputDeviceId = call.argument<String>("outputDeviceId") ?: "",
        )
        if (arguments.captureMic && ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.RECORD_AUDIO,
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            if (pendingStart != null) {
                result.error("PERMISSION_PENDING", "마이크 권한 요청이 진행 중입니다.", null)
                return
            }
            pendingStart = PendingStart(arguments, result)
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                REQ_RECORD_AUDIO,
            )
            return
        }
        startSession(arguments, result)
    }

    private fun startSession(arguments: StartArguments, result: MethodChannel.Result) {
        stopSessionInternal()
        bargeInEnabled = arguments.bargeInEnabled
        sensitivity = arguments.sensitivity
        silenceEndMs = arguments.silenceEndMs
        speakerphone = arguments.outputDeviceId == "speaker"
        micMuted = false
        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION

        try {
            val outputName = applyAudioRouting()
            startPlayback()
            if (arguments.captureMic) {
                startCapture()
            }
            emitSessionInfo(outputName)
            result.success(null)
        } catch (error: Exception) {
            stopSessionInternal()
            result.error("AUDIO_START_FAILED", error.message ?: "Audio session could not be started.", null)
        }
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != REQ_RECORD_AUDIO) return
        val pending = pendingStart ?: return
        pendingStart = null
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            startSession(pending.arguments, pending.result)
        } else {
            pending.result.error("PERMISSION_DENIED", "마이크 권한이 필요합니다.", null)
        }
    }

    private fun startPlayback() {
        val minimum = AudioTrack.getMinBufferSize(
            PLAYBACK_SAMPLE_RATE,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        require(minimum > 0) { "Invalid playback buffer size." }
        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(PLAYBACK_SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setBufferSizeInBytes(max(minimum, PLAYBACK_SAMPLE_RATE / 2))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        check(track.state == AudioTrack.STATE_INITIALIZED) { "AudioTrack initialization failed." }
        audioTrack = track
        playbackQueue.clear()
        sessionRunning.set(true)
        playbackThread = thread(name = "voice-playback") {
            while (sessionRunning.get()) {
                val item = try {
                    playbackQueue.take()
                } catch (_: InterruptedException) {
                    break
                }
                when (item) {
                    is PlaybackItem.PcmChunk -> writePlaybackChunk(track, item.bytes)
                    PlaybackItem.EndOfStream -> {
                        if (isPlaying) {
                            try {
                                track.stop()
                            } catch (_: IllegalStateException) {
                            }
                        }
                        isPlaying = false
                        playbackLevel = 0.0
                        emit(mapOf("type" to "playbackFinished"))
                    }
                }
            }
        }
    }

    private fun writePlaybackChunk(track: AudioTrack, bytes: ByteArray) {
        if (!sessionRunning.get() || bytes.isEmpty()) return
        if (!isPlaying) {
            try {
                track.play()
                isPlaying = true
            } catch (error: IllegalStateException) {
                emitError(error.message ?: "Audio playback failed.")
                return
            }
        }
        playbackLevel = pcmRms(bytes)
        var offset = 0
        while (offset < bytes.size && sessionRunning.get()) {
            val written = track.write(bytes, offset, bytes.size - offset, AudioTrack.WRITE_BLOCKING)
            if (written <= 0) {
                emitError("Audio playback write failed: $written")
                break
            }
            offset += written
        }
    }

    private fun startCapture() {
        val minimum = AudioRecord.getMinBufferSize(
            CAPTURE_SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        require(minimum > 0) { "Invalid capture buffer size." }
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            throw SecurityException("Microphone permission is not granted.")
        }
        val record = AudioRecord(
            MediaRecorder.AudioSource.VOICE_COMMUNICATION,
            CAPTURE_SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            max(minimum * 2, 4096),
        )
        check(record.state == AudioRecord.STATE_INITIALIZED) { "AudioRecord initialization failed." }
        audioRecord = record
        if (AcousticEchoCanceler.isAvailable()) {
            echoCanceler = AcousticEchoCanceler.create(record.audioSessionId)?.apply { enabled = true }
        }
        if (NoiseSuppressor.isAvailable()) {
            noiseSuppressor = NoiseSuppressor.create(record.audioSessionId)?.apply { enabled = true }
        }
        captureEnabled.set(true)
        record.startRecording()
        captureThread = thread(name = "voice-capture") { captureLoop(record) }
    }

    private fun captureLoop(record: AudioRecord) {
        val buffer = ByteArray(CAPTURE_CHUNK_BYTES)
        val preRoll = ArrayDeque<ByteArray>()
        var preRollBytes = 0
        var utterance = ByteArrayOutputStream()
        var speaking = false
        var speechBytes = 0
        var silenceBytes = 0
        var utterancePeakRms = 0.0
        var lastLevelAt = 0L

        while (sessionRunning.get()) {
            if (!captureEnabled.get()) {
                try {
                    Thread.sleep(20)
                } catch (_: InterruptedException) {
                    break
                }
                continue
            }
            val read = record.read(buffer, 0, buffer.size, AudioRecord.READ_BLOCKING)
            if (read <= 0) continue
            val chunk = buffer.copyOf(read)
            val micRms = if (micMuted) 0.0 else pcmRms(chunk)
            val now = System.currentTimeMillis()
            val startThreshold = 0.008 + (1.0 - sensitivity) * 0.04

            if (!micMuted && bargeInEnabled && isPlaying && micRms > startThreshold) {
                stopPlaybackInternal()
                emit(mapOf("type" to "bargeIn"))
            }

            if (!speaking) {
                preRoll.addLast(chunk)
                preRollBytes += chunk.size
                while (preRollBytes > PRE_ROLL_BYTES && preRoll.isNotEmpty()) {
                    preRollBytes -= preRoll.removeFirst().size
                }
                if (!micMuted && micRms >= startThreshold) {
                    speaking = true
                    utterance = ByteArrayOutputStream()
                    for (part in preRoll) utterance.write(part)
                    speechBytes = read
                    silenceBytes = 0
                    utterancePeakRms = micRms
                    emit(mapOf("type" to "speechStart"))
                }
            } else {
                utterance.write(chunk)
                utterancePeakRms = max(utterancePeakRms, micRms)
                val continueThreshold = max(startThreshold * 0.55, utterancePeakRms * 0.25)
                if (!micMuted && micRms >= continueThreshold) {
                    speechBytes += read
                    silenceBytes = 0
                } else {
                    silenceBytes += read
                }
                val silenceElapsedMs = silenceBytes * 1000L / CAPTURE_BYTES_PER_SECOND
                if (silenceElapsedMs >= silenceEndMs) {
                    if (speechBytes * 1000L / CAPTURE_BYTES_PER_SECOND >= MIN_SPEECH_MS) {
                        emitUtterance(utterance.toByteArray(), utterancePeakRms)
                    }
                    speaking = false
                    speechBytes = 0
                    silenceBytes = 0
                    utterancePeakRms = 0.0
                    preRoll.clear()
                    preRollBytes = 0
                }
            }

            if (now - lastLevelAt >= LEVEL_INTERVAL_MS) {
                lastLevelAt = now
                emit(
                    mapOf(
                        "type" to "level",
                        "micLevel" to micRms,
                        "playbackLevel" to playbackLevel,
                        "isUserSpeaking" to speaking,
                        "isPlaying" to isPlaying,
                    ),
                )
            }
        }
    }

    private fun emitUtterance(pcm: ByteArray, peakRms: Double) {
        if (pcm.isEmpty()) return
        val gain = if (peakRms > 0.0) min(15.0, 0.85 / peakRms) else 1.0
        val amplified = pcm.copyOf()
        var index = 0
        while (index + 1 < amplified.size) {
            val sample = ((amplified[index + 1].toInt() shl 8) or (amplified[index].toInt() and 0xff)).toShort()
            val scaled = (sample.toDouble() * gain).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            amplified[index] = (scaled and 0xff).toByte()
            amplified[index + 1] = ((scaled shr 8) and 0xff).toByte()
            index += 2
        }
        emit(mapOf("type" to "utterance", "wavBytes" to makeWav(amplified)))
    }

    private fun makeWav(pcm: ByteArray): ByteArray {
        val output = ByteBuffer.allocate(44 + pcm.size).order(ByteOrder.LITTLE_ENDIAN)
        output.put("RIFF".toByteArray(Charsets.US_ASCII))
        output.putInt(36 + pcm.size)
        output.put("WAVE".toByteArray(Charsets.US_ASCII))
        output.put("fmt ".toByteArray(Charsets.US_ASCII))
        output.putInt(16)
        output.putShort(1)
        output.putShort(1)
        output.putInt(CAPTURE_SAMPLE_RATE)
        output.putInt(CAPTURE_BYTES_PER_SECOND)
        output.putShort(2)
        output.putShort(16)
        output.put("data".toByteArray(Charsets.US_ASCII))
        output.putInt(pcm.size)
        output.put(pcm)
        return output.array()
    }

    private fun pcmRms(bytes: ByteArray): Double {
        if (bytes.size < 2) return 0.0
        var sum = 0.0
        var count = 0
        var index = 0
        while (index + 1 < bytes.size) {
            val sample = ((bytes[index + 1].toInt() shl 8) or (bytes[index].toInt() and 0xff)).toShort().toDouble()
            val normalized = sample / 32768.0
            sum += normalized * normalized
            count++
            index += 2
        }
        return if (count == 0) 0.0 else sqrt(sum / count)
    }

    private fun stopPlaybackInternal() {
        playbackQueue.clear()
        isPlaying = false
        playbackLevel = 0.0
        audioTrack?.let { track ->
            try {
                track.pause()
                track.flush()
                track.play()
            } catch (_: IllegalStateException) {
            }
        }
    }

    private fun stopSessionInternal() {
        sessionRunning.set(false)
        captureEnabled.set(false)
        playbackQueue.clear()
        captureThread?.interrupt()
        playbackThread?.interrupt()
        try {
            audioRecord?.stop()
        } catch (_: IllegalStateException) {
        }
        try {
            audioTrack?.pause()
            audioTrack?.flush()
        } catch (_: IllegalStateException) {
        }
        joinThread(captureThread)
        joinThread(playbackThread)
        captureThread = null
        playbackThread = null
        echoCanceler?.release()
        noiseSuppressor?.release()
        echoCanceler = null
        noiseSuppressor = null
        audioRecord?.release()
        audioTrack?.release()
        audioRecord = null
        audioTrack = null
        isPlaying = false
        playbackLevel = 0.0
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            audioManager.clearCommunicationDevice()
        }
        audioManager.mode = AudioManager.MODE_NORMAL
    }

    private fun joinThread(value: Thread?) {
        if (value == null || value === Thread.currentThread()) return
        try {
            value.join(500)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    private fun applyAudioRouting(): String {
        val outputs = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        val connected = outputs.firstOrNull(::isExternalOutput)
        val selected: AudioDeviceInfo?
        val outputName: String
        if (speakerphone) {
            selected = outputs.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
            outputName = "스피커폰"
        } else if (connected != null) {
            selected = connected
            outputName = if (isBluetooth(connected)) "블루투스" else "이어폰"
        } else {
            selected = outputs.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }
            outputName = "수화기"
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (selected != null) audioManager.setCommunicationDevice(selected)
        } else {
            @Suppress("DEPRECATION")
            audioManager.isSpeakerphoneOn = speakerphone
        }
        return outputName
    }

    private fun emitSessionInfo(outputName: String) {
        val input = audioManager.getDevices(AudioManager.GET_DEVICES_INPUTS).firstOrNull(::isExternalInput)
        val inputName = when {
            input == null -> "기본 마이크"
            isBluetooth(input) -> "블루투스 마이크"
            else -> "이어폰 마이크"
        }
        emit(mapOf("type" to "sessionInfo", "inputName" to inputName, "outputName" to outputName))
    }

    private fun isExternalOutput(device: AudioDeviceInfo): Boolean = when (device.type) {
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_BLE_HEADSET,
        AudioDeviceInfo.TYPE_BLE_SPEAKER,
        -> true
        else -> false
    }

    private fun isExternalInput(device: AudioDeviceInfo): Boolean = when (device.type) {
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        AudioDeviceInfo.TYPE_BLE_HEADSET,
        -> true
        else -> false
    }

    private fun isBluetooth(device: AudioDeviceInfo): Boolean = when (device.type) {
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_BLE_HEADSET,
        AudioDeviceInfo.TYPE_BLE_SPEAKER,
        -> true
        else -> false
    }

    private fun listAudioDevices(): Map<String, List<Map<String, Any>>> {
        val inputs = mutableListOf(
            mapOf<String, Any>("id" to "default", "name" to "기본 마이크", "isDefault" to true),
        )
        audioManager.getDevices(AudioManager.GET_DEVICES_INPUTS)
            .filter(::isExternalInput)
            .forEachIndexed { index, device ->
                inputs.add(
                    mapOf(
                        "id" to "input-${device.id}-$index",
                        "name" to deviceDisplayName(device, true),
                        "isDefault" to false,
                    ),
                )
            }
        val outputs = mutableListOf(
            mapOf<String, Any>("id" to "earpiece", "name" to "수화기 (기본)", "isDefault" to true),
            mapOf<String, Any>("id" to "speaker", "name" to "스피커폰", "isDefault" to false),
        )
        audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .filter(::isExternalOutput)
            .forEachIndexed { index, device ->
                outputs.add(
                    mapOf(
                        "id" to "output-${device.id}-$index",
                        "name" to deviceDisplayName(device, false),
                        "isDefault" to false,
                    ),
                )
            }
        return mapOf("inputs" to inputs, "outputs" to outputs)
    }

    private fun deviceDisplayName(device: AudioDeviceInfo, input: Boolean): String {
        val product = device.productName.toString().trim()
        if (product.isNotEmpty()) return product
        return when {
            isBluetooth(device) -> if (input) "블루투스 마이크" else "블루투스"
            input -> "이어폰 마이크"
            else -> "이어폰"
        }
    }

    private fun getAndroidVoiceDirs(): List<String> = listOfNotNull(
        File(activity.filesDir, VOICE_DIR).absolutePath,
        activity.getExternalFilesDir(null)?.let { File(it, VOICE_DIR).absolutePath },
    )

    private fun beginVoicePackImport(result: MethodChannel.Result) {
        if (pendingImportResult != null) {
            result.error("IMPORT_PENDING", "A voice pack import is already in progress.", null)
            return
        }
        pendingImportResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            addCategory(Intent.CATEGORY_OPENABLE)
        }
        activity.startActivityForResult(intent, REQ_IMPORT_VOICE_PACK)
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQ_IMPORT_VOICE_PACK) return
        val result = pendingImportResult ?: return
        pendingImportResult = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(null)
            return
        }
        val uris = mutableListOf<Uri>()
        data.data?.let(uris::add)
        data.clipData?.let { clip ->
            for (index in 0 until clip.itemCount) uris.add(clip.getItemAt(index).uri)
        }
        thread(name = "voice-pack-import") {
            try {
                val targetDir = File(activity.filesDir, VOICE_DIR).apply { mkdirs() }
                var count = 0
                for (uri in uris.distinct()) count += importUri(uri, targetDir)
                mainHandler.post {
                    result.success(mapOf("importedCount" to count, "targetDir" to targetDir.absolutePath))
                }
            } catch (error: Exception) {
                mainHandler.post {
                    result.error("IMPORT_FAILED", error.message ?: "Voice pack import failed.", null)
                }
            }
        }
    }

    private fun importUri(uri: Uri, targetDir: File): Int {
        val displayName = queryDisplayName(uri).lowercase()
        return when {
            displayName.endsWith(".zip") -> activity.contentResolver.openInputStream(uri)?.use {
                extractZip(it.readBytes(), targetDir)
            } ?: 0
            isAllowedVoiceFile(displayName) -> activity.contentResolver.openInputStream(uri)?.use { input ->
                val name = File(displayName).name
                FileOutputStream(File(targetDir, name)).use(input::copyTo)
                1
            } ?: 0
            else -> 0
        }
    }

    private fun extractZip(bytes: ByteArray, targetDir: File): Int {
        var count = 0
        val targetRoot = targetDir.canonicalFile
        ZipInputStream(bytes.inputStream()).use { zip ->
            var entry = zip.nextEntry
            while (entry != null) {
                if (!entry.isDirectory) {
                    val flatName = File(entry.name).name
                    if (isAllowedVoiceFile(flatName)) {
                        val destination = File(targetRoot, flatName).canonicalFile
                        if (destination.parentFile == targetRoot) {
                            FileOutputStream(destination).use { zip.copyTo(it) }
                            count++
                        }
                    }
                }
                zip.closeEntry()
                entry = zip.nextEntry
            }
        }
        return count
    }

    private fun queryDisplayName(uri: Uri): String {
        activity.contentResolver.query(uri, arrayOf("_display_name"), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) return cursor.getString(0) ?: ""
        }
        return uri.lastPathSegment ?: ""
    }

    private fun isAllowedVoiceFile(name: String): Boolean {
        val lower = name.lowercase()
        return lower.endsWith(".msgpack") || lower == "voice_meta.json" || lower == "settings.json"
    }

    private fun clearVoicePackModule(): Int {
        var deleted = 0
        val roots = listOfNotNull(
            File(activity.filesDir, VOICE_DIR),
            activity.getExternalFilesDir(null)?.let { File(it, VOICE_DIR) },
        )
        for (root in roots) {
            root.listFiles()?.forEach { file ->
                if (file.isFile && (file.extension.equals("msgpack", true) || file.extension.equals("json", true)) && file.delete()) {
                    deleted++
                }
            }
        }
        return deleted
    }

    private fun recognizeNativeSpeech(result: MethodChannel.Result) {
        mainHandler.post {
            if (speechResult != null) {
                result.error("RECOGNITION_PENDING", "Speech recognition is already in progress.", null)
                return@post
            }
            if (!SpeechRecognizer.isRecognitionAvailable(activity)) {
                result.success("")
                return@post
            }
            speechResult = result
            restoreCaptureAfterRecognition = captureEnabled.get()
            if (restoreCaptureAfterRecognition) captureEnabled.set(false)
            val recognizer = SpeechRecognizer.createSpeechRecognizer(activity)
            speechRecognizer = recognizer
            recognizer.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: android.os.Bundle?) = Unit
                override fun onBeginningOfSpeech() = Unit
                override fun onRmsChanged(rmsdB: Float) = Unit
                override fun onBufferReceived(buffer: ByteArray?) = Unit
                override fun onEndOfSpeech() = Unit
                override fun onError(error: Int) = finishRecognition("")
                override fun onResults(results: android.os.Bundle?) {
                    val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    finishRecognition(matches?.firstOrNull().orEmpty())
                }
                override fun onPartialResults(partialResults: android.os.Bundle?) = Unit
                override fun onEvent(eventType: Int, params: android.os.Bundle?) = Unit
            })
            recognizer.startListening(
                Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE, "ko-KR")
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                },
            )
        }
    }

    private fun finishRecognition(text: String) {
        mainHandler.post {
            val result = speechResult ?: return@post
            speechResult = null
            speechRecognizer?.destroy()
            speechRecognizer = null
            if (restoreCaptureAfterRecognition && sessionRunning.get()) captureEnabled.set(true)
            restoreCaptureAfterRecognition = false
            result.success(text)
        }
    }

    private fun emit(event: Map<String, Any>) {
        mainHandler.post { eventSink?.success(event) }
    }

    private fun emitError(message: String) {
        emit(mapOf("type" to "error", "message" to message))
    }

    fun dispose() {
        pendingStart?.result?.error("DISPOSED", "Voice audio engine was disposed.", null)
        pendingStart = null
        pendingImportResult?.error("DISPOSED", "Voice audio engine was disposed.", null)
        pendingImportResult = null
        speechResult?.success("")
        speechResult = null
        speechRecognizer?.cancel()
        speechRecognizer?.destroy()
        speechRecognizer = null
        stopSessionInternal()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
    }

    private sealed interface PlaybackItem {
        data class PcmChunk(val bytes: ByteArray) : PlaybackItem
        data object EndOfStream : PlaybackItem
    }

    private data class StartArguments(
        val captureMic: Boolean,
        val bargeInEnabled: Boolean,
        val sensitivity: Double,
        val silenceEndMs: Int,
        val inputDeviceId: String,
        val outputDeviceId: String,
    )

    private data class PendingStart(
        val arguments: StartArguments,
        val result: MethodChannel.Result,
    )

    private companion object {
        const val METHOD_CHANNEL = "peachtalk/voice_audio"
        const val EVENT_CHANNEL = "peachtalk/voice_audio_events"
        const val REQ_RECORD_AUDIO = 7401
        const val REQ_IMPORT_VOICE_PACK = 7402
        const val PLAYBACK_SAMPLE_RATE = 24_000
        const val CAPTURE_SAMPLE_RATE = 16_000
        const val CAPTURE_BYTES_PER_SECOND = CAPTURE_SAMPLE_RATE * 2
        const val CAPTURE_CHUNK_BYTES = 1_280
        const val PRE_ROLL_BYTES = 9_600
        const val LEVEL_INTERVAL_MS = 40L
        const val MIN_SPEECH_MS = 180L
        const val VOICE_DIR = "steam-voices"
    }
}
