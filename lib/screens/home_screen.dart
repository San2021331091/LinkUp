import 'package:vibely/screens/upload_form.dart';
import 'package:vibely/services/device_video_picker.dart';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/screens/following_video_screen.dart';
import 'package:vibely/screens/for_you_video_screen.dart';
import 'package:vibely/screens/downloads_screen.dart';
import 'package:vibely/screens/profile_screen.dart';
import 'package:vibely/screens/about_screen.dart';
import 'package:vibely/screens/search_screen.dart';
import 'package:vibely/screens/status_screen.dart';
import 'package:vibely/screens/upload_video_screen.dart';
import 'package:vibely/services/linkup_deep_link_service.dart';
import 'package:vibely/widgets/linkup_ai_widget.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  late final String currentUserId;
  int screenIndex = 0;
  late final List<Widget> screenList;
  late AnimationController _fabAnim;
  final _devicePicker = DeviceVideoPicker();
  bool _openingSharedVideo = false;

  static const _navItems = [
    _NavItem(icon: Icons.home_rounded, label: "Home"),
    _NavItem(icon: Icons.chat_bubble_rounded, label: "Status"),
    _NavItem(icon: Icons.explore_rounded, label: "Explore"),
    _NavItem(icon: Icons.add_box_rounded, label: "Upload", isAccent: true),
    _NavItem(icon: Icons.people_rounded, label: "Following"),
    _NavItem(icon: Icons.download_rounded, label: "Downloads"),
    _NavItem(icon: Icons.person_rounded, label: "Me"),
    _NavItem(icon: Icons.info_outline_rounded, label: "About"),
  ];

  @override
  void initState() {
    super.initState();
    LinkUpDeepLinkService.markHomeReady(() {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
      _onNavTap(0);
      return true;
    });
    _devicePicker.onSharedVideo(_openSharedVideo);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openSharedVideo();
      LinkUpDeepLinkService.openPendingLinks();
    });
    currentUserId = SupabaseAuth.currentUserId;
    _fabAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    )..forward();

    screenList = [
      ForYouVideoScreen(
        onSwitchToFollowing: () => _onNavTap(4),
        onSwitchToUpload: () => _onNavTap(3),
      ),
      const StatusScreen(),
      const SearchScreen(),
      const UploadVideoScreen(),
      FollowingVideoScreen(
        onSwitchToForYou: () => _onNavTap(0),
        onSwitchToDiscover: () => _onNavTap(2),
      ),
      const DownloadsScreen(),
      ProfileScreen(userId: currentUserId),
      const AboutScreen(),
    ];
  }

  @override
  void dispose() {
    LinkUpDeepLinkService.markHomeNotReady();
    _devicePicker.onSharedVideo(null);
    _fabAnim.dispose();
    super.dispose();
  }

  Future<void> _openSharedVideo() async {
    if (!mounted || _openingSharedVideo) return;
    _openingSharedVideo = true;
    var receivedFile = false;
    try {
      final file = await _devicePicker.takeSharedVideo();
      if (file == null) return;
      receivedFile = true;
      try {
        if (mounted) {
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => UploadForm(videoFile: file, videoPath: file.path),
            ),
          );
        }
      } finally {
        if (await file.exists()) await file.delete();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open this video. Please try again.'),
          ),
        );
      }
    } finally {
      _openingSharedVideo = false;
      if (mounted && receivedFile) _openSharedVideo();
    }
  }

  void _onNavTap(int index) {
    if (index == screenIndex) return;
    setState(() => screenIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    final bottomPad = MediaQuery.paddingOf(context).bottom;
    final isVideoFeedTab = screenIndex == 0 || screenIndex == 4;

    return Scaffold(
      extendBody: false,
      floatingActionButton: isVideoFeedTab ? null : _buildFAB(),
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      bottomNavigationBar: _buildBottomNav(bottomPad),
      body: screenList[screenIndex],
    );
  }

  Widget _buildFAB() {
    return ScaleTransition(
      scale: CurvedAnimation(parent: _fabAnim, curve: Curves.elasticOut),
      child: Container(
        height: 52,
        width: 52,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF3B82F6).withValues(alpha: 0.5),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const LinkUpAIView()),
              );
            },
            child: const Icon(
              Icons.auto_awesome_rounded,
              color: Colors.white,
              size: 24,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomNav(double bottomPad) {
    final navHeight = 68.0 + bottomPad;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: SizedBox(
        height: navHeight,
        width: double.infinity,
        child: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              padding: EdgeInsets.only(
                top: 6,
                bottom: bottomPad + 6,
                left: 6,
                right: 6,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A).withValues(alpha: 0.94),
                border: Border(
                  top: BorderSide(
                    color: Colors.white.withValues(alpha: 0.08),
                    width: 1,
                  ),
                ),
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Row(
                    children: List.generate(_navItems.length, (i) {
                      final item = _navItems[i];
                      final selected = i == screenIndex;
                      return Expanded(
                        child: _NavButton(
                          item: item,
                          selected: selected,
                          onTap: () => _onNavTap(i),
                        ),
                      );
                    }),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Nav data ──────────────────────────────────────────────────────────────
class _NavItem {
  final IconData icon;
  final String label;
  final bool isAccent;
  const _NavItem({
    required this.icon,
    required this.label,
    this.isAccent = false,
  });
}

// ── Nav button ────────────────────────────────────────────────────────────
class _NavButton extends StatelessWidget {
  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;

  const _NavButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (item.isAccent) {
      return Center(
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            height: 44,
            width: 44,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF3B82F6).withValues(alpha: 0.4),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Icon(item.icon, color: Colors.white, size: 24),
          ),
        ),
      );
    }

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF3B82F6).withValues(alpha: 0.15)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                item.icon,
                size: 22,
                color: selected ? const Color(0xFF60A5FA) : Colors.white70,
              ),
              const SizedBox(height: 3),
              Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? const Color(0xFF60A5FA) : Colors.white70,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
