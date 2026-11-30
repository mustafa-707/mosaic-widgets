import 'package:mosaic_widgets/src/core/core.dart';
import 'package:mosaic_widgets/src/ios/ios.dart';
import 'package:test/test.dart';
import 'support/fixtures.dart';
import 'support/gen_harness.dart';

MosaicConfig _config(Map<String, dynamic>? ios) => MosaicConfig.fromJson({
      'app': {
        'bundle_id': 'com.acme.app',
        'android_package': 'com.acme.app',
        'ios_app_group': 'group.com.acme.app.widgets',
      },
      'widgets': [
        {'name': 'Wide', 'entry': 'wide'},
        {'name': 'Tiny', 'entry': 'tiny', if (ios != null) 'ios': ios},
      ],
    });

IRDefinition _def(String name) => IRDefinition(
      name: name,
      root: IRNode.fromJson(text(name)),
      width: 2,
      height: 2,
      resizeMode: 'none',
    );

void main() {
  test('the picker is told how many cells the widget takes', () async {
    final result = await runAndroid([_def('Tiny')]);
    final info = result.file('android/app/src/main/res/xml/hw_tiny_info.xml');
    expect(info, contains('android:targetCellWidth="2"'));
    expect(info, contains('android:targetCellHeight="2"'));
  });

  test('ios is enabled unless a widget turns it off', () {
    expect(_config(null).widgets.last.ios.enabled, isTrue);
    expect(
        _config({
          'families': ['systemSmall']
        }).widgets.last.ios.enabled,
        isTrue);
    expect(_config({'enabled': false}).widgets.last.ios.enabled, isFalse);
  });

  test('a widget with ios disabled is not handed to the iOS generator', () {
    final generator = IosGenerator(
      config: _config({'enabled': false}),
      definitions: [_def('Wide'), _def('Tiny')],
    );
    expect(generator.definitions.map((d) => d.name), ['Wide']);
  });
}
