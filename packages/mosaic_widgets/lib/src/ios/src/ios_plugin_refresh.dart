// The `refresh` case of the generated MosaicPlugin.swift method channel.
part of '../ios.dart';

/// Emits the `refresh` case of `MosaicPlugin.handle`.
///
/// [widgetKinds] are the names of every widget the project declares, including
/// Android-only ones (`ios: { enabled: false }`), whose reload is a no-op
/// because the extension has no such kind. A name outside them answers `FlutterError(code: "UNKNOWN_WIDGET")`,
/// the code Android's handler uses for the same call, so
/// `MosaicBridge.refresh` fails the same way on both platforms instead of
/// silently reloading nothing on iOS. Kinds are emitted as Swift string
/// literals; widget names are Swift identifiers, so they need no escaping.
String emitRefreshCase(Iterable<String> widgetKinds) {
  final kinds = widgetKinds.map((k) => '"$k"').join(', ');
  return '''
        case "refresh":
            guard let args = call.arguments as? [String: Any],
                  let widgetName = args["widgetName"] as? String else {
                result(Self.badArguments("widgetName is required"))
                return
            }
            let widgetKinds: Set<String> = [$kinds]
            guard widgetKinds.contains(widgetName) else {
                result(FlutterError(
                    code: "UNKNOWN_WIDGET",
                    message: "No widget named \\"\\(widgetName)\\". Known: "
                        + widgetKinds.sorted().joined(separator: ", "),
                    details: nil))
                return
            }
            if #available(iOS 14.0, *) {
                WidgetCenter.shared.reloadTimelines(ofKind: widgetName)
            }
            result(nil)
''';
}
