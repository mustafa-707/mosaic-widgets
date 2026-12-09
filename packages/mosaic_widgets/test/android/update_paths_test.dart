import 'dart:io';

import 'package:mosaic_widgets/src/android/android.dart';
import 'package:mosaic_widgets/src/core/core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fixtures.dart';
import 'support/gen_harness.dart';

/// Two ways a widget gets redrawn while the Flutter UI is not running.
///
/// Server push: the `mosaic_bridge` channel exists only once MainActivity has
/// configured an engine, so an FCM background handler had nothing to call.
/// `MosaicWidgets` is the Context-only entry point a FirebaseMessagingService
/// uses instead, and the channel delegates to it.
///
/// Periodic updates: the old alarm sent ACTION_APPWIDGET_UPDATE without widget
/// ids, which AppWidgetProvider ignores, used an exact-ish RTC repeat at
/// whatever interval was asked, and was never re-armed after a reboot.
void main() {
  const dir = 'android/app/src/main/kotlin/com/acme/app/mosaic_generated';

  IRDefinition withInterval(int? ms, {String name = 'TestW'}) => IRDefinition(
      name: name, root: IRNode.fromJson(text('hi')), updateInterval: ms);

  group('MosaicWidgets entry point', () {
    test('is an Activity-free object keyed by declared widget name', () async {
      final r = await runAndroid([irDef(text('a'), name: 'News')]);
      final kt = r.file('$dir/MosaicWidgets.kt');
      expect(kt, startsWith(kotlinSentinel));
      expect(kt, contains('object MosaicWidgets'));
      expect(kt, contains('fun refreshAll(context: Context)'));
      expect(kt, contains('fun refresh(context: Context, widgetName: String)'));
      expect(kt, contains('"News" to NewsProvider::class.java'));
      expect(kt, isNot(contains('import android.app.Activity')));
      expect(kt, isNot(contains('import io.flutter')));
    });

    test('an unknown widget name is an error, not a silent no-op', () async {
      final r = await runAndroid([irDef(text('a'))]);
      final kt = r.file('$dir/MosaicWidgets.kt');
      expect(kt, contains('requireNotNull(providers[widgetName])'));
      final plugin = r.file('$dir/MosaicPlugin.kt');
      final refresh = plugin.substring(plugin.indexOf('"refresh" ->'));
      expect(refresh, contains('"UNKNOWN_WIDGET"'));
    });

    test('updates carry the placed widget ids', () async {
      final kt =
          (await runAndroid([irDef(text('a'))])).file('$dir/MosaicWidgets.kt');
      expect(kt, contains('ACTION_APPWIDGET_UPDATE'));
      expect(
          kt, contains('putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)'));
    });

    test('the channel delegates, so there is one implementation', () async {
      final plugin =
          (await runAndroid([irDef(text('a'))])).file('$dir/MosaicPlugin.kt');
      expect(plugin, contains('MosaicWidgets.refreshAll(context)'));
      expect(plugin, contains('MosaicWidgets.refresh(context, widgetName)'));
      expect(plugin, isNot(contains('sendBroadcast')));
    });

    test('replaces a generated HomeWidgetBridgeHelper.kt', () async {
      final root = await Directory.systemTemp.createTemp('hw_update_paths_');
      final legacy = File(p.join(root.path, dir, 'HomeWidgetBridgeHelper.kt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('$kotlinSentinel\nobject HomeWidgetBridgeHelper\n');
      final r = await runAndroid([irDef(text('a'))], root: root);
      expect(legacy.existsSync(), isFalse);
      expect(r.exists('$dir/MosaicWidgets.kt'), isTrue);
    });

    test('keeps a hand-written HomeWidgetBridgeHelper.kt', () async {
      final root = await Directory.systemTemp.createTemp('hw_update_paths_');
      final own = File(p.join(root.path, dir, 'HomeWidgetBridgeHelper.kt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('object HomeWidgetBridgeHelper\n');
      await runAndroid([irDef(text('a'))], root: root);
      expect(own.existsSync(), isTrue);
    });
  });

  group('alarm interval', () {
    test('is never faster than the 15-minute floor', () {
      expect(androidAlarmIntervalMs(60000), androidMinUpdateIntervalMs);
      expect(androidAlarmIntervalMs(1), androidMinUpdateIntervalMs);
      expect(androidAlarmIntervalMs(20 * 60000), 20 * 60000);
    });

    test('is unused where updatePeriodMillis already delivers', () {
      expect(androidAlarmIntervalMs(null), isNull);
      expect(androidAlarmIntervalMs(androidUpdatePeriodFloorMs), isNull);
      expect(androidAlarmIntervalMs(2 * 3600000), isNull);
    });
  });

  group('periodic provider', () {
    test('arms an inexact, non-waking alarm at the clamped interval', () async {
      final r = await runAndroid([withInterval(60000)]);
      final kt = r.file('$dir/TestWProvider.kt');
      expect(kt, contains('TestWProvider::class.java, 900000L)'));
      expect(kt, isNot(contains('60000L')));
      final helper = r.file('$dir/MosaicWidgets.kt');
      expect(helper, contains('setInexactRepeating('));
      expect(helper, contains('AlarmManager.ELAPSED_REALTIME,'));
      expect(helper, isNot(contains('setRepeating(')));
      expect(helper, isNot(contains('_WAKEUP')));
    });

    test('re-arms from onUpdate without pushing an armed alarm back', () async {
      final r = await runAndroid([withInterval(20 * 60000)]);
      final kt = r.file('$dir/TestWProvider.kt');
      final onUpdate = kt.substring(kt.indexOf('override fun onUpdate'),
          kt.indexOf('override fun onReceive'));
      expect(
          onUpdate,
          contains(
              'MosaicPeriodicUpdates.ensureArmed(context, TestWProvider::class.java, 1200000L)'));
      final helper = r.file('$dir/MosaicWidgets.kt');
      final ensure = helper.substring(helper.indexOf('fun ensureArmed'));
      final guard = ensure.indexOf('if (armed(context, provider) != null &&');
      expect(guard, greaterThanOrEqualTo(0));
      expect(guard, lessThan(ensure.indexOf('setInexactRepeating')));
      expect(helper, contains('PendingIntent.FLAG_NO_CREATE'));
    });

    test('an alarm tick redraws this widget through MosaicWidgets', () async {
      final r = await runAndroid([withInterval(60000)]);
      final kt = r.file('$dir/TestWProvider.kt');
      final receive = kt.substring(kt.indexOf('override fun onReceive'));
      expect(
          receive, contains('intent.action == MosaicPeriodicUpdates.ACTION'));
      expect(receive, contains('MosaicWidgets.refresh(context, "TestW")'));
      expect(r.file('$dir/MosaicWidgets.kt'),
          contains('const val ACTION = "com.acme.app.MOSAIC_PERIODIC_UPDATE"'));
    });

    test('an interval changed by an app update re-arms the alarm', () async {
      // Alarms survive app updates, so existence alone would keep the old one.
      final helper = (await runAndroid([withInterval(60000)]))
          .file('$dir/MosaicWidgets.kt');
      expect(helper, contains('getLong(key, 0L) == intervalMillis) return'));
      expect(helper, contains('putLong(key, intervalMillis)'));
    });

    test('the id-less alarm of earlier builds is cancelled', () async {
      final helper = (await runAndroid([withInterval(60000)]))
          .file('$dir/MosaicWidgets.kt');
      final legacy = helper.substring(helper.indexOf('fun cancelLegacy'));
      expect(legacy,
          contains('setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)'));
      expect(legacy, contains('alarmManager(context).cancel(legacy)'));
      for (final fn in ['fun ensureArmed', 'fun cancel(']) {
        final body = helper.substring(helper.indexOf(fn));
        expect(body.indexOf('cancelLegacy(context, provider)'),
            lessThan(body.indexOf('\n    }')),
            reason: '$fn must clear the legacy alarm');
      }
    });

    test('a 30-minute or longer interval relies on updatePeriodMillis alone',
        () async {
      final r = await runAndroid([withInterval(3600000)]);
      final kt = r.file('$dir/TestWProvider.kt');
      expect(kt, isNot(contains('ensureArmed')));
      expect(kt, isNot(contains('MosaicPeriodicUpdates.ACTION')));
      expect(kt, contains('MosaicPeriodicUpdates.cancel('));
      expect(kt, isNot(contains('onEnabled')));
      expect(r.file('android/app/src/main/res/xml/hw_testw_info.xml'),
          contains('android:updatePeriodMillis="3600000"'));
    });
  });
}
