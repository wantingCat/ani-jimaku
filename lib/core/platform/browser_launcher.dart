import 'dart:io';
import 'package:flutter/services.dart';

class BrowserLauncher {
  static const MethodChannel _channel =
      MethodChannel('com.kyomi.kyomi/browser');

  /// Opens [url] in the system external browser (Safari on iOS, default browser on Android).
  /// Returns `true` if launched, or `false` if unavailable so caller can copy URL as fallback.
  static Future<bool> openExternalUrl(String url) async {
    try {
      if (Platform.isIOS || Platform.isAndroid) {
        final ok = await _channel.invokeMethod<bool>('openUrl', {'url': url});
        return ok == true;
      }
      if (Platform.isWindows) {
        await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.run('open', [url]);
        return true;
      }
      if (Platform.isLinux) {
        await Process.run('xdg-open', [url]);
        return true;
      }
    } catch (_) {}
    return false;
  }
}
