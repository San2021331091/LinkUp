import 'package:vibely/screens/support_inbox_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/services/notification_service.dart';

const _pageColor = Color(0xFF0B1120);
const _cardColor = Color(0xFF17203D);
const _accentColor = Color(0xFF6D5DF6);
const _mutedText = Color(0xFFA9B4D8);

class CreatorDashboardScreen extends StatefulWidget {
  const CreatorDashboardScreen({super.key});

  @override
  State<CreatorDashboardScreen> createState() => _CreatorDashboardScreenState();
}

class _CreatorDashboardScreenState extends State<CreatorDashboardScreen> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _videos = [];
  int _views = 0;
  int _likes = 0;
  int _comments = 0;
  double _earnings = 0;
  double _watchMinutes = 0;
  double _availableEarning = 0;
  bool _payoutEligible = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final client = SupabaseAuth.supabase;
      final userId = client.auth.currentUser!.id;
      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        _fetchAllCreatorVideos(userId),
        _fetchAllCreatorVideoEarnings(userId),
        client.rpc('get_my_wallet'),
      ]);
      final videos = (results[0] as List)
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList();
      final earnings = (results[1] as List)
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList();
      final earningsByVideoId = <String, Map<String, dynamic>>{
        for (final earning in earnings)
          if (earning['video_id'] != null)
            earning['video_id'].toString(): earning,
      };
      for (final video in videos) {
        final videoId = video['id']?.toString() ?? '';
        final earning = earningsByVideoId[videoId];
        // Realistic rate (2026-12-25): like = Tk 0.02, comments do
        // not earn. Watch time earns Tk 20 per 1,000 minutes and is
        // added at account level below, not per video.
        final likesEarning = _asInt(video['likes_count']) * 0.02;
        const commentsEarning = 0.0;
        video['likes_earning'] = likesEarning;
        video['comments_earning'] = commentsEarning;
        video['total_earning'] = likesEarning + commentsEarning;
      }
      videos.sort(
        (a, b) => _asInt(b['views_count']).compareTo(_asInt(a['views_count'])),
      );
      final walletRows = results[2] as List;
      final wallet = walletRows.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(walletRows.first as Map);
      // Watch-time + likes earnings (supabase/creator_earnings.sql).
      Map<String, dynamic> creatorEarning = {};
      try {
        final rows = await client.rpc('get_my_creator_earnings');
        if (rows is List && rows.isNotEmpty) {
          creatorEarning = Map<String, dynamic>.from(rows.first as Map);
        }
      } catch (error) {
        debugPrint('Creator earnings RPC unavailable: $error');
      }

      if (!mounted) return;
      setState(() {
        _videos = videos;
        _views = videos.fold(0, (sum, row) => sum + _asInt(row['views_count']));
        _likes = videos.fold(0, (sum, row) => sum + _asInt(row['likes_count']));
        _comments = videos.fold(
          0,
          (sum, row) => sum + _asInt(row['comments_count']),
        );
        _watchMinutes = _asDouble(creatorEarning['watch_minutes']);
        _availableEarning = _asDouble(creatorEarning['available_earning']);
        _payoutEligible = creatorEarning['eligible'] == true;
        _earnings = creatorEarning.isEmpty
            ? _asDouble(wallet['video_earning'])
            : _asDouble(creatorEarning['total_earning']);
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Future<List<Map<String, dynamic>>> _fetchAllCreatorVideos(
    String userId,
  ) async {
    final client = SupabaseAuth.supabase;
    const pageSize = 500;
    final rows = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      final page = await client
          .from('videos')
          .select(
            'id, artist_song_name, thumbnail_url, views_count, likes_count, comments_count, created_at',
          )
          .eq('user_id', userId)
          .order('created_at', ascending: false)
          .order('id', ascending: true)
          .range(offset, offset + pageSize - 1);
      final pageRows = (page as List)
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList();
      rows.addAll(pageRows);
      if (pageRows.length < pageSize) return rows;
      offset += pageSize;
    }
  }

  Future<List<Map<String, dynamic>>> _fetchAllCreatorVideoEarnings(
    String userId,
  ) async {
    final client = SupabaseAuth.supabase;
    const pageSize = 500;
    final rows = <Map<String, dynamic>>[];
    var offset = 0;
    try {
      while (true) {
        final page = await client
            .from('member_earnings')
            .select('video_id, likes_earning, comments_earning, total_earning')
            .eq('user_id', userId)
            .order('video_id', ascending: true)
            .range(offset, offset + pageSize - 1);
        final pageRows = (page as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
        rows.addAll(pageRows);
        if (pageRows.length < pageSize) return rows;
        offset += pageSize;
      }
    } catch (error) {
      debugPrint('Creator per-video earnings unavailable: $error');
      return rows;
    }
  }

  @override
  Widget build(BuildContext context) {
    return _CreatorPage(
      title: 'Creator Studio',
      onRefresh: _load,
      child: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : _error != null
          ? _LoadError(message: _error!, onRetry: _load)
          : CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final columns = constraints.maxWidth < 390 ? 1 : 3;
                          final width =
                              (constraints.maxWidth - (columns - 1) * 10) /
                              columns;
                          return Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              _MetricTile(
                                width: width,
                                icon: Icons.visibility_rounded,
                                color: const Color(0xFF7A4DFA),
                                value: _formatCount(_views),
                                label: 'Total views',
                              ),
                              _MetricTile(
                                width: width,
                                icon: Icons.favorite_rounded,
                                color: const Color(0xFFF0447B),
                                value: _formatCount(_likes),
                                label: 'Total likes',
                              ),
                              _MetricTile(
                                width: width,
                                icon: Icons.monetization_on_rounded,
                                color: const Color(0xFF18B887),
                                value: _money(_earnings),
                                label: 'Total earnings',
                              ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 16),
                      _Panel(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Your performance', style: _sectionStyle),
                            const SizedBox(height: 8),
                            _DataRow(
                              icon: Icons.video_library_outlined,
                              label: 'Videos posted',
                              value: '${_videos.length}',
                            ),
                            _DataRow(
                              icon: Icons.visibility_outlined,
                              label: 'Total views',
                              value: _formatCount(_views),
                            ),
                            _DataRow(
                              icon: Icons.favorite_border_rounded,
                              label: 'Total likes',
                              value: _formatCount(_likes),
                            ),
                            _DataRow(
                              icon: Icons.chat_bubble_outline_rounded,
                              label: 'Total comments',
                              value: _formatCount(_comments),
                            ),
                            _DataRow(
                              icon: Icons.schedule_rounded,
                              label: 'Watch time on your videos',
                              value: '${_watchMinutes.toStringAsFixed(1)} min',
                            ),
                            _DataRow(
                              icon: Icons.account_balance_wallet_outlined,
                              label: 'Total earnings',
                              value: _money(_earnings),
                            ),
                            _DataRow(
                              icon: Icons.payments_outlined,
                              label: _payoutEligible
                                  ? 'Available to apply (eligible)'
                                  : 'Available (apply at Tk 100)',
                              value: _money(_availableEarning),
                              last: true,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'How earnings work: 1,000 watch-minutes = Tk 20, '
                              'each like = Tk 0.02. At Tk 100 you can apply '
                              'from My Wallet with your bKash or Nagad number; '
                              'the application goes directly to the admin.',
                              style: GoogleFonts.poppins(
                                color: _mutedText,
                                fontSize: 11,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Text('All videos', style: _sectionStyle),
                          const Spacer(),
                          Text('${_videos.length} total', style: _linkStyle),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (_videos.isEmpty)
                        const _EmptyState(
                          icon: Icons.movie_outlined,
                          title: 'No videos yet',
                          message: 'Your video performance will show up here.',
                        ),
                    ]),
                  ),
                ),
                if (_videos.isNotEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) =>
                            _VideoPerformanceCard(video: _videos[index]),
                        childCount: _videos.length,
                      ),
                    ),
                  ),
                if (_videos.isEmpty)
                  const SliverToBoxAdapter(child: SizedBox(height: 28)),
              ],
            ),
    );
  }
}

class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> {
  bool _loading = true;
  String? _error;
  double _balance = 0;
  double _reserved = 0;
  double _creatorWatchMinutes = 0;
  int _creatorLikes = 0;
  double _creatorAvailable = 0;
  bool _creatorEligible = false;
  List<Map<String, dynamic>> _transactions = [];
  List<Map<String, dynamic>> _withdrawals = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final client = SupabaseAuth.supabase;
      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        client.rpc('get_my_wallet'),
        client
            .from('wallet_transactions')
            .select('amount, description, transaction_type, created_at')
            .order('created_at', ascending: false)
            .limit(12),
        client
            .from('withdrawal_requests')
            .select('amount, method, status, created_at')
            .order('created_at', ascending: false)
            .limit(12),
      ]);
      final summaryRows = results[0] as List;
      final summary = summaryRows.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(summaryRows.first as Map);
      Map<String, dynamic> creatorEarning = {};
      try {
        final rows = await client.rpc('get_my_creator_earnings');
        if (rows is List && rows.isNotEmpty) {
          creatorEarning = Map<String, dynamic>.from(rows.first as Map);
        }
      } catch (error) {
        debugPrint('Creator earnings RPC unavailable: $error');
      }
      if (!mounted) return;
      setState(() {
        _reserved = _asDouble(summary['reserved_withdrawals']);
        _balance = _asDouble(summary['available_balance']);
        _creatorWatchMinutes = _asDouble(creatorEarning['watch_minutes']);
        _creatorLikes = _asInt(creatorEarning['total_likes']);
        _creatorAvailable = _asDouble(creatorEarning['available_earning']);
        _creatorEligible = creatorEarning['eligible'] == true;
        _transactions = (results[1] as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
        _withdrawals = (results[2] as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _applyForPayout() async {
    final accountController = TextEditingController();
    var method = 'bKash';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF202957),
          title: const Text('Apply for payout'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Available: ${_money(_creatorAvailable)}\n'
                'Watch time: ${_creatorWatchMinutes.toStringAsFixed(1)} min · '
                'Likes: $_creatorLikes\n'
                'Your application goes directly to the admin.',
                style: const TextStyle(color: Colors.white70, height: 1.45),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                children: ['bKash', 'Nagad'].map((option) {
                  return ChoiceChip(
                    label: Text(option),
                    selected: method == option,
                    onSelected: (_) => setDialogState(() => method = option),
                    selectedColor: _accentColor,
                    backgroundColor: _cardColor,
                    labelStyle: const TextStyle(color: Colors.white),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: accountController,
                keyboardType: TextInputType.phone,
                maxLength: 11,
                decoration: InputDecoration(
                  labelText: '$method number',
                  hintText: '01XXXXXXXXX',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
    final account = accountController.text.trim();
    accountController.dispose();
    if (confirmed != true) return;
    try {
      await SupabaseAuth.supabase.rpc(
        'apply_for_payout',
        params: {'p_method': method, 'p_account_number': account},
      );
      Get.snackbar(
        'Application sent',
        'Your payout application went directly to the admin.',
        snackPosition: SnackPosition.BOTTOM,
      );
      await _load();
    } catch (error) {
      Get.snackbar(
        'Could not apply',
        error.toString(),
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return _CreatorPage(
      title: 'My Wallet',
      onRefresh: _load,
      child: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : _error != null
          ? _LoadError(message: _error!, onRetry: _load)
          : ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 30),
              children: [
                _BalanceCard(balance: _balance),
                const SizedBox(height: 12),
                _Panel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Creator earnings', style: _sectionStyle),
                      const SizedBox(height: 6),
                      Text(
                        '${_creatorWatchMinutes.toStringAsFixed(1)} watch-minutes · '
                        '$_creatorLikes likes\n'
                        '1,000 watch-minutes = Tk 20 · each like = Tk 0.02\n'
                        'Available: ${_money(_creatorAvailable)} of Tk 100',
                        style: GoogleFonts.poppins(
                          color: _mutedText,
                          fontSize: 12,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: (_creatorAvailable / 100).clamp(0, 1),
                          minHeight: 9,
                          backgroundColor: Colors.white12,
                          color: const Color(0xFF34D399),
                        ),
                      ),
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 52,
                        child: FilledButton.icon(
                          onPressed: _creatorEligible ? _applyForPayout : null,
                          style: FilledButton.styleFrom(
                            backgroundColor: _accentColor,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          icon: const Icon(Icons.send_rounded),
                          label: Text(
                            _creatorEligible
                                ? 'Apply with bKash / Nagad'
                                : 'Apply at Tk 100',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 54,
                  child: OutlinedButton.icon(
                    onPressed: _balance >= 100
                        ? () => Get.to(
                            () => WithdrawScreen(balance: _balance),
                          )?.then((_) => _load())
                        : null,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(
                        color: Colors.white.withValues(alpha: 0.2),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    icon: const Icon(Icons.south_west_rounded),
                    label: Text(
                      _balance >= 100
                          ? 'Withdraw'
                          : 'Withdraw (minimum Tk 100)',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final narrow = constraints.maxWidth < 360;
                    final watchCard = _EarningCard(
                      amount: _creatorWatchMinutes / 1000 * 20,
                      label: 'Watch-time earning',
                      detail:
                          '${_creatorWatchMinutes.toStringAsFixed(1)} min · Tk 20 / 1,000 min',
                      icon: Icons.schedule_rounded,
                    );
                    final likesCard = _EarningCard(
                      amount: _creatorLikes * 0.02,
                      label: 'Likes earning',
                      detail: '$_creatorLikes likes · Tk 0.02 each',
                      icon: Icons.favorite_rounded,
                    );
                    return narrow
                        ? Column(
                            children: [
                              watchCard,
                              const SizedBox(height: 10),
                              likesCard,
                            ],
                          )
                        : Row(
                            children: [
                              Expanded(child: watchCard),
                              const SizedBox(width: 10),
                              Expanded(child: likesCard),
                            ],
                          );
                  },
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Text('Earning history', style: _sectionStyle),
                    const Spacer(),
                    Text('Latest activity', style: _linkStyle),
                  ],
                ),
                const SizedBox(height: 8),
                if (_transactions.isEmpty && _withdrawals.isEmpty)
                  const _EmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: 'No earnings yet',
                    message: 'Creator earnings and payouts will appear here.',
                  )
                else ...[
                  ..._transactions.map(
                    (row) => _HistoryCard(
                      title:
                          row['description']?.toString() ?? 'Creator earning',
                      subtitle: _formatDate(row['created_at']),
                      amount: _money(_asDouble(row['amount'])),
                      icon: Icons.payments_outlined,
                    ),
                  ),
                  ..._withdrawals.map(
                    (row) => _HistoryCard(
                      title: 'Withdrawal · ${row['method'] ?? ''}',
                      subtitle:
                          '${row['status'] ?? 'pending'} · ${_formatDate(row['created_at'])}',
                      amount: '−${_money(_asDouble(row['amount']))}',
                      icon: Icons.south_west_rounded,
                    ),
                  ),
                ],
                if (_reserved > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    '${_money(_reserved)} is reserved for pending or paid withdrawals.',
                    style: GoogleFonts.poppins(color: _mutedText, fontSize: 11),
                  ),
                ],
              ],
            ),
    );
  }
}

class WithdrawScreen extends StatefulWidget {
  const WithdrawScreen({super.key, required this.balance});

  final double balance;

  @override
  State<WithdrawScreen> createState() => _WithdrawScreenState();
}

class _WithdrawScreenState extends State<WithdrawScreen> {
  final _formKey = GlobalKey<FormState>();
  final _accountController = TextEditingController();
  final _amountController = TextEditingController();
  String _method = 'bKash';
  bool _submitting = false;

  @override
  void dispose() {
    _accountController.dispose();
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final amount = double.parse(_amountController.text.trim());
    setState(() => _submitting = true);
    try {
      await SupabaseAuth.supabase.rpc(
        'request_my_withdrawal',
        params: {
          'p_amount': amount,
          'p_method': _method,
          'p_payout_account': _accountController.text.trim(),
        },
      );
      Get.snackbar(
        'Request submitted',
        'Your withdrawal request is ready for review.',
      );
      Get.back(result: true);
    } catch (error) {
      Get.snackbar(
        'Could not submit request',
        'Please check your connection and try again.',
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _CreatorPage(
      title: 'Withdraw',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 28),
        children: [
          _BalanceCard(balance: widget.balance),
          const SizedBox(height: 22),
          Text('Select method', style: _sectionStyle),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: ['bKash', 'Nagad', 'Bank'].map((method) {
              final selected = method == _method;
              return ChoiceChip(
                label: Text(method),
                selected: selected,
                onSelected: (_) => setState(() => _method = method),
                selectedColor: _accentColor,
                backgroundColor: _cardColor,
                labelStyle: const TextStyle(color: Colors.white),
                side: BorderSide(
                  color: selected ? _accentColor : Colors.white24,
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 22),
          Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _accountController,
                  decoration: InputDecoration(
                    labelText: _method == 'Bank'
                        ? 'Account details'
                        : '$_method number',
                    hintText: _method == 'Bank'
                        ? 'Name · bank · account number'
                        : '01XXXXXXXXX',
                    prefixIcon: const Icon(Icons.account_balance_outlined),
                  ),
                  validator: (value) => (value?.trim().length ?? 0) < 5
                      ? 'Enter your payout details.'
                      : null,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _amountController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Amount (৳)',
                    hintText: 'Minimum Tk 100',
                    prefixIcon: Icon(Icons.payments_outlined),
                  ),
                  validator: (value) {
                    final amount = double.tryParse(value?.trim() ?? '');
                    if (amount == null || amount < 100) {
                      return 'Minimum withdrawal is Tk 100.';
                    }
                    if (amount > widget.balance) {
                      return 'Amount is greater than your available balance.';
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Requests are reviewed before payout. Pending requests are reserved from your available balance.',
            style: GoogleFonts.poppins(
              color: _mutedText,
              fontSize: 12,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 22),
          SizedBox(
            height: 54,
            child: FilledButton(
              onPressed: _submitting ? null : _submit,
              style: FilledButton.styleFrom(backgroundColor: _accentColor),
              child: _submitting
                  ? const SizedBox(
                      height: 21,
                      width: 21,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text(
                      'Submit request',
                      style: TextStyle(color: Colors.white),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class AccountInformationScreen extends StatefulWidget {
  const AccountInformationScreen({super.key});

  @override
  State<AccountInformationScreen> createState() =>
      _AccountInformationScreenState();
}

class _AccountInformationScreenState extends State<AccountInformationScreen> {
  static const _deviceInfoChannel = MethodChannel('linkup/device_info');

  Map<String, dynamic>? _profile;
  String _deviceBrand = 'Loading…';
  String _deviceModel = 'Loading…';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
    _loadDeviceInfo();
  }

  Future<void> _loadDeviceInfo() async {
    try {
      final info = await _deviceInfoChannel.invokeMapMethod<String, dynamic>(
        'getDeviceInfo',
      );
      if (!mounted) return;
      setState(() {
        _deviceBrand = info?['brand']?.toString().trim().isNotEmpty == true
            ? info!['brand'].toString()
            : 'Unavailable';
        _deviceModel = info?['model']?.toString().trim().isNotEmpty == true
            ? info!['model'].toString()
            : 'Unavailable';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _deviceBrand = 'Unavailable';
        _deviceModel = 'Unavailable';
      });
    }
  }

  Future<void> _load() async {
    try {
      final user = SupabaseAuth.supabase.auth.currentUser!;
      final row = await SupabaseAuth.supabase
          .from('users')
          .select('name, email')
          .eq('uid', user.id)
          .maybeSingle();
      if (mounted) {
        setState(() {
          _profile = row;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = SupabaseAuth.supabase.auth.currentUser!;
    final provider = user.appMetadata['provider']?.toString() ?? 'email';
    final providerName = provider.isEmpty
        ? 'Email'
        : '${provider[0].toUpperCase()}${provider.substring(1)}';
    return _CreatorPage(
      title: 'Account Information',
      child: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : LayoutBuilder(
              builder: (context, constraints) {
                final horizontalPadding = constraints.maxWidth >= 600
                    ? 28.0
                    : 18.0;
                final cardSpacing = constraints.maxWidth >= 600 ? 16.0 : 12.0;
                final items =
                    <
                      ({
                        IconData icon,
                        String label,
                        String value,
                        bool copyable,
                      })
                    >[
                      (
                        icon: Icons.person_outline_rounded,
                        label: 'Name',
                        value: _profile?['name']?.toString() ?? 'LinkUp user',
                        copyable: false,
                      ),
                      (
                        icon: Icons.mail_outline_rounded,
                        label: 'Email',
                        value: user.email ?? 'Not available',
                        copyable: false,
                      ),
                      (
                        icon: Icons.badge_outlined,
                        label: 'User ID',
                        value: user.id,
                        copyable: true,
                      ),
                      (
                        icon: Icons.calendar_month_outlined,
                        label: 'Member since',
                        value: _formatDate(user.createdAt),
                        copyable: false,
                      ),
                      (
                        icon: Icons.verified_user_outlined,
                        label: 'Sign-in method',
                        value: providerName,
                        copyable: false,
                      ),
                      (
                        icon: Icons.phone_android_rounded,
                        label: 'Device brand',
                        value: _deviceBrand,
                        copyable: false,
                      ),
                      (
                        icon: Icons.smartphone_rounded,
                        label: 'Device model',
                        value: _deviceModel,
                        copyable: false,
                      ),
                    ];
                return ListView.separated(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    22,
                    horizontalPadding,
                    32,
                  ),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => SizedBox(height: cardSpacing),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    return _AccountInfoCard(
                      icon: item.icon,
                      label: item.label,
                      value: item.value,
                      copyable: item.copyable,
                    );
                  },
                );
              },
            ),
    );
  }
}

class NotificationSettingsScreen extends StatefulWidget {
  const NotificationSettingsScreen({super.key});

  @override
  State<NotificationSettingsScreen> createState() =>
      _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState
    extends State<NotificationSettingsScreen> {
  bool _push = true;
  bool _likes = true;
  bool _comments = true;
  bool _followers = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _push = prefs.getBool('push_notifications_enabled') ?? true;
      _likes = prefs.getBool('notify_likes') ?? true;
      _comments = prefs.getBool('notify_comments') ?? true;
      _followers = prefs.getBool('notify_followers') ?? true;
    });
  }

  Future<void> _setPreference(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, value);
  }

  Future<void> _setPush(bool value) async {
    final previous = _push;
    setState(() => _push = value);
    try {
      await NotificationService.setNotificationsEnabled(value);
    } catch (error) {
      if (mounted) setState(() => _push = previous);
      Get.snackbar(
        'Could not update notifications',
        'Please try again in a moment.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return _CreatorPage(
      title: 'Notification Settings',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
        children: [
          _PreferenceRow(
            title: 'Push notifications',
            subtitle: 'Allow LinkUp to send notifications',
            value: _push,
            onChanged: _setPush,
          ),
          _PreferenceRow(
            title: 'Likes',
            subtitle: 'When someone likes your video',
            value: _likes,
            enabled: _push,
            onChanged: (value) {
              setState(() => _likes = value);
              _setPreference('notify_likes', value);
            },
          ),
          _PreferenceRow(
            title: 'Comments',
            subtitle: 'When someone comments on your video',
            value: _comments,
            enabled: _push,
            onChanged: (value) {
              setState(() => _comments = value);
              _setPreference('notify_comments', value);
            },
          ),
          _PreferenceRow(
            title: 'New followers',
            subtitle: 'When someone follows you',
            value: _followers,
            enabled: _push,
            onChanged: (value) {
              setState(() => _followers = value);
              _setPreference('notify_followers', value);
            },
          ),
          const SizedBox(height: 8),
          Text(
            'Category preferences are saved on this device. LinkUp currently sends new-reel push notifications.',
            style: GoogleFonts.poppins(
              color: _mutedText,
              fontSize: 11,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class HelpSupportScreen extends StatefulWidget {
  const HelpSupportScreen({super.key});

  @override
  State<HelpSupportScreen> createState() => _HelpSupportScreenState();
}

class _HelpSupportScreenState extends State<HelpSupportScreen> {
  bool _loading = true;
  String? _ticketError;
  List<Map<String, dynamic>> _tickets = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await SupabaseAuth.supabase
          .from('support_tickets')
          .select('id, subject, status, created_at')
          .eq('user_id', SupabaseAuth.currentUserId)
          .order('created_at', ascending: false)
          .limit(100);
      if (mounted) {
        setState(() {
          _tickets = (rows as List)
              .map((row) => Map<String, dynamic>.from(row as Map))
              .toList();
          _loading = false;
          _ticketError = null;
        });
      }
    } catch (error) {
      debugPrint('Could not load support tickets: $error');
      if (mounted) {
        setState(() {
          _loading = false;
          _ticketError = 'Could not load support tickets.';
        });
      }
    }
  }

  Future<void> _newTicket() async {
    final subjectController = TextEditingController();
    final messageController = TextEditingController();
    final formKey = GlobalKey<FormState>();
    final details = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF202957),
        title: const Text('Open a ticket'),
        content: Form(
          key: formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: subjectController,
                  maxLength: 120,
                  decoration: const InputDecoration(labelText: 'Subject'),
                  validator: (value) => (value?.trim().length ?? 0) < 3
                      ? 'Add a short subject.'
                      : null,
                ),
                TextFormField(
                  controller: messageController,
                  minLines: 3,
                  maxLines: 6,
                  maxLength: 4000,
                  decoration: const InputDecoration(
                    labelText: 'How can we help?',
                  ),
                  validator: (value) => (value?.trim().length ?? 0) < 10
                      ? 'Please add a little more detail.'
                      : null,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (!formKey.currentState!.validate()) return;
              Navigator.of(dialogContext).pop({
                'subject': subjectController.text.trim(),
                'message': messageController.text.trim(),
              });
            },
            child: const Text('Submit'),
          ),
        ],
      ),
    );
    subjectController.dispose();
    messageController.dispose();
    if (details == null) return;

    try {
      await SupabaseAuth.supabase.from('support_tickets').insert({
        'user_id': SupabaseAuth.currentUserId,
        'subject': details['subject'],
        'message': details['message'],
        'status': 'open',
      });
      Get.snackbar(
        'Ticket submitted',
        'Your support request has been received.',
      );
      await _load();
    } catch (error) {
      Get.snackbar(
        'Could not submit ticket',
        'Please check your connection and try again.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return _CreatorPage(
      title: 'Help & Support',
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newTicket,
        backgroundColor: _accentColor,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_rounded),
        label: const Text('New ticket'),
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(18, 24, 18, 100),
        children: [
          const SizedBox(height: 30),
          const Center(
            child: CircleAvatar(
              radius: 72,
              backgroundColor: Color(0xFFF5D6EB),
              child: Icon(
                Icons.support_agent_rounded,
                color: Color(0xFFE05CA6),
                size: 76,
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text('Need help?', textAlign: TextAlign.center, style: _titleStyle),
          const SizedBox(height: 6),
          Text(
            'Open a ticket and our team can follow up right here.',
            textAlign: TextAlign.center,
            style: GoogleFonts.poppins(color: Colors.white70, fontSize: 14),
          ),
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: _newTicket,
            style: FilledButton.styleFrom(
              backgroundColor: _accentColor,
              padding: const EdgeInsets.symmetric(vertical: 15),
            ),
            icon: const Icon(Icons.add_comment_outlined),
            label: const Text('Open a ticket'),
          ),
          const SizedBox(height: 26),
          Text('Your tickets', style: _sectionStyle),
          const SizedBox(height: 8),
          if (_loading)
            const Center(child: CircularProgressIndicator())
          else if (_ticketError != null)
            TextButton(
              onPressed: _load,
              child: Text('$_ticketError Tap to retry.'),
            )
          else if (_tickets.isEmpty)
            const _EmptyState(
              icon: Icons.inbox_outlined,
              title: 'No tickets yet',
              message: 'Your support requests will appear here.',
            )
          else
            ..._tickets.map(
              (ticket) => ListTile(
                onTap: () async {
                  await Get.to(
                    () =>
                        SupportThreadScreen(ticketId: ticket['id'].toString()),
                  );
                  if (mounted) await _load();
                },
                leading: const Icon(Icons.support_agent_outlined),
                trailing: const Icon(Icons.chevron_right),
                title: Text(ticket['subject']?.toString() ?? 'Support ticket'),
                subtitle: Text(
                  '${ticket['status'] ?? 'open'} ? ${_formatDate(ticket['created_at'])}',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CreatorPage extends StatelessWidget {
  const _CreatorPage({
    required this.title,
    required this.child,
    this.onRefresh,
    this.floatingActionButton,
  });

  final String title;
  final Widget child;
  final Future<void> Function()? onRefresh;
  final Widget? floatingActionButton;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _pageColor,
      appBar: AppBar(
        backgroundColor: _pageColor,
        centerTitle: true,
        foregroundColor: Colors.white,
        title: Text(
          title,
          style: GoogleFonts.poppins(fontWeight: FontWeight.w700, fontSize: 18),
        ),
        actions: onRefresh == null
            ? null
            : [
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
      ),
      floatingActionButton: floatingActionButton,
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0B1120), Color(0xFF141B3D), Color(0xFF1E1B4B)],
          ),
        ),
        child: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: onRefresh == null
                  ? child
                  : RefreshIndicator(
                      onRefresh: onRefresh!,
                      color: const Color(0xFF60A5FA),
                      child: child,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BalanceCard extends StatelessWidget {
  const _BalanceCard({required this.balance});
  final double balance;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF2563EB), Color(0xFF6D5DF6), Color(0xFF9333EA)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              right: -34,
              top: -44,
              child: Container(
                width: 150,
                height: 150,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
              ),
            ),
            Positioned(
              right: 42,
              bottom: -58,
              child: Container(
                width: 120,
                height: 120,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.account_balance_wallet_rounded,
                          color: Colors.white,
                          size: 21,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Available balance',
                        style: GoogleFonts.poppins(
                          color: Colors.white70,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _money(balance),
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 36,
                        fontWeight: FontWeight.w800,
                        height: 1.05,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'Creator earnings · payout via bKash / Nagad',
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EarningCard extends StatelessWidget {
  const _EarningCard({
    required this.amount,
    required this.label,
    required this.detail,
    required this.icon,
  });

  final double amount;
  final String label;
  final String detail;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: Colors.white, size: 20),
          ),
          const SizedBox(height: 12),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(_money(amount), style: _valueStyle),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _sectionStyle,
          ),
          Text(
            detail,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.poppins(color: _mutedText, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.width,
    required this.icon,
    required this.color,
    required this.value,
    required this.label,
  });

  final double width;
  final IconData icon;
  final Color color;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: _Panel(
        child: Column(
          children: [
            Container(
              height: 40,
              width: 40,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [color, color.withValues(alpha: 0.65)],
                ),
                borderRadius: BorderRadius.circular(13),
                boxShadow: [
                  BoxShadow(
                    color: color.withValues(alpha: 0.4),
                    blurRadius: 12,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              child: Icon(icon, color: Colors.white, size: 21),
            ),
            const SizedBox(height: 10),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(value, style: _valueStyle),
            ),
            Text(
              label,
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(color: Colors.white70, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.09),
            Colors.white.withValues(alpha: 0.045),
          ],
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.22),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: child,
    );
  }
}

class _DataRow extends StatelessWidget {
  const _DataRow({
    required this.icon,
    required this.label,
    required this.value,
    this.last = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool last;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 13),
      decoration: last
          ? null
          : BoxDecoration(
              border: Border(
                bottom: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
              ),
            ),
      child: Row(
        children: [
          Icon(icon, color: Colors.white, size: 20),
          const SizedBox(width: 12),
          Expanded(child: Text(label, style: _bodyStyle)),
          Text(value, style: _bodyStyle.copyWith(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

class _VideoPerformanceCard extends StatelessWidget {
  const _VideoPerformanceCard({required this.video});
  final Map<String, dynamic> video;

  @override
  Widget build(BuildContext context) {
    final thumbnail = video['thumbnail_url']?.toString() ?? '';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.055),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  height: 58,
                  width: 58,
                  child: thumbnail.isEmpty
                      ? const ColoredBox(color: _accentColor)
                      : Image.network(
                          thumbnail,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) =>
                              const ColoredBox(color: _accentColor),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      video['artist_song_name']?.toString() ?? 'Untitled video',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _bodyStyle.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _formatDate(video['created_at']),
                      style: GoogleFonts.poppins(
                        color: _mutedText,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    'Earnings',
                    style: GoogleFonts.poppins(color: _mutedText, fontSize: 10),
                  ),
                  Text(
                    _money(_asDouble(video['total_earning'])),
                    style: _bodyStyle.copyWith(
                      color: const Color(0xFF5CE0B5),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _VideoStat(
                  label: 'Views',
                  value: _formatCount(_asInt(video['views_count'])),
                  icon: Icons.visibility_outlined,
                ),
              ),
              Expanded(
                child: _VideoStat(
                  label: 'Likes',
                  value: _formatCount(_asInt(video['likes_count'])),
                  icon: Icons.favorite_border_rounded,
                ),
              ),
              Expanded(
                child: _VideoStat(
                  label: 'Comments',
                  value: _formatCount(_asInt(video['comments_count'])),
                  icon: Icons.chat_bubble_outline_rounded,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Likes ${_money(_asDouble(video['likes_earning']))}  ·  Comments ${_money(_asDouble(video['comments_earning']))}',
            style: GoogleFonts.poppins(color: _mutedText, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _VideoStat extends StatelessWidget {
  const _VideoStat({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, color: Colors.white70, size: 15),
        const SizedBox(width: 5),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(value, style: _bodyStyle.copyWith(fontSize: 12)),
            Text(
              label,
              style: GoogleFonts.poppins(color: _mutedText, fontSize: 9),
            ),
          ],
        ),
      ],
    );
  }
}

class _AccountInfoCard extends StatelessWidget {
  const _AccountInfoCard({
    required this.icon,
    required this.label,
    required this.value,
    this.copyable = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool copyable;

  @override
  Widget build(BuildContext context) {
    return _Panel(
      child: Row(
        children: [
          Icon(icon, color: Colors.white, size: 22),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: GoogleFonts.poppins(color: _mutedText, fontSize: 12),
                ),
                const SizedBox(height: 3),
                SelectableText(
                  value,
                  style: _bodyStyle.copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          if (copyable)
            IconButton(
              tooltip: 'Copy user ID',
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: value));
                Get.snackbar('Copied', 'User ID copied.');
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
            ),
        ],
      ),
    );
  }
}

class _PreferenceRow extends StatelessWidget {
  const _PreferenceRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String title;
  final String subtitle;
  final bool value;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
        ),
      ),
      child: SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        activeThumbColor: Colors.white,
        activeTrackColor: _accentColor,
        value: value,
        onChanged: enabled ? onChanged : null,
        title: Text(
          title,
          style: _bodyStyle.copyWith(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          subtitle,
          style: GoogleFonts.poppins(color: _mutedText, fontSize: 12),
        ),
      ),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({
    required this.title,
    required this.subtitle,
    required this.amount,
    required this.icon,
  });

  final String title;
  final String subtitle;
  final String amount;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.055),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
      ),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: Colors.white.withValues(alpha: 0.12),
            child: Icon(icon, color: Colors.white, size: 19),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: _bodyStyle.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  subtitle,
                  style: GoogleFonts.poppins(color: _mutedText, fontSize: 11),
                ),
              ],
            ),
          ),
          if (amount.isNotEmpty)
            Text(
              amount,
              style: _bodyStyle.copyWith(fontWeight: FontWeight.w700),
            ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
  });
  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 26),
      child: Column(
        children: [
          Icon(icon, color: Colors.white54, size: 32),
          const SizedBox(height: 8),
          Text(title, style: _bodyStyle.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 3),
          Text(
            message,
            textAlign: TextAlign.center,
            style: GoogleFonts.poppins(color: _mutedText, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.message, required this.onRetry});
  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              color: Colors.white70,
              size: 40,
            ),
            const SizedBox(height: 12),
            Text(
              'Could not load this page',
              style: _bodyStyle.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(color: _mutedText, fontSize: 11),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}

TextStyle get _titleStyle => GoogleFonts.poppins(
  color: Colors.white,
  fontWeight: FontWeight.w700,
  fontSize: 23,
);

TextStyle get _sectionStyle => GoogleFonts.poppins(
  color: Colors.white,
  fontWeight: FontWeight.w700,
  fontSize: 15,
);

TextStyle get _valueStyle => GoogleFonts.poppins(
  color: Colors.white,
  fontWeight: FontWeight.w700,
  fontSize: 19,
);

TextStyle get _bodyStyle =>
    GoogleFonts.poppins(color: Colors.white, fontSize: 13);

TextStyle get _linkStyle => GoogleFonts.poppins(
  color: const Color(0xFFAABDFE),
  fontWeight: FontWeight.w600,
  fontSize: 12,
);

int _asInt(dynamic value) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? 0;

double _asDouble(dynamic value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

String _money(double value) => '৳${value.toStringAsFixed(2)}';

String _formatCount(int value) {
  if (value >= 1000000) return '${(value / 1000000).toStringAsFixed(1)}M';
  if (value >= 1000) return '${(value / 1000).toStringAsFixed(1)}K';
  return value.toString();
}

String _formatDate(dynamic value) {
  final date = DateTime.tryParse(value?.toString() ?? '')?.toLocal();
  if (date == null) return 'Date unavailable';
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${date.day} ${months[date.month - 1]} ${date.year}';
}
