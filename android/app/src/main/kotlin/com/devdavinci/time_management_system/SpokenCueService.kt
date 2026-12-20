package com.devdavinci.time_management_system

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener

/** An explicitly enabled spoken cue, played only with an installed offline voice. */
class SpokenCueService : Service() {
    private var speech: TextToSpeech? = null
    private val handler = Handler(Looper.getMainLooper())
    private var generation = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("spoken_cue", "Spoken cue playback", NotificationManager.IMPORTANCE_LOW))
        startForeground(987654, Notification.Builder(this, "spoken_cue")
            .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
            .setContentTitle("Playing time reminder")
            .setVisibility(Notification.VISIBILITY_PRIVATE).build())
        val message = intent?.getStringExtra("message") ?: ""
        val current = ++generation
        speech?.shutdown()
        speech = null
        if (message.isBlank()) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        speech = TextToSpeech(this) { status ->
            if (generation != current) return@TextToSpeech
            val engine = speech
            val voice = if (status == TextToSpeech.SUCCESS) engine?.voices?.firstOrNull {
                !it.isNetworkConnectionRequired && it.locale.language == resources.configuration.locales[0].language
            } else null
            if (engine == null || voice == null) stopSelf(startId)
            else {
                engine.voice = voice
                engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(utteranceId: String?) {}
                    override fun onDone(utteranceId: String?) { stopSelf(startId) }
                    override fun onError(utteranceId: String?) { stopSelf(startId) }
                })
                if (engine.speak(message, TextToSpeech.QUEUE_FLUSH, null, "cue") != TextToSpeech.SUCCESS)
                    stopSelf(startId)
            }
        }
        handler.postDelayed({ if (generation == current) stopSelf(startId) }, 30_000)
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        generation++
        handler.removeCallbacksAndMessages(null)
        speech?.shutdown()
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
