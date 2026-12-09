import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/platform/platform_info.dart';

/// Keyboard shortcuts of the desktop app (S16.11). One map, so it can be tested.
class FocusSearchIntent extends Intent {
  const FocusSearchIntent();
}

class NewContactIntent extends Intent {
  const NewContactIntent();
}

class SaveIntent extends Intent {
  const SaveIntent();
}

class GoBackIntent extends Intent {
  const GoBackIntent();
}

/// Ctrl+F search, Ctrl+N new contact, Ctrl+S save, Esc back. On the Mac the
/// Command key takes Ctrl's place (⌘F, ⌘N, ⌘S), as every Mac app does.
Map<ShortcutActivator, Intent> desktopShortcutMap({bool? mac}) {
  final cmd = mac ?? PlatformInfo.isMacOS;
  SingleActivator key(LogicalKeyboardKey k) => SingleActivator(k, control: !cmd, meta: cmd);
  return {
    key(LogicalKeyboardKey.keyF): const FocusSearchIntent(),
    key(LogicalKeyboardKey.keyN): const NewContactIntent(),
    key(LogicalKeyboardKey.keyS): const SaveIntent(),
    const SingleActivator(LogicalKeyboardKey.escape): const GoBackIntent(),
  };
}

/// How the shortcut key is written in hints: "⌘" on the Mac, "Ctrl+" elsewhere.
String get shortcutPrefix => PlatformInfo.isMacOS ? '⌘' : 'Ctrl+';
