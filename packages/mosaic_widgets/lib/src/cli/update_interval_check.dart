import 'dart:io';

import 'package:mosaic_widgets/src/core/core.dart';
import 'package:path/path.dart' as p;

import 'validate.dart';

/// The shortest `updateInterval` either platform actually honours.
///
/// iOS: WidgetKit treats the timeline's next-reload date as a hint and budgets
/// roughly 40–70 reloads a day per widget, so anything shorter is ~15 minutes
/// at best. Android: scheduled background work has a 15-minute floor and
/// Doze/App Standby defer it further; the manifest `updatePeriodMillis` floor
/// is 30 minutes.
const Duration minimumHonouredUpdateInterval = Duration(minutes: 15);

/// Warns about every widget in [definitions] whose `updateInterval` is shorter
/// than [minimumHonouredUpdateInterval], once per enabled platform.
///
/// [ios] and [android] say which platforms the project ships widgets on. The
/// returned problems are never fatal: a short interval still builds, it just
/// will not refresh as often as asked.
List<Problem> validateUpdateIntervals(
  List<IRDefinition> definitions, {
  required bool ios,
  required bool android,
}) {
  final floor = minimumHonouredUpdateInterval.inMilliseconds;
  final problems = <Problem>[];
  for (final def in definitions) {
    final interval = def.updateInterval;
    if (interval == null || interval >= floor) continue;
    final requested =
        'Widget "${def.name}" sets updateInterval to ${_describe(interval)}';
    final alternative = 'See docs/UPDATES.md; for fresher data, push a refresh '
        'from your server or call MosaicBridge.refresh(\'${def.name}\') when '
        'the app resumes.';
    if (ios) {
      problems.add(Problem(
        '$requested, but iOS will not honour it: WidgetKit treats the timeline '
        'date as a hint and budgets roughly 40–70 reloads a day per widget, so '
        'the effective rate is about every '
        '${_describe(floor)} at best, often slower. $alternative',
      ));
    }
    if (android) {
      problems.add(Problem(
        '$requested, but Android will not honour it: scheduled widget updates '
        'have a ${_describe(floor)} floor and Doze/App Standby defer them '
        'further (the manifest updatePeriodMillis floor is 30 min), so the '
        'effective rate is about every ${_describe(floor)} at best. '
        '$alternative',
      ));
    }
  }
  return problems;
}

/// [validateUpdateIntervals] for the project at [projectRoot], treating a
/// platform as enabled when its Flutter host folder (`ios/`, `android/`)
/// exists — the same signal `doctor` reports on.
List<Problem> validateProjectUpdateIntervals(
  List<IRDefinition> definitions,
  String projectRoot,
) =>
    validateUpdateIntervals(
      definitions,
      ios: Directory(p.join(projectRoot, 'ios')).existsSync(),
      android: Directory(p.join(projectRoot, 'android')).existsSync(),
    );

/// Renders [ms] in the largest whole unit, so a sub-minute interval never
/// reads as "0 min".
String _describe(int ms) {
  if (ms % Duration.millisecondsPerMinute == 0) {
    return '${ms ~/ Duration.millisecondsPerMinute} min';
  }
  if (ms % Duration.millisecondsPerSecond == 0) {
    return '${ms ~/ Duration.millisecondsPerSecond} s';
  }
  return '$ms ms';
}
