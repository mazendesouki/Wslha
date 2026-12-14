import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../airport/airport_repository.dart';

/// db/security-215 — view-only flight-ticket photo for the ride's
/// assigned driver. Deliberately minimal: a plain zoomable Image, no
/// save/share action anywhere in this screen (there's nothing to tap to
/// save it — not a missing feature, the point) and no screenshot
/// blocking either, by explicit choice. The signed URL is fetched fresh
/// every time this screen opens and is never cached/stored — it's
/// short-lived (2 minutes server-side) and only ever lives in memory for
/// as long as this screen is on screen.
class TicketViewerScreen extends StatefulWidget {
  final String rideId;
  const TicketViewerScreen({super.key, required this.rideId});

  @override
  State<TicketViewerScreen> createState() => _TicketViewerScreenState();
}

class _TicketViewerScreenState extends State<TicketViewerScreen> {
  final _repo = AirportRepository();
  String? _url;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final url = await _repo.fetchTicketSignedUrl(widget.rideId);
    if (!mounted) return;
    setState(() {
      _url = url;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(context.tr('ticket_viewer_title')),
      ),
      body: Center(
        child: _loading
            ? const CircularProgressIndicator(color: Colors.white)
            : _url == null
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      context.tr('ticket_viewer_error'),
                      style: const TextStyle(color: Colors.white70),
                      textAlign: TextAlign.center,
                    ),
                  )
                : InteractiveViewer(
                    minScale: 1,
                    maxScale: 5,
                    child: Image.network(
                      _url!,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          context.tr('ticket_viewer_error'),
                          style: const TextStyle(color: Colors.white70),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ),
      ),
    );
  }
}
