import 'dart:io';

import 'package:logging/logging.dart';

final _logger = Logger('GuangutOsBridge');

/// Cross-platform OS bridge for macOS and Windows native actions:
/// - Media / Volume / Lock / Sleep / Ping controls
/// - Native desktop notifications
/// - Remote KVM mouse / keyboard input injection
/// - Deskflow Software KVM companion detection & launch
class GuangutOsBridge {
  static String _escapeAppleScript(String input) {
    return input.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', ' ');
  }

  static String _escapePowerShell(String input) {
    return input.replaceAll("'", "''").replaceAll('\n', ' ');
  }

  static Future<void> showNotification({
    required String title,
    required String body,
    bool playPing = false,
  }) async {
    try {
      if (Platform.isMacOS) {
        final safeTitle = _escapeAppleScript(title);
        final safeBody = _escapeAppleScript(body);
        final soundClause = playPing ? ' sound name "Glass"' : '';
        await Process.run('osascript', [
          '-e',
          'display notification "$safeBody" with title "$safeTitle"$soundClause',
        ]);
        if (playPing) {
          await Process.run('afplay', ['/System/Library/Sounds/Glass.aiff']);
        }
      } else if (Platform.isWindows) {
        final safeTitle = _escapePowerShell(title);
        final safeBody = _escapePowerShell(body);
        final script = '''
Add-Type -AssemblyName System.Windows.Forms
\$notify = New-Object System.Windows.Forms.NotifyIcon
\$notify.Icon = [System.Drawing.SystemIcons]::Information
\$notify.BalloonTipIcon = [System.Windows.Forms.ToolTipIcon]::Info
\$notify.BalloonTipTitle = '$safeTitle'
\$notify.BalloonTipText = '$safeBody'
\$notify.Visible = \$true
\$notify.ShowBalloonTip(4000)
${playPing ? '[console]::beep(880, 220); [console]::beep(1174, 280)' : ''}
Start-Sleep -Milliseconds 4200
\$notify.Dispose()
''';
        await Process.start('powershell', ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', script]);
      }
    } catch (e) {
      _logger.warning('Failed to show desktop notification: $e');
    }
  }

  static Future<bool> executeRemoteControl(String action) async {
    try {
      if (Platform.isMacOS) {
        switch (action) {
          case 'play_pause':
            await Process.run('osascript', ['-e', 'tell application "System Events" to key code 16 using {command down}']);
            await Process.run('osascript', ['-e', 'tell application "Music" to playpause']).catchError((_) => ProcessResult(0, 0, '', ''));
            return true;
          case 'next_track':
            await Process.run('osascript', ['-e', 'tell application "Music" to next track']).catchError((_) => ProcessResult(0, 0, '', ''));
            return true;
          case 'prev_track':
            await Process.run('osascript', ['-e', 'tell application "Music" to previous track']).catchError((_) => ProcessResult(0, 0, '', ''));
            return true;
          case 'volume_up':
            await Process.run('osascript', ['-e', 'set volume output volume ((output volume of (get volume settings)) + 10)']);
            return true;
          case 'volume_down':
            await Process.run('osascript', ['-e', 'set volume output volume ((output volume of (get volume settings)) - 10)']);
            return true;
          case 'volume_mute':
            await Process.run('osascript', ['-e', 'set volume output muted not (output muted of (get volume settings))']);
            return true;
          case 'lock_screen':
            await Process.run('osascript', [
              '-e',
              'tell application "System Events" to keystroke "q" using {control down, command down}',
            ]);
            return true;
          case 'sleep':
            await Process.run('pmset', ['displaysleepnow']);
            return true;
          case 'ping':
            await showNotification(title: 'LocalSend Guangut', body: 'Ping from paired device!', playPing: true);
            return true;
        }
      } else if (Platform.isWindows) {
        switch (action) {
          case 'play_pause':
            return _winSendVirtualKey(0xB3);
          case 'next_track':
            return _winSendVirtualKey(0xB0);
          case 'prev_track':
            return _winSendVirtualKey(0xB1);
          case 'volume_up':
            return _winSendVirtualKey(0xAF);
          case 'volume_down':
            return _winSendVirtualKey(0xAE);
          case 'volume_mute':
            return _winSendVirtualKey(0xAD);
          case 'lock_screen':
            await Process.run('rundll32.exe', ['user32.dll,LockWorkStation']);
            return true;
          case 'sleep':
            await Process.run('powershell', [
              '-NoProfile',
              '-Command',
              '(Add-Type -MemberDefinition "[DllImport(\\"user32.dll\\")] public static extern int SendMessage(int hWnd, int hMsg, int wParam, int lParam);" -Name "Win32SendMessage" -Namespace Win32Functions -PassThru)::SendMessage(-1, 0x0112, 0xF170, 2)',
            ]);
            return true;
          case 'ping':
            await showNotification(title: 'LocalSend Guangut', body: 'Ping from paired device!', playPing: true);
            return true;
        }
      }
    } catch (e) {
      _logger.warning('Remote control "$action" failed: $e');
    }
    return false;
  }

  static Future<bool> _winSendVirtualKey(int vkCode) async {
    final script = '''
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class GuangutKey {
  [DllImport("user32.dll")]
  public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
}
"@
[GuangutKey]::keybd_event($vkCode, 0, 0, [UIntPtr]::Zero)
[GuangutKey]::keybd_event($vkCode, 0, 2, [UIntPtr]::Zero)
''';
    final res = await Process.run('powershell', ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', script]);
    return res.exitCode == 0;
  }

  static Future<bool> executeKvmEvent(Map<String, dynamic> payload) async {
    final type = payload['type'] as String? ?? '';
    try {
      if (Platform.isMacOS) {
        switch (type) {
          case 'move':
            final dx = (payload['dx'] as num? ?? 0).toDouble();
            final dy = (payload['dy'] as num? ?? 0).toDouble();
            await Process.run('python3', [
              '-c',
              'import Quartz; loc=Quartz.CGEventGetLocation(Quartz.CGEventCreate(None)); '
                  'e=Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (loc.x+$dx, loc.y+$dy), 0); '
                  'Quartz.CGEventPost(Quartz.kCGHIDEventTap, e)',
            ]);
            return true;
          case 'click':
            final button = payload['button'] as String? ?? 'left';
            final isRight = button == 'right';
            final down = isRight ? 'kCGEventRightMouseDown' : 'kCGEventLeftMouseDown';
            final up = isRight ? 'kCGEventRightMouseUp' : 'kCGEventLeftMouseUp';
            final btn = isRight ? 'kCGMouseButtonRight' : 'kCGMouseButtonLeft';
            await Process.run('python3', [
              '-c',
              'import Quartz; loc=Quartz.CGEventGetLocation(Quartz.CGEventCreate(None)); '
                  'Quartz.CGEventPost(Quartz.kCGHIDEventTap, Quartz.CGEventCreateMouseEvent(None, Quartz.$down, loc, Quartz.$btn)); '
                  'Quartz.CGEventPost(Quartz.kCGHIDEventTap, Quartz.CGEventCreateMouseEvent(None, Quartz.$up, loc, Quartz.$btn))',
            ]);
            return true;
          case 'scroll':
            final dy = (payload['dy'] as num? ?? 0).round();
            await Process.run('python3', [
              '-c',
              'import Quartz; e=Quartz.CGEventCreateScrollWheelEvent(None, Quartz.kCGScrollEventUnitLine, 1, $dy); '
                  'Quartz.CGEventPost(Quartz.kCGHIDEventTap, e)',
            ]);
            return true;
          case 'text':
            final text = _escapeAppleScript(payload['text'] as String? ?? '');
            await Process.run('osascript', ['-e', 'tell application "System Events" to keystroke "$text"']);
            return true;
          case 'shortcut':
            final key = _escapeAppleScript(payload['key'] as String? ?? '');
            final mods = <String>[];
            if (payload['cmdOrCtrl'] == true) mods.add('command down');
            if (payload['shift'] == true) mods.add('shift down');
            if (payload['alt'] == true) mods.add('option down');
            final usingClause = mods.isEmpty ? '' : ' using {${mods.join(', ')}}';
            await Process.run('osascript', ['-e', 'tell application "System Events" to keystroke "$key"$usingClause']);
            return true;
        }
      } else if (Platform.isWindows) {
        switch (type) {
          case 'move':
            final dx = (payload['dx'] as num? ?? 0).round();
            final dy = (payload['dy'] as num? ?? 0).round();
            final script = '''
Add-Type -AssemblyName System.Windows.Forms
\$pos = [System.Windows.Forms.Cursor]::Position
[System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point((\$pos.X + $dx), (\$pos.Y + $dy))
''';
            await Process.run('powershell', ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', script]);
            return true;
          case 'click':
            final button = payload['button'] as String? ?? 'left';
            final flags = button == 'right' ? '0x0008, 0x0010' : '0x0002, 0x0004';
            final parts = flags.split(', ');
            final script = '''
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class GuangutMouse {
  [DllImport("user32.dll")]
  public static extern void mouse_event(uint dwFlags, uint dx, uint dy, int dwData, UIntPtr dwExtraInfo);
}
"@
[GuangutMouse]::mouse_event(${parts[0]}, 0, 0, 0, [UIntPtr]::Zero)
[GuangutMouse]::mouse_event(${parts[1]}, 0, 0, 0, [UIntPtr]::Zero)
''';
            await Process.run('powershell', ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', script]);
            return true;
          case 'scroll':
            final dy = (payload['dy'] as num? ?? 0).round() * 120;
            final script = '''
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class GuangutScroll {
  [DllImport("user32.dll")]
  public static extern void mouse_event(uint dwFlags, uint dx, uint dy, int dwData, UIntPtr dwExtraInfo);
}
"@
[GuangutScroll]::mouse_event(0x0800, 0, 0, $dy, [UIntPtr]::Zero)
''';
            await Process.run('powershell', ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', script]);
            return true;
          case 'text':
            final raw = payload['text'] as String? ?? '';
            final escaped = _escapePowerShell(
              raw.replaceAll('{', '{{}').replaceAll('}', '{}}').replaceAll('+', '{+}').replaceAll('^', '{^}').replaceAll('%', '{%}').replaceAll('~', '{~}'),
            );
            final script = "Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.SendKeys]::SendWait('$escaped')";
            await Process.run('powershell', ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', script]);
            return true;
          case 'shortcut':
            final key = _escapePowerShell(payload['key'] as String? ?? '');
            final prefix = StringBuffer();
            if (payload['cmdOrCtrl'] == true) prefix.write('^');
            if (payload['shift'] == true) prefix.write('+');
            if (payload['alt'] == true) prefix.write('%');
            final script = "Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.SendKeys]::SendWait('${prefix.toString()}$key')";
            await Process.run('powershell', ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', script]);
            return true;
        }
      }
    } catch (e) {
      _logger.warning('KVM event "$type" failed: $e');
    }
    return false;
  }

  static Future<bool> writeImageToClipboard(String pngFilePath) async {
    try {
      if (Platform.isMacOS) {
        final safePath = _escapeAppleScript(pngFilePath);
        final res = await Process.run('osascript', [
          '-e',
          'set the clipboard to (read (POSIX file "$safePath") as «class PNGf»)',
        ]);
        return res.exitCode == 0;
      } else if (Platform.isWindows) {
        final safePath = _escapePowerShell(pngFilePath);
        final script = '''
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
\$img = [System.Drawing.Image]::FromFile('$safePath')
[System.Windows.Forms.Clipboard]::SetImage(\$img)
\$img.Dispose()
''';
        final res = await Process.run('powershell', ['-NoProfile', '-STA', '-WindowStyle', 'Hidden', '-Command', script]);
        return res.exitCode == 0;
      }
    } catch (e) {
      _logger.warning('Failed to write image to clipboard: $e');
    }
    return false;
  }

  static Future<bool> isDeskflowInstalled() async {
    if (Platform.isMacOS) {
      return Directory('/Applications/Deskflow.app').existsSync();
    } else if (Platform.isWindows) {
      return File(r'C:\Program Files\Deskflow\deskflow.exe').existsSync() ||
          File(r'C:\Program Files (x86)\Deskflow\deskflow.exe').existsSync();
    }
    return false;
  }

  static Future<bool> launchDeskflow() async {
    try {
      if (Platform.isMacOS && Directory('/Applications/Deskflow.app').existsSync()) {
        await Process.start('open', ['-a', 'Deskflow']);
        return true;
      } else if (Platform.isWindows) {
        const p1 = r'C:\Program Files\Deskflow\deskflow.exe';
        const p2 = r'C:\Program Files (x86)\Deskflow\deskflow.exe';
        if (File(p1).existsSync()) {
          await Process.start(p1, []);
          return true;
        } else if (File(p2).existsSync()) {
          await Process.start(p2, []);
          return true;
        }
      }
    } catch (e) {
      _logger.warning('Failed to launch Deskflow: $e');
    }
    return false;
  }
}
