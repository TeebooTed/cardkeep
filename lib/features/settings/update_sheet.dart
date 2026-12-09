import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../app/theme.dart';
import '../../core/platform/platform_info.dart';
import '../../core/update/mac_updater.dart';
import '../../core/update/updater.dart';
import '../../core/update/windows_updater.dart';

/// Checks GitHub Releases, then shows what's new and installs the update (an APK on the
/// phone, a new app folder on Windows). The Mac and Linux apps open the download in the browser.
/// The check for whichever platform this is.
Future<UpdateInfo> checkForUpdate() {
  if (PlatformInfo.isWindows) return WindowsUpdater.instance.check();
  final browser = _browserUpdater;
  if (browser != null) return browser.check();
  return Updater.check();
}

/// The updater that opens the download in the browser (Mac, Linux), or null.
BrowserDownloadUpdater? get _browserUpdater {
  if (PlatformInfo.isMacOS) return MacUpdater.instance;
  if (PlatformInfo.isLinux) return LinuxUpdater.instance;
  return null;
}

Future<void> showUpdateSheet(BuildContext context) =>
    showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const _UpdateSheet());

class _UpdateSheet extends StatefulWidget {
  const _UpdateSheet();
  @override
  State<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<_UpdateSheet> {
  UpdateInfo? _info;
  String? _error;
  double? _progress;
  String _status = 'Downloading';
  File? _apk;

  /// Mac and Linux: the download was handed to the browser.
  bool _browserOpened = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() => _error = null);
    try {
      final i = await checkForUpdate();
      if (mounted) setState(() => _info = i);
    } on UpdateException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// Windows: download and check the zip, unpack it beside the app, then hand over to the
  /// helper, which swaps the folders and starts the new version after this one closes.
  Future<void> _installWindows() async {
    final updater = WindowsUpdater.instance;
    final problem = updater.installProblem();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _error = null;
      _progress = 0;
      _status = 'Downloading';
    });
    try {
      _apk ??= await updater.download(_info!, (p) => mounted ? setState(() => _progress = p) : null);
      if (mounted) setState(() => _status = 'Unpacking');
      final staging = await updater.stage(_apk!);
      if (mounted) setState(() => _status = 'Restarting CardKeep');
      await updater.applyAndQuit(staging);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e is UpdateException ? e.message : 'The update did not work. Please try again.';
          _progress = null;
        });
      }
    }
  }

  /// Mac and Linux: open the download in the browser; the user puts the new version in place.
  Future<void> _openInBrowser(BrowserDownloadUpdater updater) async {
    setState(() => _error = null);
    try {
      await updater.openDownload(_info!);
      if (mounted) setState(() => _browserOpened = true);
    } on UpdateException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _install() async {
    if (PlatformInfo.isWindows) return _installWindows();
    final browser = _browserUpdater;
    if (browser != null) return _openInBrowser(browser);
    setState(() {
      _error = null;
      _progress = 0;
    });
    try {
      _apk ??= await Updater.download(_info!, (p) => mounted ? setState(() => _progress = p) : null);
      if (mounted) setState(() => _progress = null);
      await Updater.install(_apk!);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e is UpdateException ? e.message : 'The update did not work. Please try again.';
          _progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final i = _info;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Updates', style: AppText.heading),
              const SizedBox(height: 4),
              Text(
                'Checks github.com/${_browserUpdater != null ? BrowserDownloadUpdater.repo : Updater.repo}. Nothing else is sent.',
                style: AppText.secondary,
              ),
              const SizedBox(height: 16),
              if (i == null && _error == null) const Center(child: CircularProgressIndicator()),
              if (i != null && !i.available)
                Text('CardKeep ${i.current} is the latest version.', style: AppText.bodyStrong),
              if (i != null && i.available) ...[
                Text('CardKeep ${i.latest} is available (you have ${i.current}).', style: AppText.bodyStrong),
                const SizedBox(height: 12),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final n in i.notes)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                [n.version, if (n.date != null) DateFormat('MMM d, y').format(n.date!)].join(' · '),
                                style: AppText.overline,
                              ),
                              const SizedBox(height: 4),
                              Text(_plain(n.body), style: AppText.secondary),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                if (_progress != null) ...[
                  LinearProgressIndicator(value: _progress),
                  const SizedBox(height: 8),
                  Text(
                    _status == 'Downloading' ? 'Downloading ${(_progress! * 100).round()}%' : '$_status…',
                    style: AppText.secondary,
                  ),
                ] else if (!i.canInstall)
                  Text(
                    PlatformInfo.isWindows
                        ? 'No Windows download in that release.'
                        : PlatformInfo.isMacOS
                        ? 'No Mac download in that release.'
                        : PlatformInfo.isLinux
                        ? 'No Linux download in that release.'
                        : 'No download for this phone in that release.',
                    style: AppText.secondary,
                  )
                else if (_browserUpdater != null)
                  FilledButton.icon(
                    onPressed: _install,
                    icon: const Icon(Icons.open_in_new),
                    label: Text(_browserOpened ? 'Download again' : 'Download in browser'),
                  )
                else
                  FilledButton.icon(
                    onPressed: _install,
                    icon: const Icon(Icons.system_update_alt),
                    label: Text(_apk == null ? 'Download and install' : 'Install'),
                  ),
                const SizedBox(height: 6),
                Text(
                  PlatformInfo.isWindows
                      ? 'Your contacts are kept. CardKeep closes and opens again on the new version; if the new '
                            'version will not start, the old one comes back.'
                      : PlatformInfo.isMacOS
                      ? 'Your contacts are kept. Quit CardKeep, unzip the download and drag CardKeep into '
                            'Applications, replacing the old one. The first time, Control-click it and choose Open.'
                      : PlatformInfo.isLinux
                      ? 'Your contacts are kept. Quit CardKeep, unpack the download over the old CardKeep folder '
                            'and run ./install.sh again.'
                      : 'Your contacts are kept. Android asks you to confirm the install.',
                  style: AppText.secondary,
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: AppText.body.copyWith(color: Tokens.hotFg)),
                const SizedBox(height: 8),
                OutlinedButton(onPressed: i == null ? _check : _install, child: const Text('Try again')),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Release notes are Markdown from the CHANGELOG; show them as plain text and
  /// rejoin the hard-wrapped lines (an indented line continues the one above).
  static String _plain(String md) => md
      .replaceAll(RegExp(r'\r?\n[ \t]+(?=\S)'), ' ')
      .replaceAll(RegExp(r'^#+\s*', multiLine: true), '')
      .replaceAllMapped(RegExp(r'\*\*(.+?)\*\*'), (m) => m[1]!)
      .replaceAll(RegExp(r'^\s*[-*]\s+', multiLine: true), '• ')
      .trim();
}
