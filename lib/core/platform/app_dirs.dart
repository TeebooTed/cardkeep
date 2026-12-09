import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'platform_info.dart';

/// Where CardKeep keeps its database, card photos, backups and sync certificate.
///
/// The app's documents folder everywhere except Linux, where that is the user's own
/// ~/Documents: there the library goes to the XDG data folder instead,
/// ~/.local/share/com.axialforge.cardkeep, so nothing lands loose among their files.
Future<Directory> appDataDirectory() async {
  if (!PlatformInfo.isLinux) return getApplicationDocumentsDirectory();
  final dir = await getApplicationSupportDirectory();
  return dir.create(recursive: true);
}
