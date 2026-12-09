import 'package:mosaic_widgets/src/core/core.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';
import 'support/gen_harness.dart';

/// A configurable (AppIntent) widget's timeline must fetch exactly like a static
/// one: run its `refresh:` sources, prefetch network images, and retry in a
/// minute when a picture did not arrive.
void main() {
  Map<String, dynamic> tree() => container({
        '__type': 'HWColumn',
        'children': [
          text(bind('city')),
          {'__type': 'HWNetworkImage', 'url': bind('city_photo')},
          {'__type': 'HWNetworkImage', 'url': 'https://cdn.example.com/a.jpg'},
        ]
      });

  String timelineOf(String swift) {
    final start = swift.indexOf('func timeline(for configuration:');
    expect(start, isNonNegative);
    return swift.substring(start, swift.indexOf('private static let appGroup'));
  }

  test('runs refresh sources, then prefetches images, then renders', () async {
    final r = await runIos([
      irDefWithParams(tree(),
          params: [param('city', 'text', defaultValue: 'SF')])
    ]);
    final t = timelineOf(r.swiftForTestW());

    expect(
        t,
        contains('await MosaicRefreshSources.run('
            'keys: ["city", "city_photo", "global_url"])'));
    expect(t, contains('await MosaicImageCache.prefetch('));
    expect(t, contains('"https://cdn.example.com/a.jpg"'));
    // A bound URL resolves against the configured data, so a param or a value
    // fetched in this pass is downloaded now.
    expect(t, contains('mosaicStr(mergedData(configuration)["city_photo"])'));
    expect(t.indexOf('MosaicRefreshSources.run'),
        lessThan(t.indexOf('MosaicImageCache.prefetch')));
    expect(
        t.indexOf('MosaicImageCache.prefetch'),
        lessThan(t.indexOf('TestWEntry(date: Date(), '
            'data: mergedData(configuration))')));
    expect(t, contains('return timeline'));
  });

  test('without an interval, a missing image retries in a minute', () async {
    final r = await runIos([
      irDefWithParams(tree(), params: [param('city', 'text')])
    ]);
    final t = timelineOf(r.swiftForTestW());
    expect(
        t,
        contains('imagesReady ? .atEnd : .after('
            'Date().addingTimeInterval(60))'));
  });

  test('with an interval, a missing image caps the wait at a minute', () async {
    final def = IRDefinition(
      name: 'TestW',
      root: IRNode.fromJson(tree()),
      params: [param('city', 'text')],
      updateInterval: 900000,
    );
    final t = timelineOf((await runIos([def])).swiftForTestW());
    expect(t, contains('let interval: TimeInterval = 900'));
    expect(t, contains('imagesReady ? interval : min(interval, 60)'));
  });

  test('static and configurable providers emit the same fetch body', () async {
    final staticSwift = (await runIos([irDef(tree())])).swiftForTestW();
    final configSwift = (await runIos([
      irDefWithParams(tree(), params: [param('city', 'text')])
    ]))
        .swiftForTestW();

    String fetchLines(String swift, String from) => swift
        .substring(swift.indexOf(from))
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .skipWhile((l) => !l.startsWith('await MosaicRefreshSources.run'))
        .takeWhile(
            (l) => !l.startsWith('completion(') && l != 'return timeline')
        .join('\n')
        .replaceAll('loadData()', 'DATA')
        .replaceAll('mergedData(configuration)', 'DATA');

    expect(fetchLines(configSwift, 'func timeline(for configuration:'),
        fetchLines(staticSwift, 'func getTimeline'));
  });
}
