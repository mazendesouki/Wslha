import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'ride_chat_repository.dart';

class RideChatScreen extends StatefulWidget {
  final String rideId;
  final String myPhone;
  final String myRole; // 'customer' | 'driver'
  final String otherPartyName;
  const RideChatScreen({
    super.key,
    required this.rideId,
    required this.myPhone,
    required this.myRole,
    required this.otherPartyName,
  });

  @override
  State<RideChatScreen> createState() => _RideChatScreenState();
}

class _RideChatScreenState extends State<RideChatScreen> {
  final _repo = RideChatRepository();
  final _msgCtrl = TextEditingController();
  final _scrollController = ScrollController();
  bool _sending = false;

  @override
  void dispose() {
    _msgCtrl.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final body = _msgCtrl.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);
    _msgCtrl.clear();
    try {
      await _repo.send(rideId: widget.rideId, senderPhone: widget.myPhone, senderRole: widget.myRole, body: body);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('ride_chat_send_failed'))));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
        children: [
          BrandedHeader(title: '💬 ${widget.otherPartyName}'),
          Expanded(
            child: StreamBuilder<List<RideMessage>>(
              stream: _repo.watch(widget.rideId),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final messages = snapshot.data!;
                if (messages.isEmpty) {
                  return Center(
                    child: Text(context.tr('ride_chat_empty'), style: const TextStyle(color: AppColors.textFaint)),
                  );
                }
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (_scrollController.hasClients) {
                    _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
                  }
                });
                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(16),
                  itemCount: messages.length,
                  itemBuilder: (context, i) {
                    final m = messages[i];
                    final isMine = m.senderPhone == widget.myPhone;
                    // Admin can post into this thread too (db/security-185,
                    // "اطّلاع الأدمن على محادثات الرحلات") to intervene on
                    // misconduct — labelled distinctly so neither side
                    // mistakes it for a message from the other party.
                    final isAdmin = m.senderRole == 'admin';
                    return Align(
                      alignment: isMine ? Alignment.centerLeft : Alignment.centerRight,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.72),
                        decoration: BoxDecoration(
                          color: isAdmin ? AppColors.error.withValues(alpha: 0.1) : (isMine ? AppColors.primary : context.surfaceColor),
                          borderRadius: BorderRadius.circular(14),
                          border: isAdmin ? Border.all(color: AppColors.error, width: 1.5) : (isMine ? null : Border.all(color: context.borderColor)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (isAdmin) ...[
                              Text(context.tr('ride_chat_admin_label'), style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w900, color: AppColors.error)),
                              const SizedBox(height: 3),
                            ],
                            Text(m.body, style: TextStyle(color: isAdmin ? AppColors.error : (isMine ? Colors.white : context.bodyText), fontSize: 14)),
                            const SizedBox(height: 4),
                            Text(
                              '${m.createdAt.hour.toString().padLeft(2, '0')}:${m.createdAt.minute.toString().padLeft(2, '0')}',
                              style: TextStyle(fontSize: 10, color: isMine ? Colors.white70 : AppColors.textFaint),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: context.surfaceColor, border: Border(top: BorderSide(color: context.borderColor))),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _msgCtrl,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        hintText: context.tr('ride_chat_hint'),
                        filled: true,
                        fillColor: context.mutedSurface,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide.none),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    onPressed: _sending ? null : _send,
                    icon: const Icon(Icons.send, color: AppColors.primary),
                  ),
                ],
              ),
            ),
          ),
        ],
        ),
      ),
    );
  }
}
