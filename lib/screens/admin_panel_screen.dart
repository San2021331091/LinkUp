import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/widgets/video_post_edit_dialog.dart';

class AdminPanelScreen extends StatefulWidget {
  const AdminPanelScreen({super.key});

  @override
  State<AdminPanelScreen> createState() => _AdminPanelScreenState();
}

class _AdminPanelScreenState extends State<AdminPanelScreen> {
  final TextEditingController _password = TextEditingController();
  bool _signedIn = false;
  String? _error;
  bool _busy = false;
  bool _checkingAdminAccess = true;
  bool _adminEmailMatches = false;
  String? _adminRole;
  String? _accessRefreshError;
  Map<String, dynamic>? _overview;
  List<Map<String, dynamic>> _users = [];
  List<Map<String, dynamic>> _videos = [];
  List<Map<String, dynamic>> _statuses = [];
  List<Map<String, dynamic>> _comments = [];
  List<Map<String, dynamic>> _earnings = [];
  int _userCount = 0;
  int _videoCount = 0;

  String? get _configuredAdminEmail =>
      dotenv.isInitialized ? dotenv.env['ADMIN_EMAIL']?.trim() : null;
  String? get _configuredAdminPassword =>
      dotenv.isInitialized ? dotenv.env['ADMIN_PASSWORD'] : null;
  bool get _isCurrentAdminAccount =>
      _adminEmailMatches && _adminRole?.toLowerCase() == 'admin';

  bool get _credentialsConfigured =>
      (_configuredAdminEmail?.isNotEmpty ?? false) &&
      (_configuredAdminPassword?.isNotEmpty ?? false);

  @override
  void initState() {
    super.initState();
    _refreshAdminAccess();
  }

  Future<void> _refreshAdminAccess() async {
    if (mounted) {
      setState(() {
        _checkingAdminAccess = true;
        _accessRefreshError = null;
      });
    }

    final client = SupabaseAuth.maybeClient;
    if (client == null) {
      if (!mounted) return;
      setState(() {
        _adminEmailMatches = false;
        _adminRole = null;
        _checkingAdminAccess = false;
        _accessRefreshError = 'Supabase is not configured in this build.';
      });
      return;
    }

    try {
      // Refresh the JWT so changes to raw_app_meta_data are reflected in the
      // role claim used by this screen and Supabase RLS policies.
      final refreshed = await client.auth.refreshSession();
      final user = refreshed.user ?? client.auth.currentUser;
      final configured = _configuredAdminEmail?.trim().toLowerCase();
      final currentEmail = user?.email?.trim().toLowerCase();
      final role = user?.appMetadata['role']?.toString().trim().toLowerCase();
      if (!mounted) return;
      setState(() {
        _adminEmailMatches =
            configured != null &&
            configured.isNotEmpty &&
            configured == currentEmail;
        _adminRole = role;
        _checkingAdminAccess = false;
      });
    } catch (error) {
      if (!mounted) return;
      final user = client.auth.currentUser;
      final configured = _configuredAdminEmail?.trim().toLowerCase();
      final currentEmail = user?.email?.trim().toLowerCase();
      setState(() {
        _adminEmailMatches =
            configured != null &&
            configured.isNotEmpty &&
            configured == currentEmail;
        _adminRole = user?.appMetadata['role']?.toString().trim().toLowerCase();
        _checkingAdminAccess = false;
        _accessRefreshError = error.toString();
      });
    }
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    if (!_credentialsConfigured) {
      setState(
        () =>
            _error = 'Set ADMIN_EMAIL and ADMIN_PASSWORD in the app .env file.',
      );
      return;
    }
    if (_password.text != _configuredAdminPassword) {
      setState(() => _error = 'Admin password is incorrect.');
      return;
    }
    if (SupabaseAuth.maybeClient == null) {
      setState(() => _error = 'The app is not connected to Supabase.');
      return;
    }
    if (_checkingAdminAccess) {
      setState(
        () => _error = 'Checking the Supabase admin role. Try again shortly.',
      );
      return;
    }
    if (!_isCurrentAdminAccount) {
      setState(
        () => _error =
            'This Supabase session is not recognized as the configured admin account. Refresh access, then sign out and sign back in if needed.',
      );
      return;
    }
    setState(() => _error = null);
    try {
      setState(() => _signedIn = true);
      await _loadDashboard();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadDashboard() async {
    if (!_signedIn || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final client = SupabaseAuth.maybeClient;
      if (client == null) {
        throw Exception('The app is not connected to Supabase.');
      }
      final results = await Future.wait<List<Map<String, dynamic>>>([
        _fetchAllRows(
          (from, to) async => await client
              .from('users')
              .select()
              .order('created_at', ascending: false)
              .order('uid', ascending: true)
              .range(from, to),
        ),
        _fetchAllRows(
          (from, to) async => await client
              .from('videos')
              .select()
              .order('created_at', ascending: false)
              .order('id', ascending: true)
              .range(from, to),
        ),
        _fetchAllRows(
          (from, to) async => await client
              .from('statuses')
              .select()
              .order('created_at', ascending: false)
              .order('id', ascending: true)
              .range(from, to),
        ),
        _fetchAllRows(
          (from, to) async => await client
              .from('comments')
              .select()
              .order('created_at', ascending: false)
              .order('id', ascending: true)
              .range(from, to),
        ),
        _fetchAllRows(
          (from, to) async => await client
              .from('member_earnings')
              .select()
              .order('updated_at', ascending: false)
              .order('id', ascending: true)
              .range(from, to),
        ),
      ]);
      if (!mounted) return;
      final users = results[0];
      final videos = results[1];
      final statuses = results[2];
      final comments = results[3];
      final earnings = results[4];
      final latestEarningsTotal = earnings.fold<double>(
        0,
        (sum, item) => sum + _decimal(item['total_earning']),
      );
      setState(() {
        _users = users;
        _videos = videos;
        _statuses = statuses;
        _comments = comments;
        _earnings = earnings;
        _userCount = users.length;
        _videoCount = videos.length;
        _overview = {
          'totalUsers': _userCount,
          'totalVideos': _videoCount,
          'totalStatuses': statuses.length,
          'totalComments': comments.length,
          'totalEarningRecords': earnings.length,
          'totalEarnings': latestEarningsTotal,
          'latestVideos': videos.take(6).toList(),
        };
      });
    } catch (error) {
      if (!mounted) return;
      final details = error.toString();
      final normalized = details.toLowerCase();
      setState(() {
        _error =
            normalized.contains('permission') ||
                normalized.contains('row-level security') ||
                normalized.contains('42501')
            ? 'Supabase Row Level Security is blocking admin data. Grant the configured admin account read access to users, videos, statuses, comments, and earnings.'
            : details;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<Map<String, dynamic>> _itemList(dynamic items) {
    if (items is! List) return [];
    return items
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  Future<List<Map<String, dynamic>>> _fetchAllRows(
    Future<dynamic> Function(int from, int to) loadPage,
  ) async {
    const pageSize = 500;
    final rows = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      final page = _itemList(await loadPage(offset, offset + pageSize - 1));
      rows.addAll(page);
      if (page.length < pageSize) return rows;
      offset += pageSize;
    }
  }

  void _signOut() {
    setState(() {
      _signedIn = false;
      _overview = null;
      _users = [];
      _videos = [];
      _statuses = [];
      _comments = [];
      _earnings = [];
      _userCount = 0;
      _videoCount = 0;
      _error = null;
      _password.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingAdminAccess) {
      return Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0F172A),
          foregroundColor: Colors.white,
          title: const Text('Admin access'),
        ),
        body: const Center(
          child: CircularProgressIndicator(color: Color(0xFF5CE0B5)),
        ),
      );
    }
    if (!_isCurrentAdminAccount) return _buildAccessDenied();
    return DefaultTabController(
      length: 6,
      child: Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0F172A),
          foregroundColor: Colors.white,
          title: Text(
            'LinkUp Admin',
            style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
          ),
          actions: [
            if (_signedIn) ...[
              IconButton(
                tooltip: 'Refresh data',
                onPressed: _busy ? null : () => _loadDashboard(),
                icon: const Icon(Icons.refresh_rounded),
              ),
              IconButton(
                tooltip: 'Sign out',
                onPressed: _signOut,
                icon: const Icon(Icons.logout_rounded),
              ),
            ],
          ],
          bottom: !_signedIn
              ? null
              : const TabBar(
                  isScrollable: true,
                  tabs: [
                    Tab(icon: Icon(Icons.dashboard_outlined), text: 'Overview'),
                    Tab(
                      icon: Icon(Icons.people_outline_rounded),
                      text: 'Users',
                    ),
                    Tab(
                      icon: Icon(Icons.video_library_outlined),
                      text: 'Videos',
                    ),
                    Tab(
                      icon: Icon(Icons.auto_awesome_outlined),
                      text: 'Statuses',
                    ),
                    Tab(
                      icon: Icon(Icons.chat_bubble_outline_rounded),
                      text: 'Comments',
                    ),
                    Tab(icon: Icon(Icons.payments_outlined), text: 'Earnings'),
                  ],
                ),
        ),
        body: !_signedIn
            ? _buildLogin()
            : _busy && _overview == null
            ? const Center(
                child: CircularProgressIndicator(color: Color(0xFF5CE0B5)),
              )
            : _error != null && _overview == null
            ? _buildError()
            : Stack(
                children: [
                  TabBarView(
                    children: [
                      _buildOverview(),
                      _buildUsers(),
                      _buildVideos(),
                      _buildStatuses(),
                      _buildComments(),
                      _buildEarnings(),
                    ],
                  ),
                  if (_busy)
                    const Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: LinearProgressIndicator(
                        minHeight: 2,
                        color: Color(0xFF5CE0B5),
                        backgroundColor: Colors.white12,
                      ),
                    ),
                  if (_error != null)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 12,
                      child: Material(
                        color: const Color(0xFF7F1D1D),
                        borderRadius: BorderRadius.circular(12),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            _error!,
                            style: const TextStyle(color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  Widget _buildAccessDenied() => Scaffold(
    backgroundColor: const Color(0xFF0F172A),
    appBar: AppBar(
      backgroundColor: const Color(0xFF0F172A),
      foregroundColor: Colors.white,
      title: const Text('Admin access'),
    ),
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.lock_outline_rounded,
              color: Colors.white54,
              size: 46,
            ),
            const SizedBox(height: 14),
            Text(
              _accessDeniedMessage,
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70, height: 1.5),
            ),
            if (_accessRefreshError != null) ...[
              const SizedBox(height: 10),
              Text(
                'Session refresh failed: $_accessRefreshError',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.orangeAccent, height: 1.4),
              ),
            ],
            const SizedBox(height: 18),
            OutlinedButton.icon(
              onPressed: _checkingAdminAccess ? null : _refreshAdminAccess,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Refresh access'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('Go back'),
            ),
          ],
        ),
      ),
    ),
  );

  String get _accessDeniedMessage {
    if (!_adminEmailMatches) {
      return 'The signed-in Supabase user does not match ADMIN_EMAIL in the app .env. Sign in to the matching account, then refresh access.';
    }
    if (_adminRole != 'admin') {
      return 'Supabase shows this account role as "${_adminRole ?? 'missing'}". Set app_metadata.role to "admin" for this user, refresh access, and sign in again if prompted.';
    }
    return 'Admin access could not be verified. Refresh access or sign in again.';
  }

  Widget _buildLogin() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Card(
            color: const Color(0xFF172033),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: const BorderSide(color: Colors.white10),
            ),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(
                    Icons.admin_panel_settings_rounded,
                    color: Color(0xFF8B5CF6),
                    size: 42,
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Administrator sign in',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'The signed-in Supabase admin account is detected automatically. Enter the admin password to continue.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white60, height: 1.4),
                  ),
                  if (!_credentialsConfigured) ...[
                    const SizedBox(height: 14),
                    const Text(
                      'Set ADMIN_EMAIL and ADMIN_PASSWORD in the app .env to enable admin access.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.amberAccent, fontSize: 12),
                    ),
                  ],
                  const SizedBox(height: 22),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    onSubmitted: (_) => _signIn(),
                    style: const TextStyle(color: Colors.white),
                    decoration: _inputDecoration(
                      'Admin password',
                      Icons.lock_outline_rounded,
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.orangeAccent),
                    ),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: _busy || !_credentialsConfigured
                        ? null
                        : _signIn,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF6D28D9),
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(48),
                    ),
                    child: _busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text('Sign in'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(String label, IconData icon) =>
      InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: Colors.white60),
        prefixIcon: Icon(icon, color: Colors.white54),
        filled: true,
        fillColor: const Color(0xFF0F172A),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
      );

  Widget _buildError() => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_off_rounded, color: Colors.white54, size: 42),
          const SizedBox(height: 12),
          Text(
            _error ?? 'Could not load admin data.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _busy ? null : () => _loadDashboard(),
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Try again'),
          ),
        ],
      ),
    ),
  );

  Widget _buildOverview() {
    final data = _overview ?? const <String, dynamic>{};
    final latest = data['latestVideos'] is List
        ? (data['latestVideos'] as List)
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList()
        : <Map<String, dynamic>>[];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Overview',
          style: GoogleFonts.poppins(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _MetricCard(
              title: 'Users',
              value: _number(data['totalUsers']).toString(),
              icon: Icons.people_rounded,
              color: const Color(0xFF3B82F6),
            ),
            _MetricCard(
              title: 'Videos',
              value: _number(data['totalVideos']).toString(),
              icon: Icons.video_library_rounded,
              color: const Color(0xFF8B5CF6),
            ),
            _MetricCard(
              title: 'Statuses',
              value: _number(data['totalStatuses']).toString(),
              icon: Icons.auto_awesome_rounded,
              color: const Color(0xFFF59E0B),
            ),
            _MetricCard(
              title: 'Comments',
              value: _number(data['totalComments']).toString(),
              icon: Icons.chat_bubble_rounded,
              color: const Color(0xFF06B6D4),
            ),
            _MetricCard(
              title: 'Total earnings',
              value: '\$${_decimal(data['totalEarnings']).toStringAsFixed(2)}',
              icon: Icons.payments_rounded,
              color: const Color(0xFF10B981),
            ),
          ],
        ),
        const SizedBox(height: 22),
        const Text(
          'Latest videos',
          style: TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        if (latest.isEmpty)
          const _EmptyPanel(message: 'No videos have been uploaded yet.')
        else
          for (final video in latest) _videoTile(video),
      ],
    );
  }

  Widget _actionsMenu(
    Map<String, String> actions,
    ValueChanged<String> onSelected,
  ) => PopupMenuButton<String>(
    tooltip: 'Admin actions',
    color: const Color(0xFF172033),
    icon: const Icon(Icons.more_vert_rounded, color: Colors.white70),
    onSelected: onSelected,
    itemBuilder: (context) => [
      for (final action in actions.entries)
        PopupMenuItem(
          value: action.key,
          child: Text(
            action.value,
            style: const TextStyle(color: Colors.white),
          ),
        ),
    ],
  );

  Future<Map<String, String>?> _showEditFields(
    String title,
    Map<String, String> initialValues,
  ) => showDialog<Map<String, String>>(
    context: context,
    builder: (_) =>
        _AdminEditFieldsDialog(title: title, initialValues: initialValues),
  );

  Future<bool> _confirmAdminAction({
    required String title,
    required String message,
    String confirmLabel = 'Confirm',
    bool destructive = false,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFF172033),
          title: Text(title, style: const TextStyle(color: Colors.white)),
          content: Text(message, style: const TextStyle(color: Colors.white70)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: destructive
                  ? FilledButton.styleFrom(backgroundColor: Colors.red.shade700)
                  : null,
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(confirmLabel),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _runAdminMutation(Future<void> Function() mutation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    var succeeded = false;
    try {
      await mutation();
      succeeded = true;
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (succeeded && mounted) await _loadDashboard();
  }

  Future<void> _updateAdminRow({
    required String table,
    required String idColumn,
    required Object id,
    required Map<String, dynamic> values,
  }) async {
    final updated = await SupabaseAuth.supabase
        .from(table)
        .update(values)
        .eq(idColumn, id)
        .select();
    if (updated.isEmpty) {
      throw StateError(
        'No $table row was updated. Verify the row ID and the admin UPDATE policy in Supabase.',
      );
    }
  }

  Future<void> _editUser(Map<String, dynamic> user) async {
    final userId = _asString(user['uid']);
    final values = await _showEditFields('Edit user', {
      'name': _asString(user['name']),
      'image': _asString(user['image']),
      'facebook': _asString(user['facebook']),
      'instagram': _asString(user['instagram']),
      'twitter': _asString(user['twitter']),
      'youtube': _asString(user['youtube']),
    });
    if (values == null) return;
    if (values['name']!.isEmpty) {
      setState(() => _error = 'The user name cannot be empty.');
      return;
    }
    await _runAdminMutation(() async {
      await _updateAdminRow(
        table: 'users',
        idColumn: 'uid',
        id: userId,
        values: values,
      );
    });
  }

  Future<void> _toggleUserBan(Map<String, dynamic> user) async {
    final userId = _asString(user['uid']);
    final currentlyBanned = user['is_banned'] == true;
    if (!currentlyBanned &&
        userId == SupabaseAuth.maybeClient?.auth.currentUser?.id) {
      setState(() => _error = 'You cannot ban the active admin account.');
      return;
    }
    final confirmed = await _confirmAdminAction(
      title: currentlyBanned ? 'Unban user?' : 'Ban user?',
      message: currentlyBanned
          ? 'This will allow this account to post videos and statuses again.'
          : 'This account will be blocked from creating videos and statuses.',
      confirmLabel: currentlyBanned ? 'Unban' : 'Ban user',
      destructive: !currentlyBanned,
    );
    if (!confirmed) return;
    await _runAdminMutation(() async {
      await SupabaseAuth.supabase
          .from('users')
          .update({
            'is_banned': !currentlyBanned,
            'ban_reason': currentlyBanned ? null : 'Banned by admin',
            'banned_at': currentlyBanned
                ? null
                : DateTime.now().toIso8601String(),
          })
          .eq('uid', userId);
    });
  }

  Future<void> _deleteUser(Map<String, dynamic> user) async {
    final userId = _asString(user['uid']);
    if (userId == SupabaseAuth.maybeClient?.auth.currentUser?.id) {
      setState(() => _error = 'You cannot delete the active admin account.');
      return;
    }
    final confirmed = await _confirmAdminAction(
      title: 'Delete user and account?',
      message:
          'This permanently removes the user’s LinkUp account, profile, videos, statuses, comments, earnings records, and notification tokens. Cloudinary media files may remain in external storage.',
      confirmLabel: 'Delete account',
      destructive: true,
    );
    if (!confirmed) return;
    await _runAdminMutation(() async {
      await SupabaseAuth.supabase.functions.invoke(
        'admin-delete-user',
        body: {'user_id': userId},
      );
    });
  }

  Future<void> _editVideo(Map<String, dynamic> video) async {
    final initialCreatedAt =
        DateTime.tryParse(_asString(video['created_at']))?.toLocal() ??
        DateTime.now();
    final values = await showDialog<VideoPostEditResult>(
      context: context,
      builder: (_) => VideoPostEditDialog(
        title: _asString(video['artist_song_name']),
        description: _asString(video['description_tags']),
        createdAt: initialCreatedAt,
      ),
    );
    if (values == null || !mounted) return;
    if (values.title.isEmpty) {
      setState(() => _error = 'The video title cannot be empty.');
      return;
    }
    await _runAdminMutation(() async {
      await SupabaseAuth.supabase.rpc(
        'admin_update_video',
        params: {
          'p_video_id': _asString(video['id']),
          'p_title': values.title,
          'p_description': values.description,
          'p_created_at': values.createdAt.toUtc().toIso8601String(),
        },
      );
    });
  }

  Future<void> _deleteVideo(Map<String, dynamic> video) async {
    final confirmed = await _confirmAdminAction(
      title: 'Delete video post?',
      message: 'This removes the video post, comments, and earnings record.',
      confirmLabel: 'Delete post',
      destructive: true,
    );
    if (!confirmed) return;
    await _runAdminMutation(() async {
      await SupabaseAuth.supabase.rpc(
        'admin_delete_video',
        params: {'p_video_id': _asString(video['id'])},
      );
    });
  }

  Future<void> _editStatus(Map<String, dynamic> status) async {
    final values = await _showEditFields('Edit status', {
      'content': _asString(status['content']),
    });
    if (values == null) return;
    await _runAdminMutation(() async {
      await _updateAdminRow(
        table: 'statuses',
        idColumn: 'id',
        id: status['id'],
        values: {'content': values['content']},
      );
    });
  }

  Future<void> _deleteStatus(Map<String, dynamic> status) async {
    final confirmed = await _confirmAdminAction(
      title: 'Delete status?',
      message: 'This permanently removes the status from LinkUp.',
      confirmLabel: 'Delete status',
      destructive: true,
    );
    if (!confirmed) return;
    await _runAdminMutation(() async {
      await SupabaseAuth.supabase.rpc(
        'admin_delete_status',
        params: {'p_status_id': _asString(status['id'])},
      );
    });
  }

  Future<void> _editComment(Map<String, dynamic> comment) async {
    final values = await _showEditFields('Edit comment', {
      'comment_text': _asString(comment['comment_text']),
    });
    if (values == null) return;
    await _runAdminMutation(() async {
      await _updateAdminRow(
        table: 'comments',
        idColumn: 'id',
        id: comment['id'],
        values: {'comment_text': values['comment_text']},
      );
    });
  }

  Future<void> _deleteComment(Map<String, dynamic> comment) async {
    final confirmed = await _confirmAdminAction(
      title: 'Delete comment?',
      message: 'This permanently removes the comment.',
      confirmLabel: 'Delete comment',
      destructive: true,
    );
    if (!confirmed) return;
    await _runAdminMutation(() async {
      await SupabaseAuth.supabase.rpc(
        'admin_delete_comment',
        params: {'p_comment_id': _asString(comment['id'])},
      );
    });
  }

  Widget _buildUsers() => _buildListPage(
    title: 'All users ($_userCount)',
    items: _users,
    emptyMessage: 'No users found.',
    itemBuilder: (user) => ListTile(
      leading: CircleAvatar(
        backgroundColor: const Color(0xFF27364E),
        backgroundImage: _asString(user['image']).isEmpty
            ? null
            : NetworkImage(_asString(user['image'])),
        child: _asString(user['image']).isEmpty
            ? const Icon(Icons.person_outline_rounded, color: Colors.white70)
            : null,
      ),
      title: Text(
        _fallback(user['name'], 'Unnamed user'),
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        '${_asString(user['email'])}\n'
        'ID: ${_asString(user['uid'])}  ·  '
        '${_number(user['followers_count'])} followers'
        '${user['is_banned'] == true ? '  ·  BANNED' : ''}',
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white54, fontSize: 11),
      ),
      onTap: () => _showRecordDetails('User details', user),
      trailing: _actionsMenu(
        {
          'edit': 'Edit user',
          'ban': user['is_banned'] == true ? 'Unban user' : 'Ban user',
          'delete': 'Delete user and data',
        },
        (action) {
          if (action == 'edit') _editUser(user);
          if (action == 'ban') _toggleUserBan(user);
          if (action == 'delete') _deleteUser(user);
        },
      ),
    ),
  );

  Widget _buildVideos() => _buildListPage(
    title: 'All videos ($_videoCount)',
    items: _videos,
    emptyMessage: 'No videos found.',
    itemBuilder: _videoTile,
  );

  Widget _buildStatuses() => _buildListPage(
    title: 'All statuses (${_statuses.length})',
    items: _statuses,
    emptyMessage: 'No statuses found.',
    itemBuilder: (status) {
      final imageUrl = _asString(status['image_url']);
      final content = _asString(status['content']);
      return Card(
        color: const Color(0xFF172033),
        margin: const EdgeInsets.only(bottom: 8),
        child: ListTile(
          leading: imageUrl.isEmpty
              ? const CircleAvatar(
                  backgroundColor: Color(0xFF27364E),
                  child: Icon(
                    Icons.auto_awesome_outlined,
                    color: Colors.white70,
                  ),
                )
              : CircleAvatar(backgroundImage: NetworkImage(imageUrl)),
          title: Text(
            content.isEmpty ? 'Image status' : content,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white),
          ),
          subtitle: Text(
            'By ${_asString(status['user_id'])}  ·  '
            '${_number(status['likes_count'])} likes  ·  '
            '${_asString(status['created_at'])}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          trailing: _actionsMenu(
            {'edit': 'Edit status', 'delete': 'Delete status'},
            (action) {
              if (action == 'edit') _editStatus(status);
              if (action == 'delete') _deleteStatus(status);
            },
          ),
          onTap: () => _showRecordDetails('Status details', status),
        ),
      );
    },
  );

  Widget _buildComments() => _buildListPage(
    title: 'All comments (${_comments.length})',
    items: _comments,
    emptyMessage: 'No comments found.',
    itemBuilder: (comment) => Card(
      color: const Color(0xFF172033),
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: const CircleAvatar(
          backgroundColor: Color(0xFF27364E),
          child: Icon(Icons.chat_bubble_outline_rounded, color: Colors.white70),
        ),
        title: Text(
          _fallback(comment['comment_text'], 'Comment'),
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white),
        ),
        subtitle: Text(
          'By ${_asString(comment['user_id'])}  ·  '
          'Video ${_asString(comment['video_id'])}\n'
          '${_asString(comment['created_at'])}',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white54, fontSize: 11),
        ),
        trailing: _actionsMenu(
          {'edit': 'Edit comment', 'delete': 'Delete comment'},
          (action) {
            if (action == 'edit') _editComment(comment);
            if (action == 'delete') _deleteComment(comment);
          },
        ),
        onTap: () => _showRecordDetails('Comment details', comment),
      ),
    ),
  );

  Widget _videoTile(Map<String, dynamic> video) {
    final thumbnail = _asString(video['thumbnail_url']);
    return Card(
      color: const Color(0xFF172033),
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 54,
            height: 54,
            child: thumbnail.isEmpty
                ? const ColoredBox(
                    color: Color(0xFF27364E),
                    child: Icon(Icons.movie_outlined, color: Colors.white54),
                  )
                : Image.network(
                    thumbnail,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stack) => const ColoredBox(
                      color: Color(0xFF27364E),
                      child: Icon(Icons.movie_outlined, color: Colors.white54),
                    ),
                  ),
          ),
        ),
        title: Text(
          _fallback(video['artist_song_name'], 'Untitled video'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          '${_number(video['likes_count'])} likes · ${_number(video['comments_count'])} comments\nBy ${_asString(video['user_id'])}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white54, fontSize: 11),
        ),
        trailing: _actionsMenu(
          {'edit': 'Edit video', 'delete': 'Delete video'},
          (action) {
            if (action == 'edit') _editVideo(video);
            if (action == 'delete') _deleteVideo(video);
          },
        ),
        onTap: () => _showRecordDetails('Video details', video),
      ),
    );
  }

  Widget _buildEarnings() => _buildListPage(
    title: 'All earning records (${_earnings.length})',
    items: _earnings,
    emptyMessage: 'No earning records found.',
    itemBuilder: (earning) => Card(
      color: const Color(0xFF172033),
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _showRecordDetails('Earning details', earning),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '\$${_decimal(earning['total_earning']).toStringAsFixed(2)} total',
                style: const TextStyle(
                  color: Color(0xFF5CE0B5),
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                'Likes: \$${_decimal(earning['likes_earning']).toStringAsFixed(2)}  ·  Comments: \$${_decimal(earning['comments_earning']).toStringAsFixed(2)}',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const SizedBox(height: 4),
              Text(
                'User ${_asString(earning['user_id'])}  ·  Video ${_asString(earning['video_id'])}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white38, fontSize: 10),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _buildListPage({
    required String title,
    required List<Map<String, dynamic>> items,
    required String emptyMessage,
    required Widget Function(Map<String, dynamic>) itemBuilder,
  }) {
    return _AdminListPage(
      title: title,
      items: items,
      emptyMessage: emptyMessage,
      itemBuilder: itemBuilder,
    );
  }

  String _asString(dynamic value) => value?.toString().trim() ?? '';

  void _showRecordDetails(String title, Map<String, dynamic> record) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF172033),
        title: Text(title, style: const TextStyle(color: Colors.white)),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final entry in record.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.key,
                          style: const TextStyle(
                            color: Color(0xFF5CE0B5),
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          entry.value?.toString() ?? '—',
                          style: const TextStyle(
                            color: Colors.white70,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  String _fallback(dynamic value, String fallback) {
    final string = _asString(value);
    return string.isEmpty ? fallback : string;
  }

  int _number(dynamic value) => int.tryParse(value?.toString() ?? '') ?? 0;

  double _decimal(dynamic value) =>
      double.tryParse(value?.toString() ?? '') ?? 0;
}

class _AdminEditFieldsDialog extends StatefulWidget {
  const _AdminEditFieldsDialog({
    required this.title,
    required this.initialValues,
  });

  final String title;
  final Map<String, String> initialValues;

  @override
  State<_AdminEditFieldsDialog> createState() => _AdminEditFieldsDialogState();
}

class _AdminEditFieldsDialogState extends State<_AdminEditFieldsDialog> {
  late final Map<String, TextEditingController> _controllers;

  @override
  void initState() {
    super.initState();
    _controllers = {
      for (final entry in widget.initialValues.entries)
        entry.key: TextEditingController(text: entry.value),
    };
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: const Color(0xFF172033),
    title: Text(widget.title, style: const TextStyle(color: Colors.white)),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final entry in _controllers.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextField(
                controller: entry.value,
                minLines:
                    entry.key.contains('description') ||
                        entry.key == 'content' ||
                        entry.key == 'comment_text'
                    ? 2
                    : 1,
                maxLines: 5,
                maxLength: entry.key == 'name' ? 80 : 4000,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  labelText: entry.key
                      .replaceAll('_', ' ')
                      .replaceFirstMapped(
                        RegExp(r'^.'),
                        (match) => match.group(0)!.toUpperCase(),
                      ),
                ),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop({
          for (final entry in _controllers.entries)
            entry.key: entry.value.text.trim(),
        }),
        child: const Text('Save'),
      ),
    ],
  );
}

class _AdminListPage extends StatefulWidget {
  const _AdminListPage({
    required this.title,
    required this.items,
    required this.emptyMessage,
    required this.itemBuilder,
  });

  final String title;
  final List<Map<String, dynamic>> items;
  final String emptyMessage;
  final Widget Function(Map<String, dynamic>) itemBuilder;

  @override
  State<_AdminListPage> createState() => _AdminListPageState();
}

class _AdminListPageState extends State<_AdminListPage> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final items = query.isEmpty
        ? widget.items
        : widget.items
              .where(
                (item) => item.values.any(
                  (value) => value.toString().toLowerCase().contains(query),
                ),
              )
              .toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.title,
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              hintText: 'Search all records',
              hintStyle: const TextStyle(color: Colors.white38),
              prefixIcon: const Icon(
                Icons.search_rounded,
                color: Colors.white54,
              ),
              filled: true,
              fillColor: const Color(0xFF172033),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: items.isEmpty
                ? _EmptyPanel(
                    message: query.isEmpty
                        ? widget.emptyMessage
                        : 'No matching records.',
                  )
                : ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (context, index) =>
                        widget.itemBuilder(items[index]),
                  ),
          ),
        ],
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
  });

  final String title;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: (MediaQuery.sizeOf(context).width - 42) / 2,
      child: Card(
        color: const Color(0xFF172033),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: color),
              const SizedBox(height: 10),
              Text(
                value,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                title,
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyPanel extends StatelessWidget {
  const _EmptyPanel({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 30),
    child: Center(
      child: Text(message, style: const TextStyle(color: Colors.white54)),
    ),
  );
}
