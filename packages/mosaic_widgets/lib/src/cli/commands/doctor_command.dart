// A command-line tool: stdout is its user interface, so `print` is the
// intended output mechanism rather than a stray debug statement.
// ignore_for_file: avoid_print

import 'dart:io';
import 'package:args/command_runner.dart';
import 'package:mosaic_widgets/src/core/core.dart';
import '../fixes.dart';
import '../update_interval_check.dart';
import '../validate.dart';
import 'build_command.dart' show resolveConfigFile;

/// Executes the widget definitions named by [config] in the project at
/// [projectRoot] and returns their IR, as `build` does.
typedef WidgetDefinitionsLoader = Future<List<IRDefinition>> Function(
  MosaicConfig config,
  String projectRoot,
);

/// Runs each widget entry through [WidgetRunner] in a child Dart process.
Future<List<IRDefinition>> runWidgetDefinitions(
  MosaicConfig config,
  String projectRoot,
) async {
  final ir =
      await WidgetRunner(config: config, projectRoot: projectRoot).runAll();
  return ir.widgets.map(IRDefinition.fromJson).toList();
}

/// `mosaic doctor`: reports on the project's configuration, native wiring and
/// widget update intervals, optionally repairing what it can with `--fix`.
class DoctorCommand extends Command {
  @override
  final name = 'doctor';
  @override
  final description = 'Validates the project setup and configuration.';

  /// Produces the widget IR the update-interval check inspects.
  final WidgetDefinitionsLoader _loadDefinitions;

  /// Creates the command. [loadDefinitions] defaults to executing the real
  /// widget entries via [runWidgetDefinitions].
  DoctorCommand({
    WidgetDefinitionsLoader loadDefinitions = runWidgetDefinitions,
  }) : _loadDefinitions = loadDefinitions {
    argParser.addFlag(
      'fix',
      negatable: false,
      help: 'Repair the problems that have one unambiguous answer, then\n'
          're-check. Xcode target changes are never made for you.',
    );
  }

  @override
  Future<void> run() async {
    print('Checking mosaic.yaml...');
    final configFile = resolveConfigFile();
    if (configFile == null) {
      print('✗ mosaic.yaml not found.');
      return;
    }
    print('✓ ${configFile.path} found.');

    try {
      final config = MosaicConfig.fromYaml(await configFile.readAsString());
      print('✓ Configuration is valid.');

      print('Checking widget entries...');
      for (final widget in config.widgets) {
        final entryFile = File(widget.entry);
        if (!entryFile.existsSync()) {
          print(
            '✗ Entry file not found for widget "${widget.name}": ${widget.entry}',
          );
        } else {
          print('✓ Widget "${widget.name}" entry found.');
        }
      }
    } catch (e) {
      print('✗ Configuration error: $e');
    }

    print('Checking native directories...');
    final androidRes = Directory('android/app/src/main/res');
    if (androidRes.existsSync()) {
      print('✓ Android resources found.');
    } else {
      print(
        '! Android resources not found. Android widgets will not be generated.',
      );
    }

    // Only that the generated Swift is on disk — whether an Xcode target
    // actually compiles it is checked under "native wiring" below, because the
    // directory is created by `build` and so proves nothing on its own.
    final iosExtension = Directory('ios/HomeWidgetExtension');
    if (iosExtension.existsSync()) {
      print('✓ iOS HomeWidgetExtension sources present.');
    } else {
      print(
        '! ios/HomeWidgetExtension not found. Run `dart run mosaic_widgets:mosaic build` to '
        'generate the iOS sources.',
      );
    }

    // Setup problems that otherwise surface as a native build failure or, worse,
    // a silently empty widget at runtime.
    print('Checking native wiring...');
    var fatal = false;
    try {
      var config = MosaicConfig.fromYaml(await configFile.readAsString());

      if (argResults!['fix'] as bool) {
        final applied = applyFixes(config, Directory.current.path);
        if (applied.isEmpty) {
          print('Nothing to fix automatically.');
        } else {
          for (final fix in applied) {
            print('🔧 ${fix.message}');
          }
          // A fix may have rewritten mosaic.yaml, so re-read before validating.
          config = MosaicConfig.fromYaml(await configFile.readAsString());
        }
      }

      final problems = validateProject(config, Directory.current.path);
      if (problems.isEmpty) {
        print('✓ App Group, host plugin and refresh sources look correct.');
      }
      for (final problem in problems) {
        print('${problem.fatal ? '✗' : '!'} ${problem.message}');
        fatal |= problem.fatal;
      }
      if (fatal && !(argResults!['fix'] as bool)) {
        print('');
        print(
            'Some of these can be repaired: `dart run mosaic_widgets:mosaic doctor --fix`.');
      }
    } catch (_) {
      // Config errors are already reported above.
    }

    // Needs the widget IR, so the definitions are executed as `build` would.
    print('Checking update intervals...');
    try {
      final config = MosaicConfig.fromYaml(await configFile.readAsString());
      final definitions =
          await _loadDefinitions(config, Directory.current.path);
      final problems =
          validateProjectUpdateIntervals(definitions, Directory.current.path);
      if (problems.isEmpty) {
        print('✓ Update intervals are within what each platform honours.');
      }
      for (final problem in problems) {
        print('! ${problem.message}');
      }
    } catch (e) {
      print('! Update intervals not checked: the widget definitions could not '
          'be executed: $e');
    }

    print('Doctor check complete.');
    if (fatal) exitCode = 1;
  }
}
