import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/authentication/supabase_auth.dart';

class LiveChatPanel extends StatefulWidget {
  const LiveChatPanel({
    super.key,
    required this.messages,
    required this.onSendText,
    required this.onSendSticker,
    required this.onShare,
  });

  final List<Map<String, dynamic>> messages;
  final ValueChanged<String> onSendText;
  final ValueChanged<String> onSendSticker;
  final VoidCallback onShare;

  @override
  State<LiveChatPanel> createState() => _LiveChatPanelState();
}

class _LiveChatPanelState extends State<LiveChatPanel> {
  final TextEditingController _composer = TextEditingController();
  final Map<String, Future<String>> _nameRequests = {};

  @override
  void dispose() {
    _composer.dispose();
    super.dispose();
  }

  Future<String> _loadSenderName(String userId, String role) {
    if (userId.isEmpty) return Future.value(role == 'host' ? 'Host' : 'Viewer');
    if (userId == SupabaseAuth.currentUserId) return Future.value('You');
    return _nameRequests.putIfAbsent(userId, () async {
      try {
        final profile = await SupabaseAuth.supabase
            .from('users')
            .select('name')
            .eq('uid', userId)
            .maybeSingle();
        final name = profile?['name']?.toString().trim() ?? '';
        return name.isEmpty ? (role == 'host' ? 'Host' : 'Viewer') : name;
      } catch (_) {
        return role == 'host' ? 'Host' : 'Viewer';
      }
    });
  }

  void _submit() {
    final text = _composer.text.trim();
    if (text.isEmpty) return;
    widget.onSendText(text);
    _composer.clear();
  }

  String _stickerLabel(String sticker) {
    switch (sticker) {
      case 'heart':
        return '❤️';
      case 'laugh':
        return '😂';
      case 'clap':
        return '👏';
      case 'fire':
        return '🔥';
      case 'share':
        return '📣 Share this live';
      default:
        return '✨';
    }
  }

  Widget _buildMessage(Map<String, dynamic> message) {
    final senderId = message['sender_id']?.toString() ?? '';
    final senderRole = message['sender_role']?.toString() ?? 'viewer';
    final isSticker = message['kind'] == 'sticker';
    final content = isSticker
        ? _stickerLabel(message['sticker']?.toString() ?? '')
        : message['text']?.toString() ?? '';

    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: FutureBuilder<String>(
        future: _loadSenderName(senderId, senderRole),
        builder: (context, snapshot) {
          final sender = snapshot.data ?? (senderRole == 'host' ? 'Host' : 'Viewer');
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.38),
              borderRadius: BorderRadius.circular(12),
            ),
            child: RichText(
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              text: TextSpan(
                children: [
                  TextSpan(
                    text: '$sender  ',
                    style: GoogleFonts.poppins(
                      color: senderRole == 'host'
                          ? const Color(0xFFFF9C54)
                          : const Color(0xFF9CCBFF),
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  TextSpan(
                    text: content,
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontSize: isSticker ? 15 : 11,
                      fontWeight: isSticker
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _stickerButton(String label, String sticker) => ActionChip(
    label: Text(label, style: const TextStyle(fontSize: 12)),
    onPressed: () => widget.onSendSticker(sticker),
    visualDensity: VisualDensity.compact,
    backgroundColor: Colors.white.withValues(alpha: 0.12),
    side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
    labelStyle: const TextStyle(color: Colors.white),
    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  @override
  Widget build(BuildContext context) {
    final recentMessages = widget.messages.length > 30
        ? widget.messages.sublist(widget.messages.length - 30)
        : widget.messages;

    return Container(
      padding: const EdgeInsets.fromLTRB(9, 8, 9, 7),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.44),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (recentMessages.isNotEmpty)
            SizedBox(
              height: 100,
              child: ListView.builder(
                reverse: true,
                itemCount: recentMessages.length,
                itemBuilder: (context, index) => _buildMessage(
                  recentMessages[recentMessages.length - index - 1],
                ),
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _stickerButton('❤️', 'heart'),
                const SizedBox(width: 5),
                _stickerButton('😂', 'laugh'),
                const SizedBox(width: 5),
                _stickerButton('👏', 'clap'),
                const SizedBox(width: 5),
                _stickerButton('🔥', 'fire'),
                const SizedBox(width: 5),
                _stickerButton('Share this', 'share'),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _composer,
                  minLines: 1,
                  maxLines: 2,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _submit(),
                  style: GoogleFonts.poppins(color: Colors.white, fontSize: 12),
                  decoration: InputDecoration(
                    hintText: 'Add a live comment…',
                    hintStyle: GoogleFonts.poppins(
                      color: Colors.white54,
                      fontSize: 11,
                    ),
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.1),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Share live stream',
                onPressed: widget.onShare,
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.ios_share_rounded,
                  color: Colors.white,
                  size: 20,
                ),
              ),
              IconButton(
                tooltip: 'Send comment',
                onPressed: _submit,
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.send_rounded,
                  color: Color(0xFF9CCBFF),
                  size: 20,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
