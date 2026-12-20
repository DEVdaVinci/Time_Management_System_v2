package com.devdavinci.time_management_system

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var recognizer: SpeechRecognizer? = null
    private var listening: MethodChannel.Result? = null
    private var speech: TextToSpeech? = null
    private var speechReady = false
    private var speaking: MethodChannel.Result? = null
    private var speechId = 0
    private var backupResult: MethodChannel.Result? = null
    private var backupJson: String? = null
    private var exportBytes: ByteArray? = null
    private var deviceChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        speech = TextToSpeech(this) { status ->
            speechReady = status == TextToSpeech.SUCCESS
        }
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tms/device")
        deviceChannel = channel
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "capabilities" -> result.success(mapOf(
                        "offlineRecognition" to offlineRecognition(),
                        "microphone" to (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED),
                        "notifications" to getSystemService(NotificationManager::class.java).areNotificationsEnabled(),
                        "exactAlarms" to (Build.VERSION.SDK_INT < 31 || getSystemService(AlarmManager::class.java).canScheduleExactAlarms()),
                        "offlineSpeech" to (speechReady && offlineVoice() != null)
                    ))
                    "timeZone" -> result.success(java.util.TimeZone.getDefault().id)
                    "requestMic" -> {
                        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 21)
                        result.success(null)
                    }
                    "requestNotifications" -> {
                        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 22)
                        result.success(null)
                    }
                    "requestExact" -> {
                        if (Build.VERSION.SDK_INT >= 31) startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:$packageName")))
                        result.success(null)
                    }
                    "schedule" -> result.success(TimeCues.schedule(this,
                        call.argument<Int>("id")!!, (call.argument<Number>("at")!!).toLong(), call.argument<String>("message")!!,
                        call.argument<String>("sound") ?: "default", call.argument<Boolean>("spoken") ?: false,
                        call.argument<Int>("priority") ?: 1, (call.argument<Number>("repeatMillis") ?: 0).toLong(),
                        call.argument<Boolean>("opensCheckIn") ?: false))
                    "cancel" -> {
                        TimeCues.cancel(this, call.argument<Int>("id")!!)
                        result.success(null)
                    }
                    "pendingCueIds" -> result.success(TimeCues.pendingIds(this))
                    "consumePendingCheckIn" -> result.success(CheckInLaunches.consume(this, intent))
                    "listen" -> listen(result)
                    "stopListening" -> {
                        finishListening(null, "Canceled")
                        result.success(null)
                    }
                    "speak" -> {
                        val voice = offlineVoice()
                        val engine = speech
                        if (!speechReady || voice == null || engine == null) result.error("UNAVAILABLE", "Offline speech voice unavailable", null)
                        else {
                            finishSpeaking("Replaced by another message")
                            speaking = result
                            engine.voice = voice
                            val id = (++speechId).toString()
                            engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                                override fun onStart(utteranceId: String?) {}
                                override fun onDone(utteranceId: String?) {
                                    runOnUiThread { if (utteranceId == speechId.toString()) finishSpeaking(null) }
                                }
                                override fun onError(utteranceId: String?) {
                                    runOnUiThread { if (utteranceId == speechId.toString()) finishSpeaking("Speech playback failed") }
                                }
                            })
                            val status = engine.speak(call.argument<String>("text"), TextToSpeech.QUEUE_FLUSH, null, id)
                            if (status != TextToSpeech.SUCCESS) finishSpeaking("Speech playback failed")
                            else android.os.Handler(mainLooper).postDelayed({
                                if (id == speechId.toString() && speaking != null) finishSpeaking("Speech timed out")
                            }, 60_000)
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("DEVICE", error.message, null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tms/backup").setMethodCallHandler { call, result ->
            if (backupResult != null) {
                result.error("BUSY", "A file selection is already open", null)
            } else when (call.method) {
                "writeBackup" -> {
                    backupJson = call.argument<String>("json")
                    backupResult = result
                    try {
                        startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/json"
                            putExtra(Intent.EXTRA_TITLE, call.argument<String>("suggestedName") ?: "tms-backup.json")
                        }, 41)
                    } catch (error: Exception) {
                        backupJson = null
                        backupResult = null
                        result.error("BACKUP", "File picker unavailable", null)
                    }
                }
                "writeExport" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val mime = call.argument<String>("mimeType")
                    if (bytes == null || bytes.size > 32 * 1024 * 1024 || mime !in listOf("text/csv", "image/png")) {
                        result.error("EXPORT", "Invalid export file", null)
                    } else {
                        exportBytes = bytes
                        backupResult = result
                        try {
                            startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = mime
                                putExtra(Intent.EXTRA_TITLE, call.argument<String>("suggestedName") ?: "tms-export")
                            }, 41)
                        } catch (error: Exception) {
                            exportBytes = null
                            backupResult = null
                            result.error("EXPORT", "File picker unavailable", null)
                        }
                    }
                }
                "readBackup" -> {
                    backupResult = result
                    try {
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/json"
                        }, 42)
                    } catch (error: Exception) {
                        backupResult = null
                        result.error("BACKUP", "File picker unavailable", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.action == CheckInLaunches.ACTION) {
            deviceChannel?.invokeMethod("checkInRequested", null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 41 && requestCode != 42) return
        val result = backupResult ?: return
        backupResult = null
        val payload = backupJson
        backupJson = null
        val exported = exportBytes
        exportBytes = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            result.success(if (requestCode == 41) false else null)
            return
        }
        Thread {
            try {
                val value: Any = if (requestCode == 41) {
                    val bytes = exported ?: payload?.toByteArray(Charsets.UTF_8) ?: error("File data unavailable")
                    require(bytes.size <= 32 * 1024 * 1024)
                    contentResolver.openOutputStream(uri, "wt")?.use { it.write(bytes) }
                        ?: error("Could not open backup destination")
                    true
                } else {
                    val buffer = java.io.ByteArrayOutputStream()
                    contentResolver.openInputStream(uri)?.use { input ->
                        val chunk = ByteArray(8192)
                        while (true) {
                            val n = input.read(chunk)
                            if (n < 0) break
                            require(buffer.size() + n <= 32 * 1024 * 1024)
                            buffer.write(chunk, 0, n)
                        }
                    } ?: error("Could not read backup")
                    buffer.toByteArray().toString(Charsets.UTF_8)
                }
                runOnUiThread { result.success(value) }
            } catch (error: Exception) {
                runOnUiThread { result.error("BACKUP", "Unable to read or write backup file", null) }
            }
        }.start()
    }

    private fun offlineRecognition() = Build.VERSION.SDK_INT >= 31 && SpeechRecognizer.isOnDeviceRecognitionAvailable(this)
    private fun offlineVoice() = speech?.voices?.firstOrNull {
        !it.isNetworkConnectionRequired && it.locale.language == resources.configuration.locales[0].language
    }

    private fun listen(result: MethodChannel.Result) {
        if (!offlineRecognition()) {
            result.error("UNAVAILABLE", "On-device recognition unavailable", null)
            return
        }
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            result.error("PERMISSION", "Microphone access required", null)
            return
        }
        if (listening != null) {
            result.error("BUSY", "Already listening", null)
            return
        }
        if (Build.VERSION.SDK_INT < 31) return
        speech?.stop()
        finishSpeaking("Listening started")
        val engine = SpeechRecognizer.createOnDeviceSpeechRecognizer(this)
        recognizer = engine
        listening = result
        engine.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onPartialResults(partialResults: Bundle?) {}
            override fun onEvent(eventType: Int, params: Bundle?) {}
            override fun onError(error: Int) = finishListening(null, "Recognition failed ($error)")
            override fun onResults(results: Bundle?) {
                val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
                finishListening(text, if (text == null) "No speech recognized" else null)
            }
        })
        engine.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true))
    }

    private fun finishListening(text: String?, error: String?) {
        val result = listening
        listening = null
        recognizer?.destroy()
        recognizer = null
        if (error != null) result?.error("RECOGNITION", error, null)
        else result?.success(text)
    }

    private fun finishSpeaking(error: String?) {
        val result = speaking
        speaking = null
        if (error == null) result?.success(null)
        else result?.error("SPEECH", error, null)
    }

    override fun onStop() {
        finishListening(null, "App left foreground")
        super.onStop()
    }

    override fun onDestroy() {
        deviceChannel = null
        finishListening(null, "Activity closed")
        finishSpeaking("Activity closed")
        speech?.shutdown()
        super.onDestroy()
    }
}
