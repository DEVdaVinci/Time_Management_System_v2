package com.devdavinci.time_management_system

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.media.RingtoneManager
import android.media.AudioAttributes
import org.json.JSONObject

internal object TimeCues {
    private fun prefs(context: Context) = context.getSharedPreferences("time_cues", Context.MODE_PRIVATE)
    private fun alarms(context: Context) = context.getSystemService(AlarmManager::class.java)
    private fun intent(context: Context, id: Int) = PendingIntent.getBroadcast(
        context, id, Intent(context, TimeCueReceiver::class.java).putExtra("id", id),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

    fun schedule(context: Context, id: Int, at: Long, message: String, sound: String, spoken: Boolean, priority: Int, repeatMillis: Long): Boolean {
        require(at > System.currentTimeMillis()) { "Cue must be in the future" }
        val value = JSONObject().put("at", at).put("message", message)
            .put("sound", sound).put("spoken", spoken).put("priority", priority).put("repeatMillis", repeatMillis)
        check(prefs(context).edit().putString(id.toString(), value.toString()).commit())
        return arm(context, id, at, priority)
    }

    private fun arm(context: Context, id: Int, at: Long, priority: Int): Boolean {
        val manager = alarms(context)
        val exact = Build.VERSION.SDK_INT < 31 || manager.canScheduleExactAlarms()
        try {
            if (exact) {
                if (priority == 0) manager.setExact(AlarmManager.RTC_WAKEUP, at, intent(context, id))
                else manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent(context, id))
                return true
            }
        } catch (_: SecurityException) {
            // Access may have been revoked after the check.
        }
        if (priority == 0) manager.set(AlarmManager.RTC_WAKEUP, at, intent(context, id))
        else manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent(context, id))
        return false
    }

    fun cancel(context: Context, id: Int) {
        prefs(context).edit().remove(id.toString()).commit()
        alarms(context).cancel(intent(context, id))
        context.getSystemService(NotificationManager::class.java).cancel(id)
    }

    fun restore(context: Context) {
        for ((key, raw) in prefs(context).all) {
            val id = key.toIntOrNull() ?: continue
            val value = JSONObject(raw as String)
            val at = value.getLong("at")
            if (at > System.currentTimeMillis()) arm(context, id, at, value.optInt("priority", 1))
            else if (!advance(context, id, value)) cancel(context, id)
        }
    }

    private fun advance(context: Context, id: Int, value: JSONObject): Boolean {
        val repeat = value.optLong("repeatMillis", 0)
        if (repeat <= 0) return false
        val at = value.getLong("at")
        val now = System.currentTimeMillis()
        val next = at + repeat * ((now - at).coerceAtLeast(0) / repeat + 1)
        value.put("at", next)
        if (!prefs(context).edit().putString(id.toString(), value.toString()).commit()) return false
        arm(context, id, next, value.optInt("priority", 1))
        return true
    }

    fun pendingIds(context: Context) = prefs(context).all.keys.mapNotNull { it.toIntOrNull() }

    fun deliver(context: Context, id: Int) {
        val raw = prefs(context).getString(id.toString(), null) ?: return
        val value = JSONObject(raw)
        val now = System.currentTimeMillis()
        val due = value.getLong("at")
        if (due > now) return
        if (!advance(context, id, value) && !prefs(context).edit().remove(id.toString()).commit()) return
        // An intermediate break cue is no longer actionable after a long idle delay.
        if (value.optInt("priority", 1) == 0 && now - due > 60_000L) return
        val manager = context.getSystemService(NotificationManager::class.java)
        val sound = value.optString("sound", "default")
        val channelId = "time_cues_$sound"
        val channel = NotificationChannel(channelId, "Time reminders ($sound)", NotificationManager.IMPORTANCE_HIGH)
        val uri = when (sound) {
            "silent" -> null
            "alarm" -> RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            else -> RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        }
        channel.setSound(uri, AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).build())
        manager.createNotificationChannel(channel)
        val launch = PendingIntent.getActivity(context, id, Intent(context, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(context, channelId)
            .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
            .setContentTitle("Time Management")
            .setContentText(value.getString("message"))
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setContentIntent(launch)
            .build()
        if (manager.areNotificationsEnabled()) {
            manager.notify(id, notification)
            if (value.optBoolean("spoken", false) && manager.getNotificationChannel(channelId)?.importance != NotificationManager.IMPORTANCE_NONE) {
                try {
                    context.startForegroundService(Intent(context, SpokenCueService::class.java)
                        .putExtra("message", value.getString("message")))
                } catch (_: Exception) {
                    // Notification remains available if the OS forbids background speech.
                }
            }
        }
    }
}

class TimeCueReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        TimeCues.deliver(context, intent.getIntExtra("id", -1))
    }
}

class CueRestoreReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        TimeCues.restore(context)
    }
}
