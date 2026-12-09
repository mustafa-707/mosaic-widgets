import 'dart:io';

import 'package:mosaic_widgets/src/cli/update_interval_check.dart';
import 'package:mosaic_widgets/src/core/core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

IRDefinition def(int? updateInterval, {String name = 'Weather'}) =>
    IRDefinition.fromJson({
      'name': name,
      'root': {'__type': 'HWColumn', 'children': []},
      'updateInterval': updateInterval,
    });

void main() {
  const fifteenMin = 15 * 60 * 1000;

  List<String> messages(List<IRDefinition> defs,
          {bool ios = true, bool android = true}) =>
      validateUpdateIntervals(defs, ios: ios, android: android)
          .map((e) => e.message)
          .toList();

  test('the floor is 15 minutes', () {
    expect(minimumHonouredUpdateInterval, const Duration(minutes: 15));
  });

  test('warns once per enabled platform below the floor, never fatally', () {
    final problems = validateUpdateIntervals([def(fifteenMin - 1)],
        ios: true, android: true);
    expect(problems, hasLength(2));
    expect(problems.every((e) => !e.fatal), isTrue);
  });

  test('accepts exactly the floor, longer intervals and no interval', () {
    expect(
        messages([def(fifteenMin), def(60 * 60 * 1000), def(null)]), isEmpty);
  });

  test('iOS message names widget, interval, budget, floor and alternatives',
      () {
    final m = messages([def(5 * 60 * 1000)], android: false).single;
    expect(m, contains('Widget "Weather" sets updateInterval to 5 min'));
    expect(m, contains('iOS'));
    expect(m, contains('40–70 reloads a day'));
    expect(m, contains('about every 15 min'));
    expect(m, contains('docs/UPDATES.md'));
    expect(m, contains("MosaicBridge.refresh('Weather')"));
    expect(m, contains('push a refresh'));
  });

  test('Android message names the 15 min floor, Doze and the 30 min manifest',
      () {
    final m = messages([def(5 * 60 * 1000)], ios: false).single;
    expect(m, contains('Widget "Weather" sets updateInterval to 5 min'));
    expect(m, contains('Android'));
    expect(m, contains('15 min floor'));
    expect(m, contains('Doze/App Standby'));
    expect(m, contains('updatePeriodMillis floor is 30 min'));
    expect(m, contains('docs/UPDATES.md'));
  });

  test('sub-minute intervals are not rendered as 0 min', () {
    expect(messages([def(30 * 1000)], android: false).single,
        contains('updateInterval to 30 s'));
    expect(messages([def(90 * 1000 + 500)], android: false).single,
        contains('updateInterval to 90500 ms'));
  });

  test('no platform enabled means no warnings', () {
    expect(messages([def(1000)], ios: false, android: false), isEmpty);
  });

  group('project platforms', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('mosaic_interval_'));
    tearDown(() => root.deleteSync(recursive: true));

    test('only platforms whose host folder exists are checked', () {
      Directory(p.join(root.path, 'android')).createSync();
      final ms = validateProjectUpdateIntervals([def(60 * 1000)], root.path)
          .map((e) => e.message);
      expect(ms, hasLength(1));
      expect(ms.single, contains('Android'));
    });

    test('both folders present warns for both', () {
      Directory(p.join(root.path, 'android')).createSync();
      Directory(p.join(root.path, 'ios')).createSync();
      expect(validateProjectUpdateIntervals([def(60 * 1000)], root.path),
          hasLength(2));
    });
  });
}
