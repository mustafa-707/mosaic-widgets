// How Android widgets get redrawn without the Flutter UI: the Activity-free
// `MosaicWidgets` entry point and the periodic `updateInterval` schedule.
part of '../android.dart';

/// Shortest `updateInterval` the Android output schedules, in milliseconds.
///
/// Android batches inexact repeating alarms and defers them further under Doze
/// and App Standby, and 15 minutes is the platform's floor for periodic
/// background work (WorkManager's `PeriodicWorkRequest` minimum). A shorter
/// interval is raised to this rather than promising a rate the OS will not
/// deliver.
const int androidMinUpdateIntervalMs = 15 * 60 * 1000;

/// The `updatePeriodMillis` floor: the launcher host ignores anything shorter
/// and uses 30 minutes instead.
const int androidUpdatePeriodFloorMs = 30 * 60 * 1000;

/// The repeating period, in milliseconds, at which the generated alarm redraws
/// a widget declaring [updateInterval], or null when it needs no alarm.
///
/// Null for no interval, and for intervals of 30 minutes or more: the
/// manifest's `updatePeriodMillis` already delivers those, survives reboots and
/// app updates, and a second schedule would only double the redraws. Anything
/// shorter is clamped to [androidMinUpdateIntervalMs], never scheduled faster.
int? androidAlarmIntervalMs(int? updateInterval) {
  if (updateInterval == null || updateInterval >= androidUpdatePeriodFloorMs) {
    return null;
  }
  return updateInterval < androidMinUpdateIntervalMs
      ? androidMinUpdateIntervalMs
      : updateInterval;
}

extension AndroidUpdatePathEmitters on AndroidGenerator {
  /// Writes `MosaicWidgets.kt`: `MosaicWidgets.refresh` / `refreshAll`, which
  /// need only a `Context`, plus the `MosaicPeriodicUpdates` alarm helper.
  ///
  /// The `mosaic_bridge` channel exists only while `MainActivity` has
  /// configured an engine, so a Dart FCM background handler has no handler to
  /// reach. A host `FirebaseMessagingService` calls this object directly
  /// instead, and the channel's own refresh cases delegate here too, so there
  /// is one implementation.
  ///
  /// Replaces the `HomeWidgetBridgeHelper.kt` earlier versions generated; a
  /// copy carrying the generated sentinel is removed so its duplicate refresh
  /// logic does not linger in the host app.
  Future<void> _generateMosaicWidgets(String projectRoot) async {
    final pkg = config.app.androidPackage;
    final kotlinDir = Directory(p.join(projectRoot, 'android', 'app', 'src',
        'main', 'kotlin', pkg.replaceAll('.', '/'), 'mosaic_generated'));
    if (!kotlinDir.existsSync()) kotlinDir.createSync(recursive: true);

    final legacy = File(p.join(kotlinDir.path, 'HomeWidgetBridgeHelper.kt'));
    if (legacy.existsSync() &&
        legacy
            .readAsLinesSync()
            .take(3)
            .any((l) => l.contains(kotlinSentinel))) {
      legacy.deleteSync();
    }

    final providers = definitions
        .map((d) => '        "${kotlinEscape(d.name)}" to '
            '${_safeName(d.name)}Provider::class.java')
        .join(',\n');

    await File(p.join(kotlinDir.path, 'MosaicWidgets.kt'))
        .writeAsString('''$kotlinSentinel
package $pkg.mosaic_generated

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
$providers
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
            "No widget named \\"\$widgetName\\". Known: \${providers.keys.joinToString(", ")}"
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
    const val ACTION = "$pkg.MOSAIC_PERIODIC_UPDATE"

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
''');
  }

  /// Provider members that keep [def] on its `updateInterval` schedule, or an
  /// empty string when [androidAlarmIntervalMs] says it needs no alarm.
  ///
  /// [className] is the provider's Kotlin class name.
  String _periodicUpdateMembers(IRDefinition def, String className) {
    final interval = androidAlarmIntervalMs(def.updateInterval);
    if (interval == null) return '';
    return '''

    override fun onEnabled(context: Context) {
        super.onEnabled(context)
        MosaicPeriodicUpdates.ensureArmed(context, $className::class.java, ${interval}L)
    }

    override fun onDisabled(context: Context) {
        super.onDisabled(context)
        // The last widget of this provider is gone: stop the alarm, or it
        // keeps waking the app for nothing.
        MosaicPeriodicUpdates.cancel(context, $className::class.java)
    }
''';
  }

  /// Statement for `onUpdate` that keeps the alarm in step with [def].
  ///
  /// With an alarm it re-arms one lost to a reboot or force stop, or armed at
  /// an interval an app update changed. Without one it cancels any left armed
  /// by an earlier build that declared a shorter interval, which would
  /// otherwise keep waking the app with ticks the provider ignores.
  String _periodicUpdateRearm(IRDefinition def, String className) {
    final interval = androidAlarmIntervalMs(def.updateInterval);
    return interval == null
        ? '\n        MosaicPeriodicUpdates.cancel(context, $className::class.java)'
        : '\n        MosaicPeriodicUpdates.ensureArmed('
            'context, $className::class.java, ${interval}L)';
  }

  /// `onReceive` branch that turns an alarm tick into a redraw of [def]'s
  /// placed instances; empty when [def] has no alarm.
  String _periodicUpdateReceive(IRDefinition def) {
    if (androidAlarmIntervalMs(def.updateInterval) == null) return '';
    return '''
        if (intent.action == MosaicPeriodicUpdates.ACTION) {
            MosaicWidgets.refresh(context, "${kotlinEscape(def.name)}")
            return
        }
''';
  }
}
