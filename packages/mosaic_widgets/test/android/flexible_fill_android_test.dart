import 'package:test/test.dart';
import 'support/fixtures.dart';
import 'support/gen_harness.dart';

/// A flexible slot is sized by its parent, so a container in it must fill that
/// slot, as it does on iOS. Left `wrap_content` it shrank to its content and a
/// cover photo rendered as a thumbnail in the corner.
void main() {
  Map<String, dynamic> box() =>
      {
        '__type': 'HWContainer',
        'radius': 7.0,
        'background': {'hex': '#FF000000'},
        'child': text('x'),
      };
  Map<String, dynamic> flex(Map<String, dynamic> child) =>
      {'__type': 'HWFlexible', 'child': child};
  Map<String, dynamic> line(String type, Map<String, dynamic> child,
          {String? cross}) =>
      {
        '__type': type,
        if (cross != null) 'crossAxisAlignment': cross,
        'children': [child],
      };

  Future<String> layout(Map<String, dynamic> root) async =>
      (await runAndroid([
        irDef({'__type': 'HWContainer', 'child': root})
      ]))
          .file('android/app/src/main/res/layout/hw_testw.xml');

  /// `width height` of the rounded container, found by its clip id.
  String boxSize(String xml) {
    final m = RegExp(r'<FrameLayout[^>]*?@\+id/hw_clip[^>]*?'
            r'layout_width="(\w+)"\s+android:layout_height="(\w+)"')
        .firstMatch(xml)!;
    return '${m[1]} ${m[2]}';
  }

  /// Height of the first horizontal LinearLayout.
  String rowHeight(String xml) => RegExp(
          r'<LinearLayout\s+android:layout_width="\w+"\s+'
          r'android:layout_height="(\w+)"[^>]*?android:orientation="horizontal"')
      .firstMatch(xml)![1]!;

  test('a container in a flexible slot of a column fills it', () async {
    final xml = await layout(line('HWColumn', flex(box())));
    expect(boxSize(xml), 'match_parent match_parent');
  });

  test('in a plain row it fills the width only', () async {
    final xml = await layout(line('HWRow', flex(box())));
    expect(boxSize(xml), 'match_parent wrap_content');
  });

  test('in a stretched row it fills both axes', () async {
    final xml = await layout(line('HWRow', flex(box()), cross: 'stretch'));
    expect(boxSize(xml), 'match_parent match_parent');
  });

  test('a visibility between the slot and the container keeps the fill',
      () async {
    final xml = await layout(line('HWColumn',
        flex({'__type': 'HWVisibility', 'bind': bind('on'), 'child': box()})));
    expect(boxSize(xml), 'match_parent match_parent');
  });

  test('a stretched row that owns its box takes the full height', () async {
    final xml = await layout(line('HWRow', text('a'), cross: 'stretch'));
    expect(rowHeight(xml), 'match_parent');
  });

  test('a plain row, or a stretched row in a column, still wraps', () async {
    expect(rowHeight(await layout(line('HWRow', text('a')))), 'wrap_content');
    final nested =
        line('HWColumn', line('HWRow', text('a'), cross: 'stretch'));
    expect(rowHeight(await layout(nested)), 'wrap_content');
  });
}
