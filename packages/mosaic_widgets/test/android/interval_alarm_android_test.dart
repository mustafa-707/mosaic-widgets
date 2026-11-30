import 'package:mosaic_widgets/src/core/core.dart';
import 'package:test/test.dart';
import 'support/fixtures.dart';
import 'support/gen_harness.dart';

/// `AppWidgetProvider` calls `onUpdate` for ACTION_APPWIDGET_UPDATE only when
/// the intent carries EXTRA_APPWIDGET_IDS. The interval alarm cannot know the
/// ids when it is armed, so the provider has to look them up when it fires.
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
    expect(kt, contains('!intent.hasExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS)'));
    expect(kt, contains('getAppWidgetIds('));
    expect(kt, contains('onUpdate(context, manager, ids)'));
  });

  test('a widget without an interval has no alarm branch', () async {
    expect(await provider(), isNot(contains('getAppWidgetIds(')));
  });
}
