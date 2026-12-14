import '../../core/supabase_client.dart';

class RideMessage {
  final String id;
  final String senderPhone;
  final String senderRole;
  final String body;
  final DateTime createdAt;
  const RideMessage({
    required this.id,
    required this.senderPhone,
    required this.senderRole,
    required this.body,
    required this.createdAt,
  });

  factory RideMessage.fromRow(Map<String, dynamic> r) => RideMessage(
        id: r['id'] as String,
        senderPhone: r['sender_phone'] as String,
        senderRole: r['sender_role'] as String,
        body: r['body'] as String,
        createdAt: DateTime.parse(r['created_at'] as String).toLocal(),
      );
}

/// ride_messages is directly SELECT-able (db/security-69 — same open-by-id
/// trust model as rides/driver_locations/ride-track.astro) so Realtime
/// streaming works, but every INSERT goes through send_ride_message(),
/// which verifies the sender is an actual participant in that ride.
class RideChatRepository {
  Future<void> send({
    required String rideId,
    required String senderPhone,
    required String senderRole,
    required String body,
  }) async {
    await sb.rpc('send_ride_message', params: {
      'p_ride_id': rideId,
      'p_sender_phone': senderPhone,
      'p_sender_role': senderRole,
      'p_body': body,
    });
  }

  Stream<List<RideMessage>> watch(String rideId) {
    return sb
        .from('ride_messages')
        .stream(primaryKey: ['id'])
        .eq('ride_id', rideId)
        // SupabaseStreamBuilder.order() defaults to ascending: false (newest
        // first) — the opposite of the one-shot query builder's default.
        // Left implicit, this put the newest message at index 0, which
        // ride_chat_screen.dart's plain top-to-bottom ListView then rendered
        // at the TOP of the screen instead of the bottom (reported live:
        // the reply appeared above the message it was replying to, the
        // reverse of every normal chat UI). Explicit ascending: true is the
        // actual chronological order a chat needs.
        .order('created_at', ascending: true)
        .map((rows) {
          // supabase_flutter's realtime stream can emit a transient snapshot
          // where the same row appears twice right after an insert (the
          // initial REST snapshot and the just-arrived realtime event
          // briefly overlap before the internal cache reconciles) — seen as
          // a message flashing doubled for a moment then collapsing back to
          // one. Deduping by id here makes that never visible at all,
          // regardless of the exact timing on the stream's side.
          final seen = <String>{};
          final deduped = <RideMessage>[];
          for (final row in rows) {
            final msg = RideMessage.fromRow(row);
            if (seen.add(msg.id)) deduped.add(msg);
          }
          return deduped;
        });
  }
}
