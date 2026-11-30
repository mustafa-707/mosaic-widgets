import 'package:mosaic_widgets/src/core/core.dart';
import 'package:test/test.dart';
import 'support/fixtures.dart';
import 'support/gen_harness.dart';

IRDefinition _def({bool compact = true, String resizeMode = 'both'}) =>
    IRDefinition(
      name: 'TestW',
      root: IRNode.fromJson(text('medium')),
      compactRoot: compact ? IRNode.fromJson(text('small')) : null,
      width: 4,
      height: 2,
      resizeMode: resizeMode,
    );

Future<String> _info(IRDefinition def) async => (await runAndroid([def]))
    .file('android/app/src/main/res/xml/hw_testw_info.xml');

void main() {
  test('a compact tree lets the launcher shrink the widget to 2x2', () async {
    final info = await _info(_def());
    expect(info, contains('android:minResizeWidth="110dp"'));
    expect(info, contains('android:minResizeHeight="110dp"'));
  });

  test('without a compact tree the declared size stays the minimum', () async {
    expect(await _info(_def(compact: false)), isNot(contains('minResize')));
  });

  test('only the axes the widget can resize get a resize minimum', () async {
    final info = await _info(_def(resizeMode: 'horizontal'));
    expect(info, contains('android:minResizeWidth="110dp"'));
    expect(info, isNot(contains('minResizeHeight')));
    expect(await _info(_def(resizeMode: 'none')), isNot(contains('minResize')));
  });
}
