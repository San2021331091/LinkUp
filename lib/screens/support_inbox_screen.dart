import 'package:flutter/material.dart';
import 'package:vibely/authentication/supabase_auth.dart';

class SupportInboxScreen extends StatefulWidget {
  const SupportInboxScreen({super.key});

  @override
  State<SupportInboxScreen> createState() => _SupportInboxScreenState();
}

class _SupportInboxScreenState extends State<SupportInboxScreen> {
  late Future<List<Map<String, dynamic>>> _tickets = _load();

  Future<List<Map<String, dynamic>>> _load() => SupabaseAuth.supabase
      .from('support_tickets')
      .select('id, user_id, subject, status, created_at')
      .order('created_at', ascending: false);

  void _refresh() => setState(() => _tickets = _load());

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Support inbox'),
        actions: [
          IconButton(
            tooltip: 'Refresh tickets',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _tickets,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Center(child: Text('Could not load support tickets.'));
          }
          final tickets = snapshot.data;
          if (tickets == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (tickets.isEmpty) {
            return const Center(child: Text('No support tickets yet.'));
          }
          return ListView.builder(
            itemCount: tickets.length,
            itemBuilder: (context, index) {
              final ticket = tickets[index];
              return ListTile(
                title: Text(ticket['subject'].toString()),
                subtitle: Text('${ticket['status']} · ${ticket['user_id']}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => SupportThreadScreen(
                        ticketId: ticket['id'].toString(),
                        admin: true,
                      ),
                    ),
                  );
                  if (mounted) _refresh();
                },
              );
            },
          );
        },
      ),
    );
  }
}

class SupportThreadScreen extends StatefulWidget {
  const SupportThreadScreen({
    super.key,
    required this.ticketId,
    this.admin = false,
  });

  final String ticketId;
  final bool admin;

  @override
  State<SupportThreadScreen> createState() => _SupportThreadScreenState();
}

class _SupportThreadScreenState extends State<SupportThreadScreen> {
  final _reply = TextEditingController();
  Map<String, dynamic>? _ticket;
  List<Map<String, dynamic>> _replies = [];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _reply.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final client = SupabaseAuth.supabase;
    await _run(() async {
      final ticket = await client
          .from('support_tickets')
          .select('subject, message, status')
          .eq('id', widget.ticketId)
          .single();
      final replies = await client
          .from('support_ticket_replies')
          .select('from_admin, message, created_at')
          .eq('ticket_id', widget.ticketId)
          .order('created_at');
      if (!mounted) return;
      setState(() {
        _ticket = ticket;
        _replies = replies;
      });
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not update this ticket. Try refreshing.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() async {
    final message = _reply.text.trim();
    if (_busy || message.isEmpty) return;
    var sent = false;
    await _run(() async {
      await SupabaseAuth.supabase.from('support_ticket_replies').insert({
        'ticket_id': widget.ticketId,
        'message': message,
      });
      sent = true;
      if (mounted) _reply.clear();
    });
    if (mounted && sent) await _load();
  }

  Future<void> _setStatus(String status) async {
    var updated = false;
    await _run(() async {
      await SupabaseAuth.supabase
          .from('support_tickets')
          .update({'status': status})
          .eq('id', widget.ticketId)
          .select('id')
          .single();
      updated = true;
    });
    if (mounted && updated) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final ticket = _ticket;
    final closed = ticket?['status'] == 'closed';
    return Scaffold(
      appBar: AppBar(
        title: Text(ticket?['subject']?.toString() ?? 'Support ticket'),
        actions: [
          if (widget.admin && ticket != null)
            TextButton(
              onPressed: _busy
                  ? null
                  : () => _setStatus(closed ? 'open' : 'closed'),
              child: Text(closed ? 'Reopen' : 'Close'),
            ),
          IconButton(
            tooltip: 'Refresh conversation',
            onPressed: _busy ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?)
              Padding(padding: const EdgeInsets.all(12), child: Text(error)),
            if (ticket != null) ...[
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (closed) const ListTile(title: Text('Ticket closed')),
                    _message('Requester', ticket['message'].toString()),
                    for (final row in _replies)
                      _message(
                        row['from_admin'] == true
                            ? 'LinkUp Support'
                            : 'Requester',
                        row['message'].toString(),
                      ),
                  ],
                ),
              ),
              if (!closed)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _reply,
                          enabled: !_busy,
                          maxLength: 4000,
                          maxLines: 4,
                          minLines: 1,
                          decoration: const InputDecoration(labelText: 'Reply'),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Send reply',
                        onPressed: _busy ? null : _send,
                        icon: const Icon(Icons.send),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _message(String author, String message) => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(author, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 5),
          SelectableText(message),
        ],
      ),
    ),
  );
}
