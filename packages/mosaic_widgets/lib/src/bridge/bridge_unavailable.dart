import 'package:flutter/services.dart';

import '../../bridge.dart';

/// Thrown by [MosaicBridge.refresh] and [MosaicBridge.refreshAll] when no
/// native handler serves the `mosaic_bridge` channel in this isolate.
///
/// The usual cause on Android is calling from a Dart background isolate, such
/// as a `FirebaseMessaging.onBackgroundMessage` handler: the generated
/// `MosaicPlugin` registers the channel only on the engine `MainActivity`
/// configures, so a background engine has no handler. Redraw from native code
/// there instead, with `MosaicWidgets.refreshAll(context)` (or
/// `MosaicWidgets.refresh(context, name)`) from a `FirebaseMessagingService`;
/// see `docs/UPDATES.md`, "Keeping widgets fresh". On either platform it also
/// means `MosaicPlugin` was never registered with the engine making the call.
///
/// [cause] is the original [MissingPluginException].
class MosaicBridgeUnavailableException implements Exception {
  /// Creates the exception for the channel [method] that had no handler.
  const MosaicBridgeUnavailableException(this.method, this.cause);

  /// The `mosaic_bridge` method that had no native handler, such as
  /// `refreshAll`.
  final String method;

  /// The exception the method channel raised.
  final MissingPluginException cause;

  /// Explains the failure and how to redraw without the channel.
  String get message =>
      'MosaicBridge.$method has no native handler in this isolate. '
      'The mosaic_bridge channel is registered only on the engine where '
      'MosaicPlugin is registered (on Android, the one MainActivity '
      'configures), so it is unavailable in a background isolate such as a '
      'FirebaseMessaging.onBackgroundMessage handler. Redraw from native code '
      'with MosaicWidgets.refreshAll(context) instead; see docs/UPDATES.md, '
      '"Keeping widgets fresh".';

  @override
  String toString() =>
      'MosaicBridgeUnavailableException: $message (cause: $cause)';
}

/// Runs [call], turning a [MissingPluginException] into a
/// [MosaicBridgeUnavailableException] for [method] that keeps the original as
/// [MosaicBridgeUnavailableException.cause] and its stack trace.
Future<T> guardBridgeAvailable<T>(
    String method, Future<T> Function() call) async {
  try {
    return await call();
  } on MissingPluginException catch (error, stack) {
    Error.throwWithStackTrace(
        MosaicBridgeUnavailableException(method, error), stack);
  }
}
