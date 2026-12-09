import '../links/link_launcher.dart';
import 'updater.dart';

/// Checks for a newer Mac build on GitHub Releases and opens its download.
///
/// The Mac app is not signed with an Apple Developer ID, so it does not replace
/// itself: a self-swapped bundle would be quarantined and blocked by Gatekeeper
/// on its next start. Instead the update sheet shows what is new and opens the
/// zip's download in the browser; the user unzips it and drags CardKeep into
/// Applications over the old copy. Contacts live in the app's own container
/// (~/Library/Containers/com.axialforge.cardkeep), not in the app, so they stay.
///
/// Mac builds are published by the macOS fork, so its releases are checked here,
/// not the upstream repository the phone and Windows apps use.
class MacUpdater {
  static const repo = 'TeebooTed/cardkeep';
  static const zipSuffix = '-macos.zip';
  static const sumsName = 'SHA256SUMS-macos.txt';

  /// Tests replace this; the app uses the real one.
  static MacUpdater instance = MacUpdater();

  final Future<bool> Function(Uri uri) openUrl;

  MacUpdater({Future<bool> Function(Uri uri)? openUrl}) : openUrl = openUrl ?? LinkLauncher().open;

  /// The Mac zip (`CardKeep-<ver>-macos.zip`) and its checksum file in a release's assets.
  static ({Map<String, Object?>? file, Map<String, Object?>? sums}) pickAssets(List<dynamic> assets) {
    Map<String, Object?>? file, sums;
    for (final a in assets) {
      if (a is! Map<String, Object?>) continue;
      final name = '${a['name']}'.toLowerCase();
      if (name.startsWith('cardkeep-') && name.endsWith(zipSuffix)) file ??= a;
      if (name == sumsName.toLowerCase()) sums ??= a;
    }
    return (file: file, sums: sums);
  }

  Future<UpdateInfo> check({String? currentVersion}) =>
      Updater.check(currentVersion: currentVersion, repo: repo, pickAsset: pickAssets);

  /// Opens the zip's download in the default browser. Only GitHub's own https hosts
  /// are opened, the same rule the phone and Windows updaters download by.
  Future<void> openDownload(UpdateInfo info) async {
    final uri = Uri.tryParse(info.assetUrl ?? '');
    if (uri == null || !Updater.isTrustedDownload(uri)) {
      throw UpdateException('This update does not look safe to download, so CardKeep skipped it.');
    }
    if (!await openUrl(uri)) {
      throw UpdateException('Could not open your browser. Download the update from github.com/$repo/releases.');
    }
  }
}
