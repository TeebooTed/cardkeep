import 'package:flutter/foundation.dart';

/// What the app is running on, in the few ways that matter here. Tests set
/// [override] instead of the real platform.
enum AppPlatform { android, ios, windows, macos, linux, other }

class PlatformInfo {
  PlatformInfo._();

  /// Set by tests (and nothing else) to pretend to be another platform.
  @visibleForTesting
  static AppPlatform? override;

  static AppPlatform get current {
    final o = override;
    if (o != null) return o;
    if (kIsWeb) return AppPlatform.other;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => AppPlatform.android,
      TargetPlatform.iOS => AppPlatform.ios,
      TargetPlatform.windows => AppPlatform.windows,
      TargetPlatform.macOS => AppPlatform.macos,
      TargetPlatform.linux => AppPlatform.linux,
      _ => AppPlatform.other,
    };
  }

  /// The desktop app (the one that syncs with the phone): Windows, Mac or Linux.
  static bool get isDesktop => isWindows || isMacOS || isLinux;
  static bool get isWindows => current == AppPlatform.windows;
  static bool get isMacOS => current == AppPlatform.macos;
  static bool get isLinux => current == AppPlatform.linux;
  static bool get isAndroid => current == AppPlatform.android;
  static bool get isPhone => current == AppPlatform.android || current == AppPlatform.ios;

  /// What the desktop is called in the app's wording: "this Mac", or "this PC" on
  /// Windows and Linux.
  static String get computerName => isMacOS ? 'Mac' : 'PC';

  /// Scanning needs the camera and on-phone text reading (ML Kit): phones only.
  static bool get canScan => isPhone;

  /// Tap cards need an NFC reader.
  static bool get canTap => isAndroid;

  /// The app lock and hide-in-recents rely on the phone's own screen lock.
  static bool get hasPhoneLock => isPhone;

  /// Reminders are a phone feature.
  static bool get hasReminders => isAndroid;

  /// The phone installs a new APK; the Windows app swaps in a new folder (WindowsUpdater).
  static bool get canSelfUpdate => isAndroid || isWindows;

  /// The Mac and Linux apps check GitHub for a newer version and open its download;
  /// they do not replace themselves (MacUpdater, LinuxUpdater). Everything that
  /// self-updates can check too.
  static bool get canCheckUpdates => canSelfUpdate || isMacOS || isLinux;
}
