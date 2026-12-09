# Keeping widgets fresh

A home-screen widget is a snapshot. It changes only when something tells the OS
to redraw it, and on both platforms the OS limits how often that can happen.
This guide covers the three ways a Mosaic widget gets redrawn, what each does on
iOS and Android, and which one to use.

Whatever the trigger, the widget draws from the **shared store**: the values the
app wrote with `MosaicBridge.save*`, plus anything a `refresh:` source fetched.
A redraw with nothing new in the store looks exactly like the last one.

## The three triggers

| Trigger | iOS | Android |
|---|---|---|
| **Server push** (app closed) | WidgetKit push: `push: true` in `mosaic.yaml` plus `MosaicBridge.widgetPushTokens()`, iOS 26+. The push reloads the timeline, which fetches the widget's `refresh:` sources. Live Activities have their own ActivityKit push. | FCM to the app. A native `FirebaseMessagingService` stores the data and calls `MosaicWidgets.refreshAll(context)`. There is no widget-push equivalent. |
| **Scheduled / background** (app closed) | `updateInterval` sets the timeline's next reload date, which WidgetKit treats as a hint. Each reload fetches the widget's `refresh:` sources. | `updateInterval` becomes `updatePeriodMillis` (30-min floor) and, below 30 min, an inexact alarm (15-min floor). A scheduled update **only redraws from stored values**. It does not fetch `refresh:` sources. |
| **On foreground** (app running) | `MosaicBridge.refresh` / `refreshAll`, or `MosaicBridge.attachLifecycle()` to do it on every resume. Reloads while the app is in the foreground do not count against the budget. | The same Dart API. It needs the `mosaic_bridge` channel, which exists only while `MainActivity` has an engine. |

The widget's own `MRefreshAction` button (and an `MActionCallback` with a
`refresh:` entry) fetches its sources and redraws on **both** platforms with the
app closed, but it needs a tap, so it is not one of the three triggers above.

> **iOS widgets with `params`** (an `AppIntentConfiguration`, iOS 17+) fetch
> exactly like the others. Their timeline provider runs the same `refresh:`
> sources, prefetches the same network images (a URL bound to a configured
> param included) and applies the same one-minute retry, then overlays the
> user's configured params on the stored values.

## 1. Server push

### iOS: WidgetKit push (iOS 26+)

Opt a widget in:

```yaml
# mosaic.yaml
widgets:
  - name: CryptoWidget
    push: true
```

`mosaic build` emits a `WidgetPushHandler` for that widget. WidgetKit gives the
extension an APNs token, the extension stores it in the App Group, and the app
collects it and sends it to your server:

```dart
final tokens = await MosaicBridge.widgetPushTokens(); // {'CryptoWidget': 'abc…'}
```

Your server then sends a push with `apns-push-type: widgets` and
`apns-topic: <bundle-id>.push-type.widgets`, with the payload
`{"aps":{"content-changed":true}}`. The push reloads the timeline. The timeline
provider runs the widget's `refresh:` sources before it completes, so the
server only needs to say "something changed": the widget fetches the new values
itself. Details are in [iOS Setup §5d](IOS_SETUP.md#5d-server-driven-updates-widgetkit-push-ios-26).

Tokens appear only once a widget is placed, and they can change. Read them on
launch and on every resume; `attachLifecycle(onWidgetPushTokens: ...)` does this
for you (see [section 3](#3-on-foreground-refresh-by-the-app)).

### iOS and Android: Live Activities

A Live Activity is updated by its own push, not by a widget push. Start it with
`MosaicLiveActivities.start(type, state, push: true)` and register each token
from `MosaicLiveActivities.onPushToken`. That path is iOS only: on Android the
"live activity" is an ongoing notification the app updates locally. See
[Live Activities §6](LIVE_ACTIVITIES.md#6-push-updates-apns-ios-only).

### Android: FCM and the native `MosaicWidgets` entry point

Android has no widget push. Send an FCM data message to the app and redraw from
native code. `mosaic build` generates `MosaicWidgets` into your app's
`mosaic_generated` package. It needs only a `Context`: no Activity and no
Flutter engine.

| Member | What it does |
|---|---|
| `MosaicWidgets.refreshAll(context)` | Redraws every placed instance of every declared widget. |
| `MosaicWidgets.refresh(context, name)` | Redraws one widget. Throws `IllegalArgumentException` for a name that is not declared. |
| `MosaicWidgets.widgetNames` | The names `refresh` accepts. |

A `FirebaseMessagingService` in the host app (you add the `firebase_messaging`
or Firebase Android dependency yourself; Mosaic adds none):

```kotlin
package com.example.your_app

import com.example.your_app.mosaic_generated.MosaicWidgets
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

class WidgetPushService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        // 1. Store the pushed values in the store the widgets read.
        val prefs = getSharedPreferences("widget_data", MODE_PRIVATE)
        prefs.edit().apply {
            message.data["btc_price"]?.let { putString("btc_price", it) }
        }.apply()

        // 2. Redraw. A server-supplied name must be checked first:
        //    refresh() throws for a name that is not declared.
        val name = message.data["widget"]
        if (name != null && name in MosaicWidgets.widgetNames) {
            MosaicWidgets.refresh(applicationContext, name)
        } else {
            MosaicWidgets.refreshAll(applicationContext)
        }
    }
}
```

Register the service in `AndroidManifest.xml` with the
`com.google.firebase.MESSAGING_EVENT` intent filter, as Firebase documents. If
the app also uses the `firebase_messaging` Flutter plugin, note that the plugin
declares its own messaging service and Android delivers each message to only
one of them; check the plugin's documentation for how to combine a custom
service with it (for example by forwarding to the plugin) before shipping.
`widget_data` is the store `MosaicBridge.saveString` writes: strings go in with
`putString`, booleans with `putBoolean`.

**A Dart FCM handler cannot do this on Android.** The `mosaic_bridge` channel is
registered only from `MainActivity.configureFlutterEngine`, so in a
`FirebaseMessaging.onBackgroundMessage` handler the channel has no handler.
`MosaicBridge.refresh` and `refreshAll` then throw
`MosaicBridgeUnavailableException` (its `cause` is the original
`MissingPluginException`), and the other calls (`saveString`, ...) throw
`MissingPluginException`. Use the native service above for background messages. `FirebaseMessaging.onMessage`,
which runs while the app is in the foreground, can call `MosaicBridge` as usual.
On iOS, use WidgetKit push rather than an app push.

## 2. Scheduled / background updates

Set `updateInterval` on the definition:

```dart
MosaicDefinition buildWeather() => MosaicDefinition(
  name: 'Weather',
  updateInterval: const Duration(minutes: 30),
  root: ...,
);
```

### iOS

The timeline asks for its next reload at `now + updateInterval`
(`.after(date)`). Without `updateInterval` the policy is `.atEnd`, and WidgetKit
picks the time. Either way the date is a **hint**: WidgetKit schedules the
reload within the widget's budget, so a short interval does not make it reload
more often. Each reload runs the widget's `refresh:` sources and downloads its
network images before completing, so a scheduled reload brings in fresh data
with the app closed. If an image is still missing, the next reload is requested
in a minute instead. A widget with `params` behaves the same way.

### Android

| `updateInterval` | What `mosaic build` generates |
|---|---|
| none | `updatePeriodMillis="0"`: no schedule. |
| under 15 min | An alarm every **15 min** (the interval is raised to the floor) plus the 30-min `updatePeriodMillis`. |
| 15 to under 30 min | An alarm at the declared interval plus the 30-min `updatePeriodMillis`. |
| 30 min or more | `updatePeriodMillis` set to the interval, and no alarm. |

The alarm is `MosaicPeriodicUpdates` in the generated `MosaicWidgets.kt`. It is
inexact and non-waking (`setInexactRepeating` on `ELAPSED_REALTIME`), so Android
batches it with other alarms and does not fire it while the device sleeps. The
provider arms it in `onEnabled` and re-arms it on every `onUpdate` when it is
missing (after a reboot or force stop) or armed at a different interval. It is
cancelled in `onDisabled`, when the last widget is removed.

A scheduled update **redraws from what is already stored**. It refreshes device
metrics (`MDeviceValue`) and re-evaluates timers, but it does not run `refresh:`
sources. For new data on Android, push it (section 1) or save it when the app
runs (section 3).

### `refresh:` sources and `MRefreshAction`

A `refresh:` entry in `mosaic.yaml` declares an endpoint the widget fetches
natively, with no Flutter engine:

```yaml
refresh:
  refresh_crypto:            # the MActionCallback name
    url: https://api.example.com/price
    map:
      btc_price: bitcoin.usd # stored key -> path into the JSON
```

- **iOS:** every timeline reload fetches the sources that supply keys the widget
  binds, whether the reload came from a push, the schedule, the app, or a
  button. Widgets with `params` fetch the same way.
- **Android:** sources are fetched when the widget's `MRefreshAction` button is
  tapped (all sources supplying keys the widget binds) or when an
  `MActionCallback` with a `refresh:` entry is tapped (that callback's sources).
  Scheduled updates do not fetch them.

`mosaic_refreshing` is true while a button-triggered fetch is in flight; bind an
`MActivityIndicator` to it. The full syntax is in
[iOS Setup §5b](IOS_SETUP.md#5b-making-a-refresh-button-actually-fetch).

## 3. On-foreground refresh by the app

After writing new values, reload the widgets:

```dart
await MosaicBridge.saveString('btc_price', '97,120');
await MosaicBridge.refresh('CryptoWidget'); // one widget
await MosaicBridge.refreshAll();            // every widget
```

`refresh` with a name that is not declared throws a `PlatformException` with
code `UNKNOWN_WIDGET` on both Android and iOS, and reloads nothing.

### `MosaicBridge.attachLifecycle`

To refresh every time the user comes back to the app, attach once after the
binding is initialised:

```dart
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MosaicBridge.attachLifecycle(
    minInterval: const Duration(minutes: 1),
    onWidgetPushTokens: (tokens) async {
      if (tokens.isNotEmpty) await myApi.registerWidgetTokens(tokens);
    },
    onError: (error, stack) => log.warning('widget sync failed', error, stack),
  );
  runApp(const MyApp());
}
```

It syncs once immediately and again on every `AppLifecycleState.resumed`:

| Parameter | Default | Effect |
|---|---|---|
| `refreshOnResume` | `true` | Calls `refreshAll()` on attach and on resume. |
| `minInterval` | 1 minute | At most one `refreshAll()` per interval. A failed refresh still uses up the interval. A negative value throws `ArgumentError`. |
| `onWidgetPushTokens` | none | Reads `widgetPushTokens()` on every sync (not throttled) and calls the handler only when the tokens differ from the last successful delivery. The first sync always calls it, **even with an empty map** (always the case on Android, and on iOS until a widget is placed), so skip the server call when `tokens` is empty. If the handler throws, the same tokens are offered again next time. |
| `onError` | none | Receives a failed `refreshAll()` or a throwing token handler. When null, errors go to `FlutterError.reportError` (library `mosaic_widgets`). |

It returns a `MosaicLifecycleSync`; call `detach()` to stop (safe to call
twice). Only one is attached at a time: attaching again detaches the previous
handle and returns a new one with the new settings. `MosaicLifecycleSync.active`
is the current one. A resume that arrives while a sync is still running is
skipped, not queued.

`attachLifecycle` only **reloads**. It does not fetch your data: save fresh
values with `MosaicBridge.save*` (for example after your own resume-time fetch)
so the reload has something new to draw.

## Platform limits

### iOS (WidgetKit)

- **Budget.** A frequently viewed widget gets roughly 40–70 reloads a day, which
  is about one every 15–60 minutes. Rarely viewed widgets get fewer. See Apple's
  [Keeping a widget up to date](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date).
- **Timeline dates are hints.** `.after(date)` is the earliest a reload may
  happen, not a schedule.
- **Foreground reloads are free.** Reloads requested while the app is in the
  foreground do not count against the budget, so `refresh` / `refreshAll` and
  `attachLifecycle` cost nothing there.
- **Widget pushes share the budget.** They are delivered opportunistically, not
  in real time.
- **No push tokens in the simulator.** `widgetPushTokens()` stays empty there;
  test pushes on a device.

### Android

- **`updatePeriodMillis` has a 30-minute floor.** The launcher treats anything
  shorter as 30 minutes, which is why Mosaic adds an alarm below that. See
  [AppWidgetProviderInfo](https://developer.android.com/reference/android/appwidget/AppWidgetProviderInfo).
- **Periodic background work has a 15-minute floor.** Mosaic never schedules
  faster than that, whatever `updateInterval` says.
- **Doze and App Standby defer it further.** An inexact, non-waking alarm waits
  until the device is awake and may be batched or delayed while the app sits in
  a low standby bucket. See
  [Optimize for Doze and App Standby](https://developer.android.com/training/monitoring-device-state/doze-standby).
- **RemoteViews size.** Every redraw sends the whole `RemoteViews` through a
  Binder transaction (about 1 MB, shared by the process). A large bitmap from
  `renderFlutterWidget` can make the update fail silently. See
  [TransactionTooLargeException](https://developer.android.com/reference/android/os/TransactionTooLargeException).

`mosaic build` and `mosaic doctor` warn, without failing, about any
`updateInterval` under 15 minutes. They warn once per platform folder (`ios/`,
`android/`) that exists in the project.

## Which should I use?

- **Data changes on your server, and the widget should show it while the app is
  closed:** on iOS 26+, WidgetKit push (`push: true`); on Android, FCM plus the
  native `MosaicWidgets.refreshAll`.
- **The data comes from a public endpoint the widget can call itself:** a
  `refresh:` source. On iOS every reload fetches it, so pair it with
  `updateInterval` or push. On Android add an `MRefreshAction` button, because
  scheduled updates do not fetch.
- **The data changes only when the user uses the app:** `save*` then `refresh`
  / `refreshAll` where it changes, plus `attachLifecycle()` for resume.
- **The value is a clock or countdown:** `MTimer`. It ticks on its own and needs
  no refresh at all.
- **Something should be correct every few minutes:** neither platform will do
  it. Use a push for the moments that matter and set `updateInterval` to
  15 minutes or more.
- **A live, ongoing event (delivery, match, ride):** a Live Activity with
  ActivityKit push on iOS.

## Testing your refresh path

- **App-driven:** change a value, call `MosaicBridge.refresh(name)`, and check
  the home screen. Then background the app, change the value from a debug
  build, and resume to check `attachLifecycle`.
- **iOS scheduled reloads:** expect the budget to apply while you test. Recent
  iOS versions have a WidgetKit developer option under Settings > Developer that
  relaxes reload limits on a development device; where it is unavailable, test
  the reload path with `MosaicBridge.refresh` from the app instead of waiting for
  the schedule.
- **iOS widget push:** run on a device, print `widgetPushTokens()`, then send a
  push to the APNs sandbox with `apns-push-type: widgets`, the topic
  `<bundle-id>.push-type.widgets` and `{"aps":{"content-changed":true}}`.
- **Android FCM:** send a data message from the Firebase console or the FCM
  HTTP v1 API with the app swiped away, and confirm the widget redraws. Log
  `MosaicWidgets.widgetNames` once to see the exact names.
- **Android alarm:** `adb shell dumpsys alarm | grep -B2 -A6 MOSAIC_PERIODIC_UPDATE`
  shows whether the alarm is armed; its repeat interval is in the lines around
  the match. To see Doze deferral, run
  `adb shell dumpsys deviceidle force-idle`, then `adb shell dumpsys deviceidle unforce`.
  The widget provider is not exported, so you cannot send its broadcasts with
  `adb shell am broadcast`; trigger updates through the app or the alarm.
- **Doctor:** `dart run mosaic_widgets:mosaic doctor` lists every
  `updateInterval` that a platform will not honour.

## Checking against new Flutter releases

`scripts/drift_check.sh` runs the package checks, the demo app build and doctor,
the iOS simulator build (on macOS) and a fresh `flutter create` project against a
chosen Flutter version, without touching `.fvmrc`:

```bash
bash scripts/drift_check.sh            # latest stable
bash scripts/drift_check.sh beta
bash scripts/drift_check.sh 3.50.2 --keep
```

It needs `fvm`, `git` and `jq`, prints a PASS/FAIL/SKIP summary and exits
non-zero if any step failed. At the end it restores tracked demo files that the
run rewrote. Pass `--keep` to leave them as built, and use it whenever other
edits to the demo app are in progress, because the restore cannot tell them
apart from the build's. For `stable`, `beta` and `master` it also runs
`flutter upgrade`, which updates fvm's shared copy of that channel.
