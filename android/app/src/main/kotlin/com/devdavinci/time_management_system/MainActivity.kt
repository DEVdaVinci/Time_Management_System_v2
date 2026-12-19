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
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var recognizer: SpeechRecognizer? = null
    private var listening: MethodChannel.Result? = null
    private var speech: TextToSpeech? = null
    private var speechReady = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        speech = TextToSpeech(this) { status ->
            speechReady = status == TextToSpeech.SUCCESS
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tms/device").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "capabilities" -> result.success(mapOf(
                        "offlineRecognition" to offlineRecognition(),
                        "microphone" to (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED),
                        "notifications" to getSystemService(NotificationManager::class.java).areNotificationsEnabled(),
                        "exactAlarms" to (Build.VERSION.SDK_INT < 31 || getSystemService(AlarmManager::class.java).canScheduleExactAlarms()),
                        "offlineSpeech" to (speechReady && offlineVoice() != null)
                    ))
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
                        call.argument<Int>("id")!!, (call.argument<Number>("at")!!).toLong(), call.argument<String>("message")!!))
                    "cancel" -> {
                        TimeCues.cancel(this, call.argument<Int>("id")!!)
                        result.success(null)
                    }
                    "pendingCueIds" -> result.success(TimeCues.pendingIds(this))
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
                            engine.voice = voice
                            val status = engine.speak(call.argument<String>("text"), TextToSpeech.QUEUE_FLUSH, null, "readback")
                            if (status == TextToSpeech.SUCCESS) result.success(null)
                            else result.error("SPEECH", "Speech playback failed", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("DEVICE", error.message, null)
            }
        }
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

    override fun onStop() {
        finishListening(null, "App left foreground")
        super.onStop()
    }

    override fun onDestroy() {
        finishListening(null, "Activity closed")
        speech?.shutdown()
        super.onDestroy()
    }
}
