import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic_widgets/bridge.dart';

/// Widgets go stale while the app is backgrounded, and widget push tokens can
/// rotate. The lifecycle sync refreshes and re-collects on every foreground,
/// without spending the WidgetKit reload budget on rapid resume flips.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('mosaic_bridge');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<String> calls;
  late Map<String, String> tokens;
  Object? refreshError;

  setUp(() {
    calls = [];
    tokens = {'Weather': 'aaa'};
    refreshError = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'refreshAll' && refreshError != null) {
        throw refreshError!;
      }
      if (call.method == 'widgetPushTokens') return tokens;
      return null;
    });
  });

  tearDown(() {
    MosaicLifecycleSync.active?.detach();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> resume(MosaicLifecycleSync sync) async {
    final binding = WidgetsBinding.instance;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await sync.idle;
  }

  test('refreshes once on attach and again on resume', () async {
    final sync = MosaicBridge.attachLifecycle(minInterval: Duration.zero);
    await sync.idle;
    expect(calls, ['refreshAll']);

    await resume(sync);
    expect(calls, ['refreshAll', 'refreshAll']);
  });

  test('throttles refreshAll within minInterval', () async {
    final sync =
        MosaicBridge.attachLifecycle(minInterval: const Duration(hours: 1));
    await sync.idle;
    await resume(sync);
    await resume(sync);
    expect(calls, ['refreshAll']);
  });

  test('refreshOnResume false never refreshes', () async {
    final sync = MosaicBridge.attachLifecycle(refreshOnResume: false);
    await sync.idle;
    await resume(sync);
    expect(calls, isEmpty);
  });

  test('delivers push tokens only when they change', () async {
    final delivered = <Map<String, String>>[];
    final sync = MosaicBridge.attachLifecycle(
      refreshOnResume: false,
      onWidgetPushTokens: (t) async => delivered.add(t),
    );
    await sync.idle;
    await resume(sync);
    expect(delivered, [
      {'Weather': 'aaa'}
    ]);

    tokens = {'Weather': 'bbb'};
    await resume(sync);
    expect(delivered, [
      {'Weather': 'aaa'},
      {'Weather': 'bbb'},
    ]);
    expect(calls, everyElement('widgetPushTokens'));
  });

  test('a failed token handler is retried on the next resume', () async {
    var attempts = 0;
    final errors = <Object>[];
    final sync = MosaicBridge.attachLifecycle(
      refreshOnResume: false,
      onError: (e, _) => errors.add(e),
      onWidgetPushTokens: (t) async {
        attempts++;
        if (attempts == 1) throw StateError('server down');
      },
    );
    await sync.idle;
    await resume(sync);
    expect(attempts, 2);
    expect(errors, [isA<StateError>()]);
  });

  test('platform errors reach onError', () async {
    refreshError = PlatformException(code: 'APP_GROUP_ERROR');
    final errors = <Object>[];
    final sync = MosaicBridge.attachLifecycle(onError: (e, _) => errors.add(e));
    await sync.idle;
    expect(errors, [isA<PlatformException>()]);
  });

  test('platform errors go to FlutterError without onError', () async {
    refreshError = PlatformException(code: 'APP_GROUP_ERROR');
    final reported = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = reported.add;
    addTearDown(() => FlutterError.onError = previous);

    final sync = MosaicBridge.attachLifecycle();
    await sync.idle;
    expect(reported.single.exception, isA<PlatformException>());
    expect(reported.single.library, 'mosaic_widgets');
  });

  test('attaching again replaces the previous sync', () async {
    final first = MosaicBridge.attachLifecycle(minInterval: Duration.zero);
    await first.idle;
    final second = MosaicBridge.attachLifecycle(minInterval: Duration.zero);
    await second.idle;

    expect(first.isAttached, isFalse);
    expect(MosaicLifecycleSync.active, same(second));

    calls.clear();
    await resume(second);
    expect(calls, ['refreshAll']);
  });

  test('detach stops syncing on resume', () async {
    final sync = MosaicBridge.attachLifecycle(minInterval: Duration.zero);
    await sync.idle;
    sync.detach();
    sync.detach();
    calls.clear();
    await resume(sync);
    expect(calls, isEmpty);
    expect(MosaicLifecycleSync.active, isNull);
  });

  test('a negative minInterval is rejected', () {
    expect(
      () => MosaicBridge.attachLifecycle(
          minInterval: const Duration(seconds: -1)),
      throwsArgumentError,
    );
  });
}
