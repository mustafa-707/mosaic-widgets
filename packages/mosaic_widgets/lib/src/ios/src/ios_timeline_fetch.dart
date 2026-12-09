// The fetch-then-render timeline body shared by every generated provider:
// the static `TimelineProvider` and the iOS 17+ `AppIntentTimelineProvider` of
// a configurable widget run the same `refresh:` sources, prefetch the same
// network images and apply the same retry policy.
part of '../ios.dart';

extension IosTimelineFetch on IosGenerator {
  /// Emits the Swift statements that build a fresh timeline for [def], ending
  /// in a `let timeline` binding the caller completes with or returns.
  ///
  /// [dataExpr] is the Swift expression yielding the entry data: `loadData()`
  /// for a static widget, `mergedData(configuration)` for a configurable one,
  /// so a network image whose URL is a configured param is prefetched too.
  /// Every line is prefixed with [indent].
  ///
  /// The statements must run in an async context: they await the refresh
  /// sources first, then the image downloads, so a URL that arrived in this
  /// same pass is fetched immediately rather than one timeline later.
  String _timelineFetchBody(
    IRDefinition def, {
    required String dataExpr,
    required String indent,
  }) {
    final keyList = (_definitionBindKeys(def).toList()..sort())
        .map((k) => '"${swiftEscape(k)}"')
        .join(', ');
    final policy = def.updateInterval != null
        ? '''
let interval: TimeInterval = ${def.updateInterval! ~/ 1000}
let nextUpdate = Date().addingTimeInterval(imagesReady ? interval : min(interval, 60))
let timeline = Timeline(entries: [entry], policy: .after(nextUpdate))'''
        : '''
let timeline = Timeline(
    entries: [entry],
    policy: imagesReady ? .atEnd : .after(Date().addingTimeInterval(60)))''';
    final body = '''
await MosaicRefreshSources.run(keys: [$keyList])
// Network images: download after the refresh, so a URL that arrived in this
// same pass is fetched immediately rather than one timeline later. Cached URLs
// cost nothing.
let imagesReady = await MosaicImageCache.prefetch(${_networkImageUrls(def, dataExpr: dataExpr)})
let entry = ${def.name}Entry(date: Date(), data: $dataExpr)

// A picture that did not arrive in time asks for another pass in a minute
// rather than waiting out the whole interval with a placeholder.
$policy''';
    return body
        .split('\n')
        .map((line) => line.isEmpty ? line : '$indent$line')
        .join('\n');
  }

  /// A Swift array literal of the network-image URLs [def] renders, for the
  /// provider to prefetch.
  ///
  /// Literal URLs are emitted directly; bound ones resolve from [dataExpr] at
  /// runtime, so a URL delivered by a `refresh:` source is downloaded on the
  /// same pass that fetched it.
  String _networkImageUrls(IRDefinition def, {required String dataExpr}) {
    final literals = <String>[];
    final binds = <String>[];

    void walk(Object? value) {
      if (value is Map) {
        if (value['__type'] == 'HWNetworkImage') {
          final url = value['url'];
          if (url is Map && url['__type'] == 'HWBind') {
            binds.add(
              'mosaicStr($dataExpr["${swiftEscape(url['key'] as String)}"])',
            );
          } else if (url != null) {
            literals.add('"${swiftEscape(url.toString())}"');
          }
        }
        value.values.forEach(walk);
      } else if (value is List) {
        value.forEach(walk);
      }
    }

    for (final root in _definitionRoots(def)) {
      walk(root.toJson());
    }
    if (literals.isEmpty && binds.isEmpty) return '[]';
    // Several trees often bind the same key; a set keeps each URL once.
    final parts = <String>{
      ...literals,
      // Bound URLs may be absent; compactMap drops the nils.
      ...binds,
    }.toList();
    return '[${parts.join(', ')}].compactMap { \$0 }';
  }
}
