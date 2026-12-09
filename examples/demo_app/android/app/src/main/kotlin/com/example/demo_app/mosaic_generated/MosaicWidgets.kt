// MOSAIC-GENERATED — do not edit
package com.example.demo_app.mosaic_generated

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.SystemClock

/// Redraws this app's Mosaic home-screen widgets from native code.
///
/// Needs only a Context: no Activity and no FlutterEngine. That makes it the
/// entry point for server pushes, which arrive while the app UI is not running:
///
///     class PushService : FirebaseMessagingService() {
///         override fun onMessageReceived(message: RemoteMessage) {
///             // Store the pushed values first, then redraw.
///             MosaicWidgets.refreshAll(applicationContext)
///         }
///     }
///
/// The mosaic_bridge channel's refresh and refreshAll delegate here.
object MosaicWidgets {
    /// Widget name, as declared in mosaic.yaml, to its generated provider.
    private val providers: Map<String, Class<*>> = mapOf<String, Class<*>>(
        "ProfileVP" to ProfileVPProvider::class.java,
        "NewsWidget" to NewsWidgetProvider::class.java,
        "CryptoWidget" to CryptoWidgetProvider::class.java,
        "Weather" to WeatherProvider::class.java,
        "SearchBar" to SearchBarProvider::class.java,
        "Tasks" to TasksProvider::class.java,
        "Flashlight" to FlashlightProvider::class.java,
        "Memory" to MemoryProvider::class.java
    )

    /// The names [refresh] accepts.
    val widgetNames: Set<String>
        get() = providers.keys

    /// Redraws every placed instance of every declared widget.
    fun refreshAll(context: Context) {
        for (provider in providers.values) requestUpdate(context, provider)
    }

    /// Redraws every placed instance of [widgetName].
    ///
    /// @throws IllegalArgumentException when no widget has that name.
    fun refresh(context: Context, widgetName: String) {
        val provider = requireNotNull(providers[widgetName]) {
            "No widget named \"$widgetName\". Known: ${providers.keys.joinToString(", ")}"
        }
        requestUpdate(context, provider)
    }

    private fun requestUpdate(context: Context, provider: Class<*>) {
        val ids = AppWidgetManager.getInstance(context)
            .getAppWidgetIds(ComponentName(context, provider))
        // AppWidgetProvider ignores an update without ids, so an unplaced
        // widget needs no broadcast at all.
        if (ids.isEmpty()) return
        context.sendBroadcast(Intent(context, provider).apply {
            action = AppWidgetManager.ACTION_APPWIDGET_UPDATE
            putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
        })
    }
}

/// The repeating alarm behind an updateInterval shorter than the 30-minute
/// updatePeriodMillis floor.
///
/// Inexact and non-waking on the elapsed-time clock: Android batches it with
/// other alarms and Doze defers it, which is what a home-screen redraw should
/// cost. Alarms are lost on reboot and force stop, so every provider update
/// re-arms a missing one; the system updates each placed provider after boot,
/// and updatePeriodMillis backs that up every 30 minutes. Alarms do survive an
/// app update, so the armed interval is remembered and a changed one re-arms.
object MosaicPeriodicUpdates {
    /// Broadcast action the alarm delivers to the provider.
    const val ACTION = "com.example.demo_app.MOSAIC_PERIODIC_UPDATE"

    /// Arms the alarm for [provider] at [intervalMillis] unless it is already
    /// armed at that interval, so frequent provider updates never push the next
    /// tick back.
    fun ensureArmed(context: Context, provider: Class<*>, intervalMillis: Long) {
        cancelLegacy(context, provider)
        val key = intervalKey(provider)
        if (armed(context, provider) != null && prefs(context).getLong(key, 0L) == intervalMillis) return
        val operation = PendingIntent.getBroadcast(
            context, 0, tick(context, provider),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        // Same operation, so this replaces an alarm armed at another interval.
        alarmManager(context).setInexactRepeating(
            AlarmManager.ELAPSED_REALTIME,
            SystemClock.elapsedRealtime() + intervalMillis,
            intervalMillis,
            operation
        )
        prefs(context).edit().putLong(key, intervalMillis).apply()
    }

    /// Stops the alarm for [provider]: when its last widget is removed, or on
    /// every update of a provider that no longer declares a short interval.
    fun cancel(context: Context, provider: Class<*>) {
        cancelLegacy(context, provider)
        val operation = armed(context, provider) ?: return
        alarmManager(context).cancel(operation)
        operation.cancel()
        prefs(context).edit().remove(intervalKey(provider)).apply()
    }

    /// Cancels the alarm mosaic_widgets 0.5.3 and earlier armed: an RTC
    /// ACTION_APPWIDGET_UPDATE without widget ids, armed for any interval
    /// and never re-armed after a reboot. The provider no longer handles an
    /// update without ids, and the alarm outlives app updates, hence the cleanup.
    private fun cancelLegacy(context: Context, provider: Class<*>) {
        val legacy = PendingIntent.getBroadcast(
            context, 0,
            Intent(context, provider).setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE),
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
        ) ?: return
        alarmManager(context).cancel(legacy)
        legacy.cancel()
    }

    private fun alarmManager(context: Context): AlarmManager =
        context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

    private fun prefs(context: Context) =
        context.getSharedPreferences("mosaic_internal", Context.MODE_PRIVATE)

    private fun intervalKey(provider: Class<*>): String = "periodic_interval_" + provider.name

    /// The alarm's operation if one is armed, without creating it.
    private fun armed(context: Context, provider: Class<*>): PendingIntent? =
        PendingIntent.getBroadcast(
            context, 0, tick(context, provider),
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
        )

    private fun tick(context: Context, provider: Class<*>): Intent =
        Intent(context, provider).setAction(ACTION)
}
