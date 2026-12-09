import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic_widgets/bridge.dart';

/// On Android the mosaic_bridge channel exists only on the Activity engine, so
/// refresh calls from a background isolate (an FCM background handler) find no
/// handler. That must surface as a typed error pointing at the native entry
/// point, not a bare MissingPluginException.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('mosaic_bridge');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() => messenger.setMockMethodCallHandler(channel, null));

  tearDown(() {
    MosaicLifecycleSync.active?.detach();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Matcher unavailable(String method) => isA<MosaicBridgeUnavailableException>()
      .having((e) => e.method, 'method', method)
      .having((e) => e.cause, 'cause', isA<MissingPluginException>())
      .having((e) => e.message, 'message',
          contains('MosaicWidgets.refreshAll(context)'))
      .having((e) => e.message, 'message', contains('docs/UPDATES.md'));

  test('refreshAll without a native handler throws the typed error', () async {
    await expectLater(
        MosaicBridge.refreshAll(), throwsA(unavailable('refreshAll')));
  });

  test('refresh without a native handler throws the typed error', () async {
    await expectLater(
        MosaicBridge.refresh('Weather'), throwsA(unavailable('refresh')));
  });

  test('toString names the cause', () async {
    try {
      await MosaicBridge.refreshAll();
      fail('expected MosaicBridgeUnavailableException');
    } on MosaicBridgeUnavailableException catch (e) {
      expect(e.toString(), startsWith('MosaicBridgeUnavailableException: '));
      expect(e.toString(), contains('MissingPluginException'));
    }
  });

  test('other platform errors pass through unchanged', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'UNKNOWN_WIDGET');
    });
    await expectLater(
        MosaicBridge.refresh('Nope'),
        throwsA(isA<PlatformException>()
            .having((e) => e.code, 'code', 'UNKNOWN_WIDGET')));
  });

  test('attachLifecycle reports the typed error to onError', () async {
    final errors = <Object>[];
    final sync =
        MosaicBridge.attachLifecycle(onError: (error, _) => errors.add(error));
    await sync.idle;
    expect(errors, [unavailable('refreshAll')]);
  });
}
