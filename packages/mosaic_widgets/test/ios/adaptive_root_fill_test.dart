import 'package:test/test.dart';

import 'support/fixtures.dart';
import 'support/gen_harness.dart';

void main() {
  test('an adaptive root fills the tile like the container it resolves to',
      () async {
    final tile = container(text('hi'), extra: {
      'background': {'hex': '#4A90D9', 'opacity': 1.0},
      'radius': 20.0,
    });
    final plain = await runIos([irDef(tile)]);
    final adaptive = await runIos([
      irDef({'__type': 'HWAdaptive', 'ios': tile, 'android': text('other')})
    ]);

    expect(adaptive.swiftForTestW(), plain.swiftForTestW());
  });
}
