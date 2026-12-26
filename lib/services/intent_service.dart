import 'dart:io';
import 'package:flutter/services.dart';

/// Handles documents other apps hand DocHelper: Android intents (e.g.
/// opening a PDF from a file manager), and on iOS "Open in DocHelper", the
/// share sheet and the Files app (`DocumentOpener` in `AppDelegate.swift`,
/// which copies the file into the app's Documents folder first).
///
/// The app offers exactly one "Open with" entry, because opening a PDF from
/// somewhere else means one thing: read it. Every other operation is reached
/// from the viewer once the document is on screen, so there is no action to
/// carry through here — only a path.
class IntentService {
  static const _channel = MethodChannel('com.yourmateapps.pdfhelper/pdf');

  /// The document this app was launched to open, or was just handed, or
  /// null when there is none (or this is neither Android nor iOS).
  static Future<String?> getOpenedDocumentPath() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return null;
    }

    try {
      // Prefer native getPdfIntentData - reads directly from Activity intent.
      // This works reliably when MainActivity is started by the trampoline.
      final nativeData = await _channel.invokeMethod<Map<Object?, Object?>>(
        'getPdfIntentData',
      );
      if (nativeData != null && nativeData['path'] != null) {
        final path = nativeData['path']! as String;
        return path;
      }

      return null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// On iOS, calls [onOpened] whenever another app hands DocHelper a file
  /// while it runs; null stops. Android's listener hears of those through
  /// its intents instead.
  static void listenForOpenedDocuments(void Function()? onOpened) {
    if (!Platform.isIOS) return;
    _channel.setMethodCallHandler(
      onOpened == null
          ? null
          : (call) async {
              if (call.method == 'documentOpened') onOpened();
            },
    );
  }
}
