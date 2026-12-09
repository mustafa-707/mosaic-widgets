import 'dart:async';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:mosaic_widgets/src/cli/commands/doctor_command.dart';
import 'package:mosaic_widgets/src/core/core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

IRDefinition def(int? updateInterval) => IRDefinition.fromJson({
      'name': 'Weather',
      'root': {'__type': 'HWColumn', 'children': []},
      'updateInterval': updateInterval,
    });

void main() {
  late Directory root;
  late Directory previousCwd;

  setUp(() {
    previousCwd = Directory.current;
    root = Directory.systemTemp.createTempSync('mosaic_doctor_');
    File(p.join(root.path, 'mosaic.yaml')).writeAsStringSync('''
app:
  bundle_id: com.a.b
  android_package: com.a.b
  ios_app_group: group.com.a.b
widgets: []
''');
    Directory(p.join(root.path, 'ios')).createSync();
    Directory(p.join(root.path, 'android')).createSync();
    Directory.current = root;
    exitCode = 0;
  });

  tearDown(() {
    Directory.current = previousCwd;
    root.deleteSync(recursive: true);
    exitCode = 0;
  });

  /// Runs `doctor` with [loader], returning its output lines and exit code.
  Future<(List<String>, int)> runDoctor(WidgetDefinitionsLoader loader) async {
    exitCode = 0;
    final lines = <String>[];
    await runZoned(
      () => (CommandRunner<void>('mosaic', '')
            ..addCommand(DoctorCommand(loadDefinitions: loader)))
          .run(['doctor']),
      zoneSpecification: ZoneSpecification(
        print: (_, __, ___, line) => lines.add(line),
      ),
    );
    return (lines, exitCode);
  }

  Future<List<String>> intervalSection(WidgetDefinitionsLoader loader) async {
    final (lines, _) = await runDoctor(loader);
    final start = lines.indexOf('Checking update intervals...');
    final end = lines.indexOf('Doctor check complete.');
    expect(start, isNonNegative);
    expect(end, greaterThan(start));
    return lines.sublist(start + 1, end);
  }

  test('warns on iOS and Android for a 5-minute interval', () async {
    late String loadedRoot;
    final section = await intervalSection((config, projectRoot) async {
      loadedRoot = projectRoot;
      return [def(5 * 60 * 1000)];
    });
    expect(Directory(loadedRoot).resolveSymbolicLinksSync(),
        root.resolveSymbolicLinksSync());
    expect(section, hasLength(2));
    expect(section.every((l) => l.startsWith('! ')), isTrue);
    expect(section[0], contains('updateInterval to 5 min'));
    expect(section[0], contains('iOS will not honour it'));
    expect(section[1], contains('Android will not honour it'));
  });

  test('reports nothing to fix at 15 minutes', () async {
    final section =
        await intervalSection((_, __) async => [def(15 * 60 * 1000)]);
    expect(section, [
      '✓ Update intervals are within what each platform honours.',
    ]);
  });

  test('unloadable definitions print "not checked" and keep the exit code',
      () async {
    final (_, baseline) = await runDoctor((_, __) async => [def(null)]);

    final (lines, code) = await runDoctor(
        (_, __) async => throw StateError('runner exited with code 254'));

    final start = lines.indexOf('Checking update intervals...');
    expect(lines[start + 1],
        startsWith('! Update intervals not checked: the widget definitions '));
    expect(lines[start + 1], contains('runner exited with code 254'));
    expect(lines.last, 'Doctor check complete.');
    expect(code, baseline);
  });
}
