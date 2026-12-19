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
import org.json.JSONObject

internal object TimeCues {
    private fun prefs(context: Context) = context.getSharedPreferences("time_cues", Context.MODE_PRIVATE)
    private fun alarms(context: Context) = context.getSystemService(AlarmManager::class.java)
    private fun intent(context: Context, id: Int) = PendingIntent.getBroadcast(
        context, id, Intent(context, TimeCueReceiver::class.java).putExtra("id", id),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

    fun schedule(context: Context, id: Int, at: Long, message: String): Boolean {
        require(at > System.currentTimeMillis()) { "Cue must be in the future" }
        val value = JSONObject().put("at", at).put("message", message)
        check(prefs(context).edit().putString(id.toString(), value.toString()).commit())
        return arm(context, id, at)
    }

    private fun arm(context: Context, id: Int, at: Long): Boolean {
        val manager = alarms(context)
        val exact = Build.VERSION.SDK_INT < 31 || manager.canScheduleExactAlarms()
        try {
            if (exact) {
                manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent(context, id))
                return true
            }
        } catch (_: SecurityException) {
            // Access may have been revoked after the check.
        }
        manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent(context, id))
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
            if (at > System.currentTimeMillis()) arm(context, id, at) else cancel(context, id)
        }
    }

    fun pendingIds(context: Context) = prefs(context).all.keys.mapNotNull { it.toIntOrNull() }

    fun deliver(context: Context, id: Int) {
        val raw = prefs(context).getString(id.toString(), null) ?: return
        val value = JSONObject(raw)
        if (value.getLong("at") > System.currentTimeMillis()) return
        if (!prefs(context).edit().remove(id.toString()).commit()) return
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("time_cues", "Time reminders", NotificationManager.IMPORTANCE_HIGH))
        val launch = PendingIntent.getActivity(context, id, Intent(context, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(context, "time_cues")
            .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
            .setContentTitle("Time Management")
            .setContentText(value.getString("message"))
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setContentIntent(launch)
            .build()
        if (manager.areNotificationsEnabled()) manager.notify(id, notification)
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
