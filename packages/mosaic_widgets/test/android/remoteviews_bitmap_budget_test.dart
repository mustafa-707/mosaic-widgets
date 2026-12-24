import 'package:test/test.dart';
import 'package:mosaic_widgets/src/core/core.dart';
import 'support/fixtures.dart';
import 'support/gen_harness.dart';

/// RemoteViews travels over a Binder transaction with a hard size limit. Exceed
/// it and the launcher drops the **entire** update: the widget renders only its
/// static layout, every bound value disappears at once, and nothing is logged.
///
/// This actually happened — a 4.3 MB news photo decoded at full resolution
/// blanked the whole News widget, which looked for all the world like a data
/// problem. Every path that hands a bitmap to RemoteViews is pinned here.
void main() {
  String provider(r) => r.file(
      'android/app/src/main/kotlin/com/acme/app/mosaic_generated/TestWProvider.kt');
  String core(r) => r.file(
      'android/app/src/main/kotlin/com/acme/app/mosaic_generated/MosaicRefreshSources.kt');

  group('network images', () {
    test('are decoded downsampled, never at full resolution', () async {
      final r = await runAndroid([
        irDef({'__type': 'HWNetworkImage', 'url': bind('photo')})
      ]);
      expect(provider(r), contains('decodeSampled'));
      // The naive call is what blew the budget.
      expect(provider(r), isNot(contains('BitmapFactory.decodeFile(netFile')));
    });

    test('bounds are read before the pixels', () async {
      // Decoding to measure would allocate the very bitmap we are avoiding.
      final r = await runAndroid([
        irDef({'__type': 'HWNetworkImage', 'url': bind('photo')})
      ]);
      expect(core(r), contains('inJustDecodeBounds = true'));
      expect(core(r), contains('inSampleSize'));
    });

    test('a failed decode is skipped rather than set as null', () async {
      final r = await runAndroid([
        irDef({'__type': 'HWNetworkImage', 'url': bind('photo')})
      ]);
      expect(provider(r), contains('?.let { views.setImageViewBitmap'));
    });

    // A four-offer widget with compact, root and large trees set all 14 of its
    // images on all three API 31+ size variants, each from a fresh decode: 42
    // bitmaps, ~11.8 MB, against a ~7 MB system limit on a 720p phone. The
    // update was rejected and the widget's receiver crashed.
    IRDefinition sized() {
      IRNode tree(List<String> keys) => IRNode.fromJson({
            '__type': 'HWColumn',
            'children': [
              for (final k in keys) {'__type': 'HWNetworkImage', 'url': bind(k)}
            ],
          });
      return IRDefinition(
        name: 'TestW',
        root: tree(['a', 'b']),
        compactRoot: tree(['a']),
        largeRoot: tree(['a', 'b', 'c']),
        width: 4,
        height: 2,
      );
    }

    test('each image is set only while building the layout holding it',
        () async {
      final kt = provider(await runAndroid([sized()]));
      final gates = RegExp(r'if \(layoutRes == R\.layout\.(\w+)\) \{\s*'
              r'val netUrl_\w+ = MosaicData\.resolveString\(context, "(\w)"\)')
          .allMatches(kt)
          .map((m) => '${m[1]}:${m[2]}')
          .toList();
      expect(
          gates,
          unorderedEquals([
            'hw_testw:a',
            'hw_testw:b',
            'hw_testw_compact:a',
            'hw_testw_large:a',
            'hw_testw_large:b',
            'hw_testw_large:c',
          ]));
    });

    test('a file is decoded once per update and shared by every variant',
        () async {
      final kt = provider(await runAndroid([sized()]));
      expect(
          kt,
          contains(
              'val bitmaps = HashMap<String, android.graphics.Bitmap?>()'));
      expect(kt, contains('bitmaps.getOrPut('));
      // Every size variant gets the same map, so the same instance.
      expect(
          RegExp(r'buildViews\([^)]*R\.layout\.\w+\)').hasMatch(kt), isFalse);
      expect(RegExp(r'buildViews\([^)]*, bitmaps\)').allMatches(kt).length, 4);
    });
  });

  group('measured budget', () {
    IRDefinition two() => irDef({
          '__type': 'HWColumn',
          'children': [
            {'__type': 'HWNetworkImage', 'url': bind('a')},
            {'__type': 'HWNetworkImage', 'url': bind('b')},
          ],
        });

    test('each image gets a share of the screen budget, counted per view',
        () async {
      final r = await runAndroid([two()]);
      expect(core(r), contains('widthPixels'));
      expect(core(r), contains('* 4 / imageViews'));
      expect(provider(r), contains('bitmapAllowance(context, 2)'));
    });

    test('the decoded byte count is checked, not assumed', () async {
      final r = await runAndroid([two()]);
      expect(core(r), contains('allocationByteCount > maxBytes'));
      expect(core(r), contains('createScaledBitmap'));
    });

    test('unreadable bounds never fall through to a full-size decode',
        () async {
      final r = await runAndroid([two()]);
      expect(core(r), contains('if (longest <= 0) return null'));
    });

    test('a download is published only when complete', () async {
      final r = await runAndroid([two()]);
      expect(core(r), contains('partial.renameTo(target)'));
      expect(core(r), isNot(contains('target.outputStream()')));
    });

    test('a rejected update does not crash the receiver', () async {
      final r = await runAndroid([two()]);
      expect(provider(r), contains('catch (e: IllegalArgumentException)'));
    });
  });

  group('charts', () {
    test('both chart kinds go through the clamped size helper', () async {
      // dp * 3 unclamped is ~5.8 MB on a 5x5 tile — the same failure, waiting.
      for (final node in [
        {
          '__type': 'HWSparkline',
          'bind': bind('series'),
          'strokeWidth': 2,
          'fill': false,
        },
        {
          '__type': 'HWBarChart',
          'bind': bind('series'),
          'spacing': 3,
          'radius': 2,
        },
      ]) {
        final r = await runAndroid([irDef(node)]);
        expect(provider(r), contains('chartBitmapSize'),
            reason: '${node['__type']} bypasses the budget');
        expect(provider(r), isNot(contains('.coerceAtLeast(40) * 3')));
      }
    });

    test('the budget preserves aspect ratio', () async {
      // Clamping one axis only would stretch the chart.
      final r = await runAndroid([
        irDef({'__type': 'HWSparkline', 'bind': bind('series')})
      ]);
      expect(core(r), contains('kotlin.math.sqrt'));
    });

    test('the budget leaves room for more than one bitmap', () async {
      final r = await runAndroid([
        irDef({'__type': 'HWSparkline', 'bind': bind('series')})
      ]);
      expect(core(r), contains('maxPx = 60_000'));
    });
  });
}
