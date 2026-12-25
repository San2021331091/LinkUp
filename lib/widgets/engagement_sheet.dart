import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/models/user.dart';
import 'package:vibely/screens/profile_screen.dart';

/// Bottom sheet listing who liked and who viewed a video.
/// [initialTab] 0 = Liked by, 1 = Viewed by.
Future<void> showEngagementSheet(
  BuildContext context, {
  required String videoId,
  int initialTab = 0,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF0F172A),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _EngagementSheet(videoId: videoId, initialTab: initialTab),
  );
}

class _EngagementSheet extends StatefulWidget {
  const _EngagementSheet({required this.videoId, required this.initialTab});
  final String videoId;
  final int initialTab;

  @override
  State<_EngagementSheet> createState() => _EngagementSheetState();
}

class _EngagementSheetState extends State<_EngagementSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  List<User> _likers = const [];
  List<User> _viewers = const [];
  List<User> _sharers = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 2),
    );
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<List<User>> _fetchPeople(String table, String orderColumn) async {
    final client = SupabaseAuth.maybeClient!;
    final rows = await client
        .from(table)
        .select('user_id')
        .eq('video_id', widget.videoId)
        .order(orderColumn, ascending: false)
        .limit(200);
    final ids = <String>[];
    for (final row in rows as List) {
      final id = (row as Map)['user_id']?.toString() ?? '';
      if (id.isNotEmpty && !ids.contains(id)) ids.add(id);
    }
    if (ids.isEmpty) return const [];
    final users = await client.from('users').select().inFilter('uid', ids);
    final byId = <String, User>{};
    for (final row in users as List) {
      final user = User.fromMap(Map<String, dynamic>.from(row as Map));
      if (user.uid != null) byId[user.uid!] = user;
    }
    return [
      for (final id in ids) byId[id] ?? User(uid: id, name: 'LinkUp user'),
    ];
  }

  Future<void> _load() async {
    if (SupabaseAuth.maybeClient == null) {
      setState(() {
        _loading = false;
        _error = 'Sign in to see who liked and viewed this video.';
      });
      return;
    }
    try {
      final results = await Future.wait([
        _fetchPeople('video_likes', 'created_at'),
        _fetchPeople('video_views', 'last_viewed_at'),
        _fetchPeople('video_shares', 'created_at'),
      ]); 
      if (!mounted) return;
      setState(() {
        _likers = results[0];
        _viewers = results[1];
        _sharers = results[2];
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            'Could not load the list yet. The video_likes_views SQL may not have been run in Supabase.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * 0.62;
    return SafeArea(
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            TabBar(
              controller: _tabs,
              indicatorColor: const Color(0xFF60A5FA),
              labelColor: Colors.white,
              unselectedLabelColor: Colors.white54,
              tabs: [
                Tab(text: 'Liked by (${_likers.length})'),
                Tab(text: 'Viewed by (${_viewers.length})'),
                Tab(text: 'Shared by (${_sharers.length})'),
              ],
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                  ? _message(_error!)
                  : TabBarView(
                      controller: _tabs,
                      children: [
                        _peopleList(_likers, 'No likes yet.'),
                        _peopleList(_viewers, 'No viewers recorded yet.'),
                        _peopleList(_sharers, 'No shares yet.'),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _message(String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: GoogleFonts.poppins(color: Colors.white70, height: 1.45),
      ),
    ),
  );

  Widget _peopleList(List<User> people, String emptyText) {
    if (people.isEmpty) return _message(emptyText);
    return ListView.builder(
      itemCount: people.length,
      itemBuilder: (context, index) {
        final user = people[index];
        final name = (user.name?.trim().isNotEmpty ?? false)
            ? user.name!.trim()
            : 'LinkUp user';
        return ListTile(
          leading: CircleAvatar(
            backgroundColor: const Color(0xFF1E293B),
            backgroundImage:
                (user.image != null && user.image!.startsWith('http'))
                ? NetworkImage(user.image!)
                : null,
            child: (user.image == null || !user.image!.startsWith('http'))
                ? Text(name.characters.first.toUpperCase())
                : null,
          ),
          title: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
          onTap: user.uid == null
              ? null
              : () {
                  Navigator.of(context).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ProfileScreen(userId: user.uid!),
                    ),
                  );
                },
        );
      },
    );
  }
}
