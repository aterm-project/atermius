// Writes `atermius-cache-manifest.json` into a built Web bundle: the build
// identifier and the SHA-256 of every file. The cache worker
// (web/atermius-sw.js) stores a build only from this list and checks each
// download against it. The same list is also written under a name with the
// build identifier, which no CDN can hold an older version of. Run after
// `flutter build web`:
//
//   dart run tool/web_cache_manifest.dart build/web
//
// A bundle without the manifest still works; it is just not cached.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

const manifestName = 'atermius-cache-manifest.json';

void main(List<String> arguments) {
  final root = Directory(arguments.isEmpty ? 'build/web' : arguments.first);
  final bootstrap = File('${root.path}/flutter_bootstrap.js');
  if (!bootstrap.existsSync()) {
    stderr.writeln('${bootstrap.path} not found; build the Web bundle first.');
    exitCode = 2;
    return;
  }
  final match = RegExp(
    r'''globalThis\.atermiusWebBuildId\s*=\s*['"]([A-Za-z0-9_-]{1,64})['"]''',
  ).firstMatch(bootstrap.readAsStringSync());
  if (match == null) {
    stderr.writeln('No build identifier in ${bootstrap.path}.');
    exitCode = 2;
    return;
  }
  final buildId = match.group(1)!;
  final versionedName = 'atermius-cache-manifest.$buildId.json';
  _versionBrowserEntrypoints(root, bootstrap, buildId);
  final prefix = root.absolute.path.endsWith(Platform.pathSeparator)
      ? root.absolute.path
      : '${root.absolute.path}${Platform.pathSeparator}';
  final files = <String, String>{};
  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final relative = entity.absolute.path
        .substring(prefix.length)
        .replaceAll(Platform.pathSeparator, '/');
    if (relative == manifestName || relative == versionedName) continue;
    files[relative] = sha256.convert(entity.readAsBytesSync()).toString();
  }
  final sorted = {
    for (final key in files.keys.toList()..sort()) key: files[key],
  };
  final manifest = jsonEncode({
    'version': 1,
    'build_id': buildId,
    // The CDN may inject its own per-request script into HTML. Supply the
    // original page inside this immutable JSON and verify it like any file.
    if (sorted.containsKey('index.html'))
      'index_html': File('${root.path}/index.html').readAsStringSync(),
    'files': sorted,
  });
  for (final name in [manifestName, versionedName]) {
    File('${root.path}/$name').writeAsStringSync(manifest);
  }
  stdout.writeln(
    'Wrote $manifestName and $versionedName: build $buildId, ${sorted.length} files.',
  );
}

/// CDN cache rules can key by path while ignoring query parameters. Serve the
/// browser entrypoints at build-specific paths while retaining the stable
/// filenames for clients preparing an update from an older build.
void _versionBrowserEntrypoints(
  Directory root,
  File bootstrap,
  String buildId,
) {
  final mainScript = File('${root.path}/main.dart.js');
  final index = File('${root.path}/index.html');
  if (!mainScript.existsSync() || !index.existsSync()) return;

  final fontManifest = File('${root.path}/assets/FontManifest.json');
  if (fontManifest.existsSync()) {
    final families = jsonDecode(fontManifest.readAsStringSync()) as List;
    final roboto = families
        .cast<Map<String, dynamic>>()
        .where((family) => family['family'] == 'Roboto')
        .firstOrNull;
    if (roboto == null) {
      throw StateError(
        'Build Web with --no-web-resources-cdn to include Roboto.',
      );
    }
    for (final font in roboto['fonts'] as List) {
      final file = File('${root.path}/assets/${font['asset']}');
      if (!file.existsSync() || file.lengthSync() < 1024) {
        throw StateError('The bundled Roboto font is missing.');
      }
    }
  }
  final bootstrapSource = bootstrap.readAsStringSync();
  final mainPath = RegExp(r'("mainJsPath"\s*:\s*")main\.dart\.js(")');
  if (!mainPath.hasMatch(bootstrapSource)) return;

  final mainName = 'main.dart.$buildId.js';
  final bootstrapName = 'flutter_bootstrap.$buildId.js';
  final worker = File('${root.path}/atermius-sw.js');
  var versionedBootstrap = bootstrapSource.replaceAllMapped(
    mainPath,
    (match) => '${match[1]}$mainName${match[2]}',
  );
  if (worker.existsSync()) {
    final workerName = 'atermius-sw.$buildId.js';
    worker.copySync('${root.path}/$workerName');
    versionedBootstrap = versionedBootstrap.replaceFirst(
      "const atermiusCacheWorkerUrl = 'atermius-sw.js'",
      "const atermiusCacheWorkerUrl = '$workerName'",
    );
  }
  // Keep each font/asset manifest on the same immutable build path as its
  // files. A CDN may retain an earlier manifest at the stable assets URL.
  final assets = Directory('${root.path}/assets');
  if (assets.existsSync()) {
    final prefix = '${assets.path}/';
    final versioned = Directory('${root.path}/builds/$buildId/assets');
    for (final entity in assets.listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final target = File(
        '${versioned.path}/${entity.path.substring(prefix.length)}',
      );
      target.parent.createSync(recursive: true);
      entity.copySync(target.path);
    }
    versionedBootstrap = versionedBootstrap.replaceFirst(
      'const config = {',
      "const config = {\n    assetBase: 'builds/$buildId/',",
    );
  }
  mainScript.copySync('${root.path}/$mainName');
  File('${root.path}/$bootstrapName').writeAsStringSync(versionedBootstrap);
  var indexHtml = index.readAsStringSync().replaceFirst(
    'src="flutter_bootstrap.js"',
    'src="$bootstrapName"',
  );
  // The first paint must use the same palette as the Flutter bundle, even
  // when the CDN still has a previous theme script at the stable URL.
  final theme = File('${root.path}/startup-theme.js');
  if (theme.existsSync()) {
    final themeName = 'startup-theme.$buildId.js';
    theme.copySync('${root.path}/$themeName');
    indexHtml = indexHtml.replaceFirst(
      'src="startup-theme.js"',
      'src="$themeName"',
    );
  }
  // Installed apps take their launch colors from the Web App Manifest.
  // Keep it beside the original so relative icon and start URLs still resolve.
  final appManifest = File('${root.path}/manifest.json');
  if (appManifest.existsSync()) {
    final appManifestName = 'manifest.$buildId.json';
    appManifest.copySync('${root.path}/$appManifestName');
    indexHtml = indexHtml.replaceFirst(
      'href="manifest.json"',
      'href="$appManifestName"',
    );
  }
  // A long-lived CDN entry for version.json can outlive many deployments.
  // Load the release metadata from the same immutable path as the program.
  final version = File('${root.path}/version.json');
  final splash = File('${root.path}/splash-loader.js');
  if (version.existsSync() && splash.existsSync()) {
    final versionName = 'version.$buildId.json';
    final splashName = 'splash-loader.$buildId.js';
    version.copySync('${root.path}/$versionName');
    File('${root.path}/$splashName').writeAsStringSync(
      splash
          .readAsStringSync()
          .replaceFirst('"version.json"', '"$versionName"')
          .replaceAll('path: "assets/', 'path: "builds/$buildId/assets/'),
    );
    indexHtml = indexHtml.replaceFirst(
      'src="splash-loader.js"',
      'src="$splashName"',
    );
  }
  index.writeAsStringSync(indexHtml);
  // Older workers fall back to a cached index on client routes. Their fetch
  // handler treats an explicit HTML file as a regular network resource.
  final devicePage = File('${root.path}/settings/device-login.html');
  devicePage.parent.createSync(recursive: true);
  devicePage.writeAsStringSync(indexHtml);
}
