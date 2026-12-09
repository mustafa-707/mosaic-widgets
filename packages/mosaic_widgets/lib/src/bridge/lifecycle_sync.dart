import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../bridge.dart';

/// Receives the widget push tokens when they differ from the last delivery.
typedef MosaicPushTokensHandler = Future<void> Function(
    Map<String, String> tokens);

/// Receives an error raised while syncing widgets on foreground.
typedef MosaicLifecycleErrorHandler = void Function(
    Object error, StackTrace stackTrace);

/// Keeps home widgets in step with the app each time it comes to the
/// foreground.
///
/// Create one with [MosaicBridge.attachLifecycle]. While attached it syncs
/// once immediately and again on every [AppLifecycleState.resumed]:
///
/// * calls [MosaicBridge.refreshAll], at most once per `minInterval`, so rapid
///   resume flips do not burn the WidgetKit reload budget;
/// * when an `onWidgetPushTokens` handler is given, reads
///   [MosaicBridge.widgetPushTokens] and hands them over only when they
///   differ from the last successful delivery.
///
/// Only one sync is attached at a time: attaching again detaches the previous
/// one and returns a new handle with the new settings.
class MosaicLifecycleSync with WidgetsBindingObserver {
  MosaicLifecycleSync._({
    required this.refreshOnResume,
    required this.minInterval,
    required MosaicPushTokensHandler? onWidgetPushTokens,
    required MosaicLifecycleErrorHandler? onError,
  })  : _onWidgetPushTokens = onWidgetPushTokens,
        _onError = onError;

  static MosaicLifecycleSync? _active;

  /// Whether [MosaicBridge.refreshAll] runs on attach and on resume.
  final bool refreshOnResume;

  /// The minimum time between two [MosaicBridge.refreshAll] calls.
  final Duration minInterval;

  final MosaicPushTokensHandler? _onWidgetPushTokens;
  final MosaicLifecycleErrorHandler? _onError;

  bool _attached = false;
  DateTime? _lastRefresh;
  Map<String, String>? _lastTokens;
  Future<void>? _inFlight;

  /// The currently attached sync, or null when none is attached.
  static MosaicLifecycleSync? get active => _active;

  /// Whether this handle is still observing the app lifecycle.
  bool get isAttached => _attached;

  /// Attaches a new sync, replacing any attached one. See
  /// [MosaicBridge.attachLifecycle] for the parameters.
  static MosaicLifecycleSync attach({
    bool refreshOnResume = true,
    Duration minInterval = const Duration(minutes: 1),
    MosaicPushTokensHandler? onWidgetPushTokens,
    MosaicLifecycleErrorHandler? onError,
  }) {
    if (minInterval.isNegative) {
      throw ArgumentError.value(
          minInterval, 'minInterval', 'must not be negative');
    }
    _active?.detach();
    final sync = MosaicLifecycleSync._(
      refreshOnResume: refreshOnResume,
      minInterval: minInterval,
      onWidgetPushTokens: onWidgetPushTokens,
      onError: onError,
    );
    WidgetsBinding.instance.addObserver(sync);
    sync._attached = true;
    _active = sync;
    sync._sync();
    return sync;
  }

  /// Stops observing the app lifecycle. Safe to call more than once.
  void detach() {
    if (!_attached) return;
    _attached = false;
    WidgetsBinding.instance.removeObserver(this);
    if (identical(_active, this)) _active = null;
  }

  /// Completes when the sync currently running, if any, has finished.
  @visibleForTesting
  Future<void> get idle => _inFlight ?? Future<void>.value();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _sync();
  }

  void _sync() {
    if (!_attached || _inFlight != null) return;
    _inFlight = _run().whenComplete(() => _inFlight = null);
  }

  Future<void> _run() async {
    if (refreshOnResume && _refreshDue()) {
      _lastRefresh = DateTime.now();
      await _guard(MosaicBridge.refreshAll);
    }
    final onTokens = _onWidgetPushTokens;
    if (onTokens != null) {
      await _guard(() async {
        final tokens = await MosaicBridge.widgetPushTokens();
        if (!_attached || mapEquals(tokens, _lastTokens)) return;
        await onTokens(tokens);
        _lastTokens = Map<String, String>.of(tokens);
      });
    }
  }

  bool _refreshDue() {
    final last = _lastRefresh;
    return last == null || DateTime.now().difference(last) >= minInterval;
  }

  Future<void> _guard(Future<void> Function() step) async {
    try {
      await step();
    } catch (error, stack) {
      final onError = _onError;
      if (onError != null) {
        onError(error, stack);
      } else {
        FlutterError.reportError(FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'mosaic_widgets',
          context: ErrorDescription('while syncing widgets on app resume'),
        ));
      }
    }
  }
}
