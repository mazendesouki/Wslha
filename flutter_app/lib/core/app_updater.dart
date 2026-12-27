import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

/// Thrown when the download itself fails (bad HTTP status, i/o error) —
/// distinct from an install-trigger failure so callers can show the right
/// message for each ("couldn't download" vs "couldn't open the installer").
class ApkDownloadException implements Exception {
  final String message;
  ApkDownloadException(this.message);
  @override
  String toString() => message;
}

class ApkInstallException implements Exception {
  final String message;
  ApkInstallException(this.message);
  @override
  String toString() => message;
}

/// Downloads [apkUrl] to local storage (reporting 0.0–1.0 progress via
/// [onProgress], or null if the server didn't send a content-length) and
/// then hands the finished file to Android's own package installer via
/// open_filex — it resolves a content:// URI through its own bundled
/// FileProvider, so nothing extra needs declaring on this app's side
/// beyond the REQUEST_INSTALL_PACKAGES permission in AndroidManifest.xml.
///
/// This is the in-app replacement for launchUrl()-ing the APK straight
/// into the browser and leaving the user to find and open the download
/// themselves. Android still requires an explicit user tap on its own
/// install-confirmation screen either way — no app, including this one,
/// can silently install an update over itself; that's an OS security
/// boundary this can't and shouldn't try to bypass. What changes is that
/// the download + the handoff into that install screen both happen
/// in-app instead of needing a trip through the browser and Downloads.
///
/// Neither the initial connection nor the byte stream had a timeout
/// before this: on a poor connection (weak signal, a dead cell tower
/// hop, wifi that's technically "connected" but passing no traffic),
/// `http.Client().send()` or the chunk stream could simply never
/// complete — no exception, no progress, forever. The caller's `catch`
/// only ever fires on an actual error, so the user was left staring at
/// a progress bar frozen at whatever percentage it last reached, with
/// no feedback and no way to recover short of force-closing the app.
/// A _stallTimeout bounds both: the connect step via a plain Future
/// timeout (nothing to receive yet, so one deadline is enough), and the
/// download itself via Stream.timeout(), which resets on every chunk —
/// so a slow-but-steady download over a weak connection is never cut
/// off, only a connection that goes fully silent for the full window
/// is. The resulting TimeoutException's toString() contains
/// "TimeoutException", which error_messages.dart's isConnectivityError()
/// already recognizes, so update_required_screen.dart shows the same
/// friendly network-error message (and its "open in browser" fallback)
/// it already shows for any other dropped connection — no changes
/// needed there.
const _stallTimeout = Duration(seconds: 20);

Future<void> downloadAndInstallApk(
  String apkUrl, {
  required void Function(double? progress) onProgress,
}) async {
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/wslha-update.apk');

  // One try/catch covering both the connect and the stream steps — they
  // used to each have their own identical "wrap as ApkDownloadException"
  // catch block, which was flagged as duplicated code. The `on
  // ApkDownloadException` clause keeps the status-code check's message
  // passing through unwrapped, same as before this was merged.
  IOSink? sink;
  try {
    final response = await http.Client().send(http.Request('GET', Uri.parse(apkUrl))).timeout(_stallTimeout);
    if (response.statusCode != 200) {
      throw ApkDownloadException('http_${response.statusCode}');
    }

    final total = response.contentLength;
    var received = 0;
    sink = file.openWrite();
    await response.stream.timeout(_stallTimeout).listen((chunk) {
      sink!.add(chunk);
      received += chunk.length;
      if (total != null && total > 0) onProgress(received / total);
    }).asFuture<void>();
  } on ApkDownloadException {
    rethrow;
  } catch (e) {
    throw ApkDownloadException('$e');
  } finally {
    await sink?.close();
  }

  final result = await OpenFilex.open(file.path);
  if (result.type != ResultType.done) {
    throw ApkInstallException('${result.type}: ${result.message}');
  }
}
