import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:vibely/screens/google_flow_screen.dart';
import 'package:vibely/screens/live_stream_screen.dart';
import 'package:vibely/screens/upload_form.dart';
import 'package:vibely/screens/video_editor_screen.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/services/device_video_picker.dart';
import 'package:vibely/services/video_editor_draft.dart';

class UploadVideoScreen extends StatefulWidget {
  const UploadVideoScreen({super.key});

  @override
  State<UploadVideoScreen> createState() => _UploadVideoScreenState();
}

class _UploadVideoScreenState extends State<UploadVideoScreen> {
  bool _loadingLives = true;
  bool _liveListFailed = false;
  bool _startingLiveStream = false;
  List<Map<String, dynamic>> _liveStreams = [];

  @override
  void initState() {
    super.initState();
    _loadLiveStreams();
  }

  Future<void> _loadLiveStreams() async {
    try {
      final rows = await SupabaseAuth.supabase
          .from('live_streams')
          .select('id, title, creator_id, created_at, join_code')
          .eq('status', 'live')
          .order('created_at', ascending: false)
          .limit(12);
      if (!mounted) return;
      setState(() {
        _liveStreams = rows
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
        _loadingLives = false;
        _liveListFailed = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingLives = false;
          _liveListFailed = true;
        });
      }
    }
  }

  Future<void> _startLiveStream() async {
    if (_startingLiveStream) return;
    setState(() => _startingLiveStream = true);

    try {
      final titleController = TextEditingController();
      final navigator = Navigator.of(context, rootNavigator: true);
      String? title;
      try {
        final themes = InheritedTheme.capture(
          from: context,
          to: navigator.context,
        );
        final direction = Directionality.of(context);
        final theme = Theme.of(context);
        final media = MediaQuery.of(context);
        final dialogRoute = DialogRoute<String>(
          context: context,
          themes: themes,
          barrierDismissible: false,
          builder: (dialogContext) => Directionality(
            textDirection: direction,
            child: Theme(
              data: theme,
              child: MediaQuery(
                data: media,
                child: AlertDialog(
                  backgroundColor: const Color(0xFF14243A),
                  title: Text(
                    'Start a live stream',
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  content: TextField(
                    controller: titleController,
                    autofocus: true,
                    maxLength: 100,
                    textCapitalization: TextCapitalization.sentences,
                    style: GoogleFonts.poppins(color: Colors.white),
                    decoration: InputDecoration(
                      hintText: 'What are you sharing?',
                      hintStyle: GoogleFonts.poppins(
                        color: const Color(0xFF9EABC1),
                      ),
                      counterStyle: GoogleFonts.poppins(
                        color: const Color(0xFF9EABC1),
                      ),
                      enabledBorder: const UnderlineInputBorder(
                        borderSide: BorderSide(color: Color(0xFF52647F)),
                      ),
                      focusedBorder: const UnderlineInputBorder(
                        borderSide: BorderSide(color: Color(0xFF4F7DFF)),
                      ),
                    ),
                    onSubmitted: (value) =>
                        Navigator.of(dialogContext).pop(value.trim()),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      child: Text(
                        'Cancel',
                        style: GoogleFonts.poppins(
                          color: const Color(0xFFBAC7DF),
                        ),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: () => Navigator.of(
                        dialogContext,
                      ).pop(titleController.text.trim()),
                      icon: const Icon(Icons.wifi_tethering_rounded),
                      label: Text('Continue', style: GoogleFonts.poppins()),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        title = await navigator.push<String>(dialogRoute);
        // A route's result is returned when pop starts. Wait until the dialog
        // has finished its exit transition and disposed its text field.
        await dialogRoute.completed;
      } finally {
        titleController.dispose();
      }
      final cleanTitle = title?.trim() ?? '';
      if (!mounted || cleanTitle.isEmpty) return;

      await navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => LiveStreamHostScreen(title: cleanTitle),
        ),
      );
      if (mounted) await _loadLiveStreams();
    } finally {
      if (mounted) setState(() => _startingLiveStream = false);
    }
  }

  Future<void> _openDraft() async {
    try {
      final draft = await VideoEditorDraft.load();
      if (!mounted || draft == null) return;
      final result = await Navigator.of(context).push<VideoEditorResult>(
        MaterialPageRoute(
          builder: (_) =>
              VideoEditorScreen(videoFile: draft.video, draft: draft),
        ),
      );
      if (result == null || !mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => UploadForm(
            videoFile: result.file,
            videoPath: result.file.path,
            musicCredit: result.musicCredit,
            audioTrackName: result.audioTrackName,
            ownsInput: true,
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not open draft: $error')));
      }
    }
  }

  Future<void> _watchLiveStream(Map<String, dynamic> stream) async {
    await Get.to(() => LiveStreamViewerScreen(stream: stream));
    _loadLiveStreams();
  }

  Future<void> _joinLiveWithCode() async {
    final codeController = TextEditingController();
    String? enteredCode;
    try {
      final navigator = Navigator.of(context, rootNavigator: true);
      final dialogRoute = DialogRoute<String>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFF14243A),
          title: Text(
            'Join a live stream',
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
          content: TextField(
            controller: codeController,
            autofocus: true,
            maxLength: 8,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.done,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9]')),
            ],
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              letterSpacing: 3,
            ),
            decoration: InputDecoration(
              hintText: '8-character code',
              hintStyle: GoogleFonts.poppins(color: const Color(0xFF9EABC1)),
              counterStyle: GoogleFonts.poppins(
                color: const Color(0xFF9EABC1),
              ),
            ),
            onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(
                dialogContext,
              ).pop(codeController.text),
              child: const Text('Join'),
            ),
          ],
        ),
      );
      enteredCode = await navigator.push<String>(dialogRoute);
      await dialogRoute.completed;
    } finally {
      codeController.dispose();
    }

    final code = (enteredCode ?? '').trim().toUpperCase();
    if (code.isEmpty || !mounted) return;
    if (!RegExp(r'^[A-Z0-9]{8}$').hasMatch(code)) {
      Get.snackbar('Invalid code', 'Enter the 8-character live join code.');
      return;
    }

    try {
      final stream = await SupabaseAuth.supabase
          .from('live_streams')
          .select('id, title, creator_id, created_at, join_code')
          .eq('join_code', code)
          .eq('status', 'live')
          .maybeSingle();
      if (!mounted) return;
      if (stream == null) {
        Get.snackbar('Live stream not found', 'Check the code and try again.');
        return;
      }
      await _watchLiveStream(Map<String, dynamic>.from(stream));
    } catch (error) {
      if (mounted) {
        Get.snackbar('Could not join live', error.toString());
      }
    }
  }

  Future<void> _chooseVideo(ImageSource source) async {
    final video = await ImagePicker().pickVideo(source: source);
    if (video == null || !mounted) return;
    await Get.to(
      () => UploadForm(videoFile: File(video.path), videoPath: video.path),
    );
  }

  Future<void> _chooseFromStorage() async {
    try {
      final video = await DeviceVideoPicker().pickFromStorage();
      if (video == null || !mounted) return;
      await Get.to(() => UploadForm(videoFile: video, videoPath: video.path));
    } catch (error) {
      if (mounted) {
        Get.snackbar(
          'Could not open storage',
          error.toString(),
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    }
  }

  Future<void> _openGoogleFlow() async {
    await Get.to(() => const GoogleFlowScreen());
  }

  Widget _actionButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    bool primary = false,
  }) {
    return SizedBox(
      height: 54,
      child: primary
          ? FilledButton.icon(
              onPressed: onPressed,
              icon: Icon(icon),
              label: Text(label),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF4F7DFF),
                foregroundColor: Colors.white,
                textStyle: GoogleFonts.poppins(fontWeight: FontWeight.w600),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            )
          : OutlinedButton.icon(
              onPressed: onPressed,
              icon: Icon(icon),
              label: Text(label),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
                textStyle: GoogleFonts.poppins(fontWeight: FontWeight.w500),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF001527),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Share a video',
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Choose a clip and add the details your community will see.',
                style: GoogleFonts.poppins(
                  color: const Color(0xFFBAC7DF),
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF642B4A), Color(0xFF29244F)],
                  ),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.1),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF3E67).withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(15),
                      ),
                      child: const Icon(
                        Icons.wifi_tethering_rounded,
                        color: Color(0xFFFF7A91),
                      ),
                    ),
                    const SizedBox(width: 13),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Go live now',
                            style: GoogleFonts.poppins(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            'Stream live with your camera and microphone.',
                            style: GoogleFonts.poppins(
                              color: const Color(0xFFD0DAEE),
                              fontSize: 11,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Open saved video edit',
                      onPressed: _openDraft,
                      icon: const Icon(
                        Icons.drafts_outlined,
                        color: Colors.white,
                      ),
                    ),
                    IconButton.filled(
                      tooltip: 'Start live stream',
                      onPressed: _startingLiveStream ? null : _startLiveStream,
                      style: IconButton.styleFrom(
                        backgroundColor: const Color(0xFFFF3E67),
                        foregroundColor: Colors.white,
                        fixedSize: const Size(48, 48),
                      ),
                      icon: _startingLiveStream
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.play_arrow_rounded),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                decoration: BoxDecoration(
                  color: const Color(0xFF101B33),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.09),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Live now',
                          style: GoogleFonts.poppins(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                            color: Color(0xFFFF3E67),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: _joinLiveWithCode,
                          icon: const Icon(Icons.password_rounded, size: 17),
                          label: const Text('Join by code'),
                          style: TextButton.styleFrom(
                            foregroundColor: const Color(0xFF9CCBFF),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Refresh live streams',
                          onPressed: _loadLiveStreams,
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(
                            Icons.refresh_rounded,
                            color: Color(0xFFBAC7DF),
                            size: 20,
                          ),
                        ),
                      ],
                    ),
                    if (_loadingLives)
                      const SizedBox(
                        height: 44,
                        child: Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2,
                            ),
                          ),
                        ),
                      )
                    else if (_liveListFailed)
                      TextButton(
                        onPressed: _loadLiveStreams,
                        child: const Text('Could not load live streams. Retry'),
                      )
                    else if (_liveStreams.isEmpty)
                      Text(
                        'No creators are live right now. Start your own stream.',
                        style: GoogleFonts.poppins(
                          color: const Color(0xFFBAC7DF),
                          fontSize: 12,
                        ),
                      )
                    else
                      SizedBox(
                        height: 48,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: _liveStreams.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, index) {
                            final stream = _liveStreams[index];
                            return ActionChip(
                              avatar: const Icon(
                                Icons.play_circle_fill_rounded,
                                color: Color(0xFFFF647F),
                                size: 19,
                              ),
                              label: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 210,
                                ),
                                child: Text(
                                  stream['title']?.toString() ?? 'Live stream',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.poppins(
                                    color: Colors.white,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              backgroundColor: const Color(0xFF263654),
                              side: BorderSide.none,
                              onPressed: () => _watchLiveStream(stream),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF243D78), Color(0xFF17264A)],
                  ),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.1),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      height: 58,
                      width: 58,
                      decoration: BoxDecoration(
                        color: const Color(0xFF4F7DFF).withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: const Icon(
                        Icons.video_collection_rounded,
                        color: Color(0xFFBBD1FF),
                        size: 30,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'Ready to post?',
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      'Upload a video from your device or record a new one.',
                      style: GoogleFonts.poppins(
                        color: const Color(0xFFD0DAEE),
                        fontSize: 13,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 18),
                    _actionButton(
                      icon: Icons.folder_open_rounded,
                      label: 'Browse device storage',
                      onPressed: _chooseFromStorage,
                      primary: true,
                    ),
                    const SizedBox(height: 10),
                    _actionButton(
                      icon: Icons.video_library_outlined,
                      label: 'Choose from gallery',
                      onPressed: () => _chooseVideo(ImageSource.gallery),
                    ),
                    const SizedBox(height: 10),
                    _actionButton(
                      icon: Icons.videocam_outlined,
                      label: 'Record video',
                      onPressed: () => _chooseVideo(ImageSource.camera),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFF101B33),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.09),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.auto_awesome_rounded,
                          color: Color(0xFFB49BFF),
                          size: 22,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Made a video in Google Flow?',
                            style: GoogleFonts.poppins(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Open Flow inside LinkUp. When you download a video, it is saved to Downloads and opens in the upload form.',
                      style: GoogleFonts.poppins(
                        color: const Color(0xFFBAC7DF),
                        fontSize: 12,
                        height: 1.55,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: _actionButton(
                            icon: Icons.movie_creation_outlined,
                            label: 'Open Flow in LinkUp',
                            onPressed: _openGoogleFlow,
                            primary: true,
                          ),
                        ),
                        const SizedBox(width: 10),
                        IconButton.outlined(
                          tooltip: 'Choose a downloaded Flow video',
                          onPressed: _chooseFromStorage,
                          style: IconButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.16),
                            ),
                            fixedSize: const Size(54, 54),
                          ),
                          icon: const Icon(Icons.folder_open_rounded),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
