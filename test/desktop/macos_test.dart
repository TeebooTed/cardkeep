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
import 'package:card_organizer/features/sync/webcam/webcam_source.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

const _base = 'https://github.com/TeebooTed/cardkeep/releases/download/v0.9.0';
const _zipName = 'CardKeep-0.9.0-macos.zip';

/// The release list GitHub returns, with a Mac zip, a Windows zip and the phone APKs.
String _releases({bool withMac = true}) => jsonEncode([
  {
    'tag_name': 'v0.9.0',
    'name': '0.9.0',
    'body': '- **CardKeep for Mac**',
    'assets': [
      {'name': 'CardKeep-0.9.0-arm64-v8a.apk', 'size': 10, 'browser_download_url': '$_base/CardKeep-0.9.0-arm64-v8a.apk'},
      {'name': 'CardKeep-0.9.0-windows-x64.zip', 'size': 10, 'browser_download_url': '$_base/CardKeep-0.9.0-windows-x64.zip'},
      if (withMac) ...[
        {'name': _zipName, 'size': 10, 'browser_download_url': '$_base/$_zipName', 'digest': 'sha256:${'a' * 64}'},
        {'name': 'SHA256SUMS-macos.txt', 'size': 90, 'browser_download_url': '$_base/SHA256SUMS-macos.txt'},
      ],
    ],
  },
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PlatformInfo.override = null;
    MacUpdater.instance = MacUpdater();
    Updater.client = http.Client();
  });

  group('PlatformInfo on a Mac', () {
    test('is the desktop app, without the phone-only features', () {
      PlatformInfo.override = AppPlatform.macos;
      expect(PlatformInfo.isDesktop, isTrue);
      expect(PlatformInfo.isMacOS, isTrue);
      expect(PlatformInfo.isWindows, isFalse);
      expect(PlatformInfo.isPhone, isFalse);
      expect(PlatformInfo.canScan, isFalse);
      expect(PlatformInfo.canTap, isFalse);
      expect(PlatformInfo.hasReminders, isFalse);
      expect(PlatformInfo.hasPhoneLock, isFalse);
      expect(PlatformInfo.computerName, 'Mac');
    });

    test('checks for updates but does not replace itself', () {
      PlatformInfo.override = AppPlatform.macos;
      expect(PlatformInfo.canSelfUpdate, isFalse);
      expect(PlatformInfo.canCheckUpdates, isTrue);
      expect(visibleSettingsSections(), contains('Updates'));
    });

    test('Windows is unchanged', () {
      PlatformInfo.override = AppPlatform.windows;
      expect(PlatformInfo.isDesktop, isTrue);
      expect(PlatformInfo.canSelfUpdate, isTrue);
      expect(PlatformInfo.canCheckUpdates, isTrue);
      expect(PlatformInfo.computerName, 'PC');
    });
  });

  group('keyboard shortcuts', () {
    Intent? find(Map<ShortcutActivator, Intent> map, LogicalKeyboardKey key, {bool ctrl = false, bool cmd = false}) {
      for (final e in map.entries) {
        final a = e.key as SingleActivator;
        if (a.trigger == key && a.control == ctrl && a.meta == cmd) return e.value;
      }
      return null;
    }

    test('the Mac uses Command where Windows uses Ctrl', () {
      final mac = desktopShortcutMap(mac: true);
      expect(find(mac, LogicalKeyboardKey.keyF, cmd: true), isA<FocusSearchIntent>());
      expect(find(mac, LogicalKeyboardKey.keyN, cmd: true), isA<NewContactIntent>());
      expect(find(mac, LogicalKeyboardKey.keyS, cmd: true), isA<SaveIntent>());
      expect(find(mac, LogicalKeyboardKey.escape), isA<GoBackIntent>());
      expect(find(mac, LogicalKeyboardKey.keyF, ctrl: true), isNull, reason: 'Ctrl+F is not a Mac shortcut');

      final win = desktopShortcutMap(mac: false);
      expect(find(win, LogicalKeyboardKey.keyF, ctrl: true), isA<FocusSearchIntent>());
      expect(find(win, LogicalKeyboardKey.keyF, cmd: true), isNull);
    });

    test('follows the platform when not told', () {
      PlatformInfo.override = AppPlatform.macos;
      expect(find(desktopShortcutMap(), LogicalKeyboardKey.keyS, cmd: true), isA<SaveIntent>());
      expect(shortcutPrefix, '⌘');
      PlatformInfo.override = AppPlatform.windows;
      expect(find(desktopShortcutMap(), LogicalKeyboardKey.keyS, ctrl: true), isA<SaveIntent>());
      expect(shortcutPrefix, 'Ctrl+');
    });
  });

  group('maps', () {
    test('the Mac opens addresses in Apple Maps; others keep geo:', () {
      PlatformInfo.override = AppPlatform.macos;
      final mac = LinkLauncher.mapUri('1 Main St, Phoenix AZ');
      expect(mac.scheme, 'https');
      expect(mac.host, 'maps.apple.com');
      expect(mac.queryParameters['q'], '1 Main St, Phoenix AZ');
      PlatformInfo.override = AppPlatform.android;
      expect(LinkLauncher.mapUri('1 Main St').scheme, 'geo');
    });
  });

  group('MacUpdater', () {
    test('picks the Mac zip and its checksum file, nothing else', () {
      final picked = MacUpdater.pickAssets(jsonDecode(_releases()).first['assets'] as List);
      expect(picked.file?['name'], _zipName);
      expect(picked.sums?['name'], 'SHA256SUMS-macos.txt');
      final none = MacUpdater.pickAssets(jsonDecode(_releases(withMac: false)).first['assets'] as List);
      expect(none.file, isNull, reason: 'a Windows zip or an APK is never offered to the Mac');
    });

    test("checks the macOS fork's releases", () async {
      Uri? asked;
      Updater.client = MockClient((req) async {
        asked = req.url;
        return http.Response(_releases(), 200);
      });
      final info = await MacUpdater().check(currentVersion: '0.8.0');
      expect(asked!.path, '/repos/${MacUpdater.repo}/releases');
      expect(info.available, isTrue);
      expect(info.assetName, _zipName);
      expect(info.canInstall, isTrue);
    });

    test('opens only GitHub downloads, and says so when the browser will not open', () async {
      final opened = <Uri>[];
      final updater = MacUpdater(openUrl: (u) async {
        opened.add(u);
        return true;
      });
      await updater.openDownload(
        const UpdateInfo(current: '0.8.0', latest: '0.9.0', notes: [], assetUrl: '$_base/$_zipName'),
      );
      expect(opened.single.toString(), '$_base/$_zipName');

      await expectLater(
        updater.openDownload(
          const UpdateInfo(current: '0.8.0', latest: '0.9.0', notes: [], assetUrl: 'https://evil.example/x.zip'),
        ),
        throwsA(isA<UpdateException>()),
      );
      expect(opened, hasLength(1));

      final noBrowser = MacUpdater(openUrl: (_) async => false);
      await expectLater(
        noBrowser.openDownload(
          const UpdateInfo(current: '0.8.0', latest: '0.9.0', notes: [], assetUrl: '$_base/$_zipName'),
        ),
        throwsA(isA<UpdateException>()),
      );
    });
  });

  group('update sheet on a Mac', () {
    setUp(() {
      AppPalette.current = AppPalette.light;
      PlatformInfo.override = AppPlatform.macos;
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

    testWidgets('offers the Mac download in the browser', (tester) async {
      Updater.client = MockClient((_) async => http.Response(_releases(), 200));
      final opened = <Uri>[];
      MacUpdater.instance = MacUpdater(openUrl: (u) async {
        opened.add(u);
        return true;
      });
      await open(tester);

      expect(find.text('CardKeep 0.9.0 is available (you have 0.8.0).'), findsOneWidget);
      expect(find.textContaining(MacUpdater.repo), findsOneWidget);
      expect(find.textContaining('drag CardKeep into Applications'), findsOneWidget);
      expect(find.text('Download and install'), findsNothing);

      await tester.tap(find.text('Download in browser'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      expect(opened.single.toString(), '$_base/$_zipName');
      expect(find.text('Download again'), findsOneWidget);
    });

    testWidgets('a release without a Mac build says so', (tester) async {
      Updater.client = MockClient((_) async => http.Response(_releases(withMac: false), 200));
      await open(tester);
      expect(find.text('No Mac download in that release.'), findsOneWidget);
      expect(find.text('Download in browser'), findsNothing);
    });
  });

  group('NativeWebcamSource', () {
    const channel = NativeWebcamSource.channel;
    final calls = <String>[];
    late Object? Function(MethodCall call) answer;

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.method);
        return answer(call);
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });

    test('opens, takes stills and closes', () async {
      final jpeg = Uint8List.fromList([0xff, 0xd8, 1, 2, 3]);
      answer = (c) => switch (c.method) {
        'open' => 'ready',
        'frame' => jpeg,
        _ => null,
      };
      final cam = NativeWebcamSource();
      expect(await cam.open(), WebcamOpen.ready);
      expect(await cam.captureFrame(), jpeg);
      await cam.close();
      await cam.close(); // safe twice
      expect(calls, ['open', 'frame', 'close']);
      expect(await cam.captureFrame(), isNull, reason: 'closed: no more pictures');
    });

    test("maps the runner's answers", () async {
      for (final (said, want) in [
        ('none', WebcamOpen.none),
        ('denied', WebcamOpen.denied),
        ('busy', WebcamOpen.busy),
        ('something new', WebcamOpen.busy),
      ]) {
        answer = (_) => said;
        expect(await NativeWebcamSource().open(), want, reason: said);
      }
      answer = (_) => throw PlatformException(code: 'avfoundation', message: 'in use');
      final cam = NativeWebcamSource();
      expect(await cam.open(), WebcamOpen.busy);
      expect(cam.detail, 'in use');
      expect(await cam.captureFrame(), isNull, reason: 'never opened');
    });

    test('a build without the native camera reads as no camera', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      expect(await NativeWebcamSource().open(), WebcamOpen.none);
    });

    test('the dialog uses it on a Mac and the camera plugin elsewhere', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      PlatformInfo.override = AppPlatform.macos;
      expect(container.read(webcamSourceFactoryProvider)(), isA<NativeWebcamSource>());
      final other = ProviderContainer();
      addTearDown(other.dispose);
      PlatformInfo.override = AppPlatform.windows;
      expect(other.read(webcamSourceFactoryProvider)(), isA<CameraWebcamSource>());
    });
  });
}
