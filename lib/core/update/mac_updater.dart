import '../links/link_launcher.dart';
import 'updater.dart';

/// Checks GitHub Releases for a newer desktop build and opens its download in the
/// browser, for the desktop apps that do not replace themselves (Mac, Linux).
///
/// Mac and Linux builds are published by this fork, so its releases are checked,
/// not the upstream repository the phone and Windows apps use.
class BrowserDownloadUpdater {
  static const repo = 'TeebooTed/cardkeep';

  /// The end of the release file's name, e.g. `-macos.zip`.
  final String fileSuffix;

  /// The release's checksum file for that download.
  final String sumsName;

  final Future<bool> Function(Uri uri) openUrl;

  BrowserDownloadUpdater({required this.fileSuffix, required this.sumsName, Future<bool> Function(Uri uri)? openUrl})
    : openUrl = openUrl ?? LinkLauncher().open;

  /// The download (`CardKeep-<ver><fileSuffix>`) and its checksum file in a release's assets.
  ({Map<String, Object?>? file, Map<String, Object?>? sums}) pick(List<dynamic> assets) {
    Map<String, Object?>? file, sums;
    for (final a in assets) {
      if (a is! Map<String, Object?>) continue;
      final name = '${a['name']}'.toLowerCase();
      if (name.startsWith('cardkeep-') && name.endsWith(fileSuffix)) file ??= a;
      if (name == sumsName.toLowerCase()) sums ??= a;
    }
    return (file: file, sums: sums);
  }

  Future<UpdateInfo> check({String? currentVersion}) =>
      Updater.check(currentVersion: currentVersion, repo: repo, pickAsset: pick);

  /// Opens the download in the default browser. Only GitHub's own https hosts are
  /// opened, the same rule the phone and Windows updaters download by.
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

/// The Mac app is not signed with an Apple Developer ID, so it does not replace
/// itself: a self-swapped bundle would be quarantined and blocked by Gatekeeper on
/// its next start. The user unzips the download and drags CardKeep into
/// Applications; contacts live in ~/Library/Containers/com.axialforge.cardkeep.
class MacUpdater extends BrowserDownloadUpdater {
  static const repo = BrowserDownloadUpdater.repo;
  static const zipSuffix = '-macos.zip';
  static const sumsFile = 'SHA256SUMS-macos.txt';

  /// Tests replace this; the app uses the real one.
  static MacUpdater instance = MacUpdater();

  MacUpdater({super.openUrl}) : super(fileSuffix: zipSuffix, sumsName: sumsFile);

  static ({Map<String, Object?>? file, Map<String, Object?>? sums}) pickAssets(List<dynamic> assets) =>
      MacUpdater().pick(assets);
}

/// The Linux app is a folder the user unpacked, so it opens the new tar.gz's
/// download; the user unpacks it over the old folder and runs install.sh again.
/// Contacts live in ~/.local/share/com.axialforge.cardkeep, not in the app folder.
class LinuxUpdater extends BrowserDownloadUpdater {
  static const archiveSuffix = '-linux-x64.tar.gz';
  static const sumsFile = 'SHA256SUMS-linux.txt';

  /// Tests replace this; the app uses the real one.
  static LinuxUpdater instance = LinuxUpdater();

  LinuxUpdater({super.openUrl}) : super(fileSuffix: archiveSuffix, sumsName: sumsFile);
}
