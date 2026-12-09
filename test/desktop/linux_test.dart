import 'dart:convert';

import 'package:card_organizer/app/theme.dart';
import 'package:card_organizer/core/links/link_launcher.dart';
import 'package:card_organizer/core/platform/platform_info.dart';
import 'package:card_organizer/core/update/mac_updater.dart';
import 'package:card_organizer/core/update/updater.dart';
import 'package:card_organizer/features/desktop/desktop_intents.dart';
import 'package:card_organizer/features/settings/settings_screen.dart';
import 'package:card_organizer/features/settings/update_sheet.dart';
import 'package:card_organizer/features/sync/webcam/native_webcam_source.dart';
import 'package:card_organizer/features/sync/webcam/webcam_qr_dialog.dart';
import 'package:card_organizer/features/sync/webcam/webcam_scan.dart';
import 'package:card_organizer/features/sync/webcam/webcam_source.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

const _base = 'https://github.com/TeebooTed/cardkeep/releases/download/v0.9.0';
const _archive = 'CardKeep-0.9.0-linux-x64.tar.gz';

String _releases({bool withLinux = true}) => jsonEncode([
  {
    'tag_name': 'v0.9.0',
    'name': '0.9.0',
    'body': '- **CardKeep for Linux**',
    'assets': [
      {'name': 'CardKeep-0.9.0-macos.zip', 'size': 10, 'browser_download_url': '$_base/CardKeep-0.9.0-macos.zip'},
      {'name': 'CardKeep-0.9.0-windows-x64.zip', 'size': 10, 'browser_download_url': '$_base/CardKeep-0.9.0-windows-x64.zip'},
      if (withLinux) ...[
        {'name': _archive, 'size': 10, 'browser_download_url': '$_base/$_archive'},
        {'name': 'SHA256SUMS-linux.txt', 'size': 90, 'browser_download_url': '$_base/SHA256SUMS-linux.txt'},
      ],
    ],
  },
]);

/// A webcam that refuses, as V4L2 does when the user is not in the video group.
class _DeniedCamera implements WebcamSource {
  @override
  String? get detail => null;
  @override
  Future<WebcamOpen> open() async => WebcamOpen.denied;
  @override
  Future<Uint8List?> captureFrame() async => null;
  @override
  Widget buildPreview(BuildContext context) => const SizedBox.shrink();
  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PlatformInfo.override = null;
    LinuxUpdater.instance = LinuxUpdater();
    Updater.client = http.Client();
  });

  group('PlatformInfo on Linux', () {
    test('is the desktop app, without the phone-only features', () {
      PlatformInfo.override = AppPlatform.linux;
      expect(PlatformInfo.isDesktop, isTrue);
      expect(PlatformInfo.isLinux, isTrue);
      expect(PlatformInfo.isWindows || PlatformInfo.isMacOS || PlatformInfo.isPhone, isFalse);
      expect(PlatformInfo.canScan || PlatformInfo.canTap || PlatformInfo.hasReminders, isFalse);
      expect(PlatformInfo.computerName, 'PC');
    });

    test('checks for updates but does not replace itself', () {
      PlatformInfo.override = AppPlatform.linux;
      expect(PlatformInfo.canSelfUpdate, isFalse);
      expect(PlatformInfo.canCheckUpdates, isTrue);
      expect(visibleSettingsSections(), contains('Updates'));
    });

    test('keeps Ctrl shortcuts', () {
      PlatformInfo.override = AppPlatform.linux;
      expect(shortcutPrefix, 'Ctrl+');
      final save = desktopShortcutMap().entries.firstWhere((e) => e.value is SaveIntent).key as SingleActivator;
      expect(save.control, isTrue);
      expect(save.meta, isFalse);
    });

    test('opens addresses in OpenStreetMap', () {
      PlatformInfo.override = AppPlatform.linux;
      final uri = LinkLauncher.mapUri('1 Main St, Phoenix AZ');
      expect(uri.scheme, 'https');
      expect(uri.host, 'www.openstreetmap.org');
      expect(uri.queryParameters['query'], '1 Main St, Phoenix AZ');
    });

    test('uses the native webcam', () {
      PlatformInfo.override = AppPlatform.linux;
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(webcamSourceFactoryProvider)(), isA<NativeWebcamSource>());
    });
  });

  group('LinuxUpdater', () {
    test('picks the Linux archive and its checksum file, nothing else', () {
      final assets = jsonDecode(_releases()).first['assets'] as List;
      final picked = LinuxUpdater().pick(assets);
      expect(picked.file?['name'], _archive);
      expect(picked.sums?['name'], 'SHA256SUMS-linux.txt');
      expect(LinuxUpdater().pick(jsonDecode(_releases(withLinux: false)).first['assets'] as List).file, isNull);
      expect(MacUpdater.pickAssets(assets).file?['name'], 'CardKeep-0.9.0-macos.zip', reason: 'the Mac still finds its own');
    });

    test("checks the fork's releases", () async {
      Uri? asked;
      Updater.client = MockClient((req) async {
        asked = req.url;
        return http.Response(_releases(), 200);
      });
      final info = await LinuxUpdater().check(currentVersion: '0.8.0');
      expect(asked!.path, '/repos/${BrowserDownloadUpdater.repo}/releases');
      expect(info.assetName, _archive);
    });
  });

  group('update sheet on Linux', () {
    setUp(() {
      AppPalette.current = AppPalette.light;
      PlatformInfo.override = AppPlatform.linux;
      PackageInfo.setMockInitialValues(
        appName: 'CardKeep',
        packageName: 'com.axialforge.cardkeep',
        version: '0.8.0',
        buildNumber: '1',
        buildSignature: '',
      );
    });

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(onPressed: () => showUpdateSheet(c), child: const Text('open')),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('offers the Linux archive in the browser', (tester) async {
      Updater.client = MockClient((_) async => http.Response(_releases(), 200));
      final opened = <Uri>[];
      LinuxUpdater.instance = LinuxUpdater(
        openUrl: (u) async {
          opened.add(u);
          return true;
        },
      );
      await open(tester);
      expect(find.text('CardKeep 0.9.0 is available (you have 0.8.0).'), findsOneWidget);
      expect(find.textContaining('install.sh'), findsOneWidget);
      await tester.tap(find.text('Download in browser'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      expect(opened.single.toString(), '$_base/$_archive');
    });

    testWidgets('a release without a Linux build says so', (tester) async {
      Updater.client = MockClient((_) async => http.Response(_releases(withLinux: false), 200));
      await open(tester);
      expect(find.text('No Linux download in that release.'), findsOneWidget);
    });
  });

  group('webcam dialog on Linux', () {
    testWidgets('a refused camera explains the video group, with no settings page to open', (tester) async {
      AppPalette.current = AppPalette.light;
      PlatformInfo.override = AppPlatform.linux;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WebcamQrDialog(
              controller: WebcamScanController(source: _DeniedCamera(), onCode: (_) async => null),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('usermod -aG video'), findsOneWidget);
      expect(find.text('Open camera settings'), findsNothing);
      expect(find.text('Try again'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
