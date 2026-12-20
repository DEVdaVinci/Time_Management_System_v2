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
import java.util.UUID

/** An immutable notification carries a one-use token kept in private app storage. */
internal object CheckInLaunches {
    const val ACTION = "com.devdavinci.time_management_system.OPEN_CHECK_IN"
    private const val EXTRA_ID = "checkInCueId"
    private const val EXTRA_TOKEN = "checkInToken"
    private fun prefs(context: Context) =
        context.getSharedPreferences("check_in_launches", Context.MODE_PRIVATE)

    fun issue(context: Context, id: Int): Intent? {
        val store = prefs(context)
        val key = id.toString()
        val token = "${UUID.randomUUID()}:${System.currentTimeMillis()}"
        val editor = store.edit()
        // Repeated notifications replace the token for the same cue. Bound
        // untapped one-off notification tokens to prevent unbounded storage.
        val entries = store.all.entries
            .filter { it.key != key }
            .sortedBy { (it.value as? String)?.substringAfterLast(':')?.toLongOrNull() ?: 0L }
        entries.take((entries.size - 255).coerceAtLeast(0)).forEach { editor.remove(it.key) }
        if (!editor.putString(key, token).commit()) return null
        return Intent(context, MainActivity::class.java).setAction(ACTION)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EXTRA_ID, id)
            .putExtra(EXTRA_TOKEN, token)
    }

    fun revoke(context: Context, id: Int) {
        prefs(context).edit().remove(id.toString()).commit()
    }

    // All activity lifecycle and platform channel calls run on the main thread.
    fun consume(context: Context, intent: Intent?): Boolean {
        if (intent?.action != ACTION) return false
        val id = intent.getIntExtra(EXTRA_ID, -1)
        val token = intent.getStringExtra(EXTRA_TOKEN)
        val store = prefs(context)
        val accepted = id >= 0 && token != null && store.getString(id.toString(), null) == token
        if (accepted) {
            check(store.edit().remove(id.toString()).commit()) {
                "Could not consume check-in notification"
            }
        }
        intent.action = null
        intent.removeExtra(EXTRA_ID)
        intent.removeExtra(EXTRA_TOKEN)
        return accepted
    }
}

internal object TimeCues {
    private fun prefs(context: Context) = context.getSharedPreferences("time_cues", Context.MODE_PRIVATE)
    private fun alarms(context: Context) = context.getSystemService(AlarmManager::class.java)
    private fun intent(context: Context, id: Int) = PendingIntent.getBroadcast(
        context, id, Intent(context, TimeCueReceiver::class.java).putExtra("id", id),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

    fun schedule(context: Context, id: Int, at: Long, message: String, sound: String, spoken: Boolean, priority: Int, repeatMillis: Long, opensCheckIn: Boolean = false): Boolean {
        require(at > System.currentTimeMillis()) { "Cue must be in the future" }
        val value = JSONObject().put("at", at).put("message", message)
            .put("sound", sound).put("spoken", spoken).put("priority", priority).put("repeatMillis", repeatMillis)
            .put("opensCheckIn", opensCheckIn)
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
        CheckInLaunches.revoke(context, id)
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
        val checkInIntent = if (value.optBoolean("opensCheckIn", false) && manager.areNotificationsEnabled()) {
            CheckInLaunches.issue(context, id)
        } else null
        if (checkInIntent == null) CheckInLaunches.revoke(context, id)
        val launch = PendingIntent.getActivity(context, id,
            checkInIntent ?: Intent(context, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = Notification.Builder(context, channelId)
            .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
            .setContentTitle("Time Management")
            .setContentText(value.getString("message"))
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setContentIntent(launch)
        if (checkInIntent != null) {
            builder.addAction(Notification.Action.Builder(
                android.R.drawable.ic_menu_edit, "Open check-in", launch).build())
        }
        val notification = builder.build()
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
