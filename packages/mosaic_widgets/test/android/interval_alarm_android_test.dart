import 'package:mosaic_widgets/src/core/core.dart';
import 'package:test/test.dart';
import 'support/fixtures.dart';
import 'support/gen_harness.dart';

/// `AppWidgetProvider` calls `onUpdate` for ACTION_APPWIDGET_UPDATE only when
/// the intent carries EXTRA_APPWIDGET_IDS, and an alarm cannot know the ids
/// when it is armed. 0.5.3 handled an id-less ACTION_APPWIDGET_UPDATE in the
/// provider; the alarm now delivers its own action, which redraws the widgets
/// that exist when it fires, so the id-less branch is gone.
void main() {
  Future<String> provider({int? interval}) async => (await runAndroid([
        IRDefinition(
          name: 'TestW',
          root: IRNode.fromJson(text('x')),
          width: 4,
          height: 2,
          updateInterval: interval,
        )
      ]))
          .file('android/app/src/main/kotlin/com/acme/app/mosaic_generated/'
              'TestWProvider.kt');

  test('the interval alarm redraws the widgets that exist when it fires',
      () async {
    final kt = await provider(interval: 300000);
    expect(kt, contains('intent.action == MosaicPeriodicUpdates.ACTION'));
    expect(kt, contains('MosaicWidgets.refresh(context, "TestW")'));
    expect(
      kt,
      isNot(contains('!intent.hasExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS)')),
    );
  });

  test('a widget without an interval has no alarm branch', () async {
    expect(
      await provider(),
      isNot(contains('intent.action == MosaicPeriodicUpdates.ACTION')),
    );
  });
}
