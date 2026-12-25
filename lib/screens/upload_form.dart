import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:simple_circular_progress_bar/simple_circular_progress_bar.dart';
import 'package:vibely/models/jamendo_track.dart';
import 'package:vibely/controller/upload_controller.dart';
import 'package:vibely/services/linkup_ai_service.dart';
import 'package:vibely/services/jamendo_music_service.dart';
import 'package:vibely/services/video_audio_editor.dart';
import 'package:vibely/screens/video_editor_screen.dart';
import 'package:vibely/widgets/jamendo_track_picker_sheet.dart';
import 'package:vibely/widgets/jiosaavn_track_picker_sheet.dart';
import 'package:video_player/video_player.dart';

class UploadForm extends StatefulWidget {
  final File videoFile;
  final String videoPath;
  final String? musicCredit;
  final String? audioTrackName;
  final bool ownsInput;

  const UploadForm({
    super.key,
    required this.videoFile,
    required this.videoPath,
    this.musicCredit,
    this.audioTrackName,
    this.ownsInput = false,
  });

  @override
  State<UploadForm> createState() => _UploadFormState();
}

class _UploadFormState extends State<UploadForm> {
  VideoPlayerController? playerController;
  bool isVideoInitialized = false;
  bool isMuted = false;
  bool _isPreparingVideo = false;
  String _preparingLabel = 'Rendering your edits...'; 
  bool _generatingMetadata = false;
  JamendoTrack? _selectedTrack;
  File? _customAudioFile;
  String? _jioTitle;
  String? _jioCredit;
  String? _editorAudioTrackName;
  late File _activeVideoFile;
  final List<String> _editorMusicCredits = [];
  // The editor lives inline on this main upload screen; Upload
  // exports its edits through this key. No separate editor screen.
  final GlobalKey<VideoEditorScreenState> _editorKey =
      GlobalKey<VideoEditorScreenState>();
  late final Worker _progressWorker;

  final TextEditingController artistSongTextEditingControler =
      TextEditingController();
  final TextEditingController descriptionTextEditingControler =
      TextEditingController();
  final JamendoMusicService _jamendoMusicService = JamendoMusicService();
  final VideoAudioEditor _videoAudioEditor = VideoAudioEditor();
  final LinkUpAIService _linkUpAIService = LinkUpAIService();

  final UploadController uploadController = Get.put(UploadController());

  late ValueNotifier<double> progressNotifier;

  // Brand accent gradient reused across the screen.
  static const List<Color> _accentGradient = [
    Color(0xFF9C27B0), // purple
    Color(0xFF3D5AFE), // blue
    Color(0xFF00E5FF), // cyan
  ];

  @override
  void initState() {
    super.initState();
    _activeVideoFile = widget.videoFile;
    _editorAudioTrackName = widget.audioTrackName;
    if (widget.musicCredit case final credit?) _editorMusicCredits.add(credit);
    // No separate preview player: the inline editor below is the
    // preview, so audio never plays twice.

    progressNotifier = ValueNotifier(0);

    /// Each phase fills its own bar 0 to 100: compressing, then
    /// uploading, then publishing. The controller stores one
    /// weighted value (0-0.15 compress, 0.15-0.95 upload,
    /// 0.95-1 publish), so convert to the phase percent here.
    _progressWorker = ever(uploadController.uploadProgress, (value) {
      final phase = value < 0.15
          ? value / 0.15
          : value < 0.95
          ? (value - 0.15) / 0.8
          : (value - 0.95) / 0.05;
      progressNotifier.value = (phase.clamp(0.0, 1.0) * 100).toDouble();
    });
  }

  Future<void> initializeVideo() async {
    final controller = VideoPlayerController.file(_activeVideoFile);
    playerController = controller;
    try {
      await controller.initialize();
      if (!mounted || !identical(playerController, controller)) return;
      await controller.setLooping(true);
      await controller.setVolume(isMuted ? 0 : 1);
      await controller.play();
      if (mounted) setState(() => isVideoInitialized = true);
    } catch (error) {
      if (mounted) {
        Get.snackbar('Video preview unavailable', error.toString());
      }
    }
  }

  Future<void> _openVideoEditor() async {
    if (_isPreparingVideo || uploadController.isUploading.value) return;
    await playerController?.pause();
    if (!mounted) return;
    final edit = await Navigator.of(context).push<VideoEditorResult>(
      MaterialPageRoute<VideoEditorResult>(
        builder: (_) => VideoEditorScreen(videoFile: _activeVideoFile),
      ),
    );
    if (edit == null || !mounted) {
      await playerController?.play();
      return;
    }

    final editedFile = edit.file;
    final previousFile = _activeVideoFile;
    await playerController?.dispose();
    if (!mounted) return;
    setState(() {
      _activeVideoFile = editedFile;
      if (!edit.keepsOriginalSound) _editorMusicCredits.clear();
      if (edit.musicCredit case final credit?) _editorMusicCredits.add(credit);
      if (edit.audioTrackName != null) {
        _editorAudioTrackName = edit.audioTrackName;
      } else if (!edit.keepsOriginalSound) {
        _editorAudioTrackName = null;
      }
      playerController = null;
      isVideoInitialized = false;
    });
    if (previousFile.path != widget.videoFile.path &&
        previousFile.path != editedFile.path &&
        await previousFile.exists()) {
      await previousFile.delete();
    }
    await initializeVideo();
  }

  Future<void> _generateVideoDetails() async {
    if (_generatingMetadata) return;
    final notesController = TextEditingController(
      text: descriptionTextEditingControler.text.trim(),
    );
    String? notes;
    try {
      final navigator = Navigator.of(context, rootNavigator: true);
      final dialogRoute = DialogRoute<String>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFF182238),
          title: Text(
            'Describe your clip',
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
          content: TextField(
            controller: notesController,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            maxLength: 1500,
            textCapitalization: TextCapitalization.sentences,
            style: GoogleFonts.poppins(color: Colors.white),
            decoration: InputDecoration(
              hintText: 'What happens in the video?',
              hintStyle: GoogleFonts.poppins(color: Colors.white54),
              counterStyle: GoogleFonts.poppins(color: Colors.white54),
            ),
            onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.of(
                dialogContext,
              ).pop(notesController.text),
              icon: const Icon(Icons.auto_awesome_rounded),
              label: const Text('Generate'),
            ),
          ],
        ),
      );
      notes = await navigator.push<String>(dialogRoute);
      await dialogRoute.completed;
    } finally {
      notesController.dispose();
    }

    final clipNotes = notes?.trim() ?? '';
    if (clipNotes.isEmpty || !mounted) return;
    setState(() => _generatingMetadata = true);
    try {
      final metadata = await _linkUpAIService.generateVideoMetadata(clipNotes);
      if (!mounted) return;
      setState(() {
        artistSongTextEditingControler.text = metadata.title;
        descriptionTextEditingControler.text = metadata.description;
      });
      Get.snackbar(
        'Details generated',
        'Review the title and description before uploading.',
        snackPosition: SnackPosition.BOTTOM,
      );
    } catch (error) {
      if (mounted) {
        Get.snackbar(
          'Could not generate details',
          error.toString(),
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    } finally {
      if (mounted) setState(() => _generatingMetadata = false);
    }
  }

  void togglePlay() {
    if (!isVideoInitialized) return;
    setState(() {
      playerController!.value.isPlaying
          ? playerController!.pause()
          : playerController!.play();
    });
  }

  void toggleMute() {
    if (!isVideoInitialized) return;
    setState(() {
      isMuted = !isMuted;
      playerController!.setVolume(isMuted ? 0 : 1);
    });
  }

  @override
  void dispose() {
    playerController?.dispose();
    unawaited(_deleteTemporaryInputs());
    _progressWorker.dispose();
    progressNotifier.dispose();
    artistSongTextEditingControler.dispose();
    descriptionTextEditingControler.dispose();
    super.dispose();
  }

  Future<void> _deleteTemporaryInputs() async {
    for (final file in {
      _activeVideoFile,
      _customAudioFile,
      if (widget.ownsInput) widget.videoFile,
    }) {
      if (file != null &&
          (widget.ownsInput || file.path != widget.videoFile.path) &&
          await file.exists()) {
        try {
          await file.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _handleUpload() async {
    if (_isPreparingVideo || uploadController.isUploading.value) return;
    final title = artistSongTextEditingControler.text.trim();
    final description = descriptionTextEditingControler.text.trim();
    if (title.isEmpty || description.isEmpty) {
      Get.snackbar(
        "Missing Fields",
        "Please enter artist/song and description",
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.white.withValues(alpha: 0.08),
        colorText: Colors.white,
        margin: const EdgeInsets.all(16),
        borderRadius: 14,
      );
      return;
    }

    File? downloadedTrack;
    File? editedVideo;
    File? editorExported;
    try {
      // Render the inline editor edits first (trim, crop, music
      // trim/delay, overlay, background) on this same screen.
      var baseFile = _activeVideoFile;
      final editor = _editorKey.currentState;
      if (editor != null && editor.isReady) {
        setState(() {
          _isPreparingVideo = true;
          _preparingLabel = 'Rendering your edits...';
        });
        final result = await editor.exportForUpload();
        if (result == null) {
          if (mounted) {
            Get.snackbar(
              'Could not prepare video',
              'The editor could not render your edits. Try again.',
              snackPosition: SnackPosition.BOTTOM,
            );
          }
          return;
        }
        editorExported = result.file;
        baseFile = result.file;
        if (!result.keepsOriginalSound) _editorMusicCredits.clear();
        if (result.musicCredit case final credit?) {
          if (!_editorMusicCredits.contains(credit)) {
            _editorMusicCredits.add(credit);
          }
        }
        if (result.audioTrackName != null) {
          _editorAudioTrackName = result.audioTrackName;
        } else if (!result.keepsOriginalSound) {
          _editorAudioTrackName = null;
        }
      }
      // Music credit never goes into the description as a URL.
      // The audio name is saved separately and shown in the black
      // audio pill on the video, Facebook Reels style.
      final finalDescription = description;
      final selectedTrack = _selectedTrack;
      final customAudio = _customAudioFile;
      if (selectedTrack != null || customAudio != null) {
        setState(() {
          _isPreparingVideo = true;
          _preparingLabel = 'Adding sound to video...';
        });
        if (selectedTrack != null) {
          try {
            downloadedTrack = await _jamendoMusicService.downloadTrack(
              selectedTrack,
            );
          } on JamendoDownloadException catch (error) {
            if (mounted) {
              Get.snackbar(
                'Could not add music',
                error.message,
                snackPosition: SnackPosition.BOTTOM,
              );
            }
            return;
          }
        }
        editedVideo = await _videoAudioEditor.addAudioTrack(
          videoFile: baseFile,
          audioFile: downloadedTrack ?? customAudio!,
        );
        // Audio name only, via _getAudioTrackName(); no credit
        // URL is appended to the description anymore.
      }

      if (mounted) setState(() => _isPreparingVideo = false);
      if (!mounted) return;
      await uploadController.saveVideoInformationToSupabaseDatabase(
        artistSongName: title,
        audioTrackName: _getAudioTrackName(),
        descriptionTags: finalDescription,
        videoFilePath: editedVideo?.path ?? baseFile.path,
        context: context,
      );
    } catch (error) {
      Get.snackbar(
        "Video Editing Failed",
        error.toString(),
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red.shade600,
        colorText: Colors.white,
      );
    } finally {
      if (mounted) setState(() => _isPreparingVideo = false);
      for (final file in [downloadedTrack, editedVideo, editorExported]) {
        if (file != null && await file.exists()) await file.delete();
      }
    }
  }

  String? _getAudioTrackName() {
    final names = <String>{};
    final editorName = _editorAudioTrackName?.trim();
    if (editorName != null && editorName.isNotEmpty) names.add(editorName);

    final track = _selectedTrack;
    if (track != null) names.add('${track.title} by ${track.artist}');

    if (_jioTitle != null && _jioTitle!.isNotEmpty) names.add(_jioTitle!);

    final customAudio = _customAudioFile;
    if (customAudio != null && _jioTitle == null) {
      final pathSegments = customAudio.uri.pathSegments;
      final fileName = pathSegments.isNotEmpty
          ? pathSegments.last
          : customAudio.path.split(Platform.pathSeparator).last;
      final displayName = fileName
          .replaceFirst(RegExp(r'\.[^.]+$'), '')
          .replaceFirst(RegExp(r'^picked_audio_[a-fA-F0-9-]{36}_'), '')
          .trim();
      if (displayName.isNotEmpty) names.add(displayName);
    }

    return names.isEmpty ? null : names.join(' · ');
  }

  Future<void> _chooseMusic() async {
    final track = await showModalBottomSheet<JamendoTrack>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF101B33),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const JamendoTrackPickerSheet(),
    );
    if (track != null && mounted) {
      final oldAudio = _customAudioFile;
      setState(() {
        _selectedTrack = track;
        _customAudioFile = null;
        _jioTitle = null;
        _jioCredit = null;
      });
      if (oldAudio != null && await oldAudio.exists()) await oldAudio.delete();
    }
  }

  Future<void> _chooseJioMusic() async {
    final result = await showModalBottomSheet<JioSaavnPickResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF101B33),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const JioSaavnTrackPickerSheet(),
    );
    if (result != null && mounted) {
      final oldAudio = _customAudioFile;
      setState(() {
        _selectedTrack = null;
        _customAudioFile = result.file;
        _jioTitle = result.title;
        _jioCredit = result.credit;
      });
      if (oldAudio != null &&
          oldAudio.path != result.file.path &&
          await oldAudio.exists()) {
        await oldAudio.delete();
      }
    }
  }

  Future<void> _chooseDeviceAudio() async {
    try {
      final audio = await _videoAudioEditor.pickAudioFromDevice();
      if (audio == null || !mounted) return;
      final oldAudio = _customAudioFile;
      setState(() {
        _customAudioFile = audio;
        _selectedTrack = null;
        _jioTitle = null;
        _jioCredit = null;
      });
      if (oldAudio != null &&
          oldAudio.path != audio.path &&
          await oldAudio.exists()) {
        await oldAudio.delete();
      }
    } catch (error) {
      if (mounted) {
        Get.snackbar(
          'Could not choose audio',
          error.toString(),
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    }
  }

  Future<void> _removeMusic() async {
    final audio = _customAudioFile;
    setState(() {
      _customAudioFile = null;
      _selectedTrack = null;
      _jioTitle = null;
      _jioCredit = null;
    });
    if (audio != null && await audio.exists()) await audio.delete(); 
  }

  // ---------------------------------------------------------------------------
  // UI PIECES
  // ---------------------------------------------------------------------------

  Widget _buildHeader() {
    return Row(
      children: [
        GestureDetector(
          onTap: () => Get.back(),
          child: Container(
            height: 44,
            width: 44,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: const Icon(
              Icons.arrow_back_ios_new_rounded,
              color: Colors.white,
              size: 18,
            ),
          ),
        ),
        const SizedBox(width: 14),
        Text(
          "New Video",
          style: GoogleFonts.poppins(
            color: Colors.white,
            fontSize: 22,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
          ),
        ),
        const Spacer(),
      ],
    );
  }

  Widget _buildVideoPreview(Size size) {
    final controller = playerController;
    final aspectRatio =
        isVideoInitialized &&
            controller != null &&
            controller.value.aspectRatio.isFinite &&
            controller.value.aspectRatio > 0
        ? controller.value.aspectRatio
        : 9 / 16;
    final previewHeight = math
        .min(size.height * 0.52, (size.width - 32) / aspectRatio)
        .toDouble();

    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: SizedBox(
        height: previewHeight,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: Colors.black),
            if (isVideoInitialized)
              GestureDetector(
                onTap: togglePlay,
                child: FittedBox(
                  fit: BoxFit.contain,
                  clipBehavior: Clip.hardEdge,
                  child: SizedBox(
                    width: controller!.value.size.width,
                    height: controller.value.size.height,
                    child: VideoPlayer(controller),
                  ),
                ),
              )
            else
              Container(
                color: const Color(0xFF16131F),
                child: const Center(
                  child: CircularProgressIndicator(
                    color: Colors.white,
                    strokeWidth: 2.5,
                  ),
                ),
              ),

            // Bottom scrim for depth
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.35),
                    ],
                    stops: const [0.7, 1.0],
                  ),
                ),
              ),
            ),

            // Play / pause tap indicator
            if (isVideoInitialized && !playerController!.value.isPlaying)
              Center(
                child: Container(
                  height: 64,
                  width: 64,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 40,
                  ),
                ),
              ),

            // Mute toggle
            Positioned(
              top: 14,
              right: 14,
              child: GestureDetector(
                onTap: toggleMute,
                child: Container(
                  height: 40,
                  width: 40,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.40),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    isMuted
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
              ),
            ),

            // "Preview" chip
            Positioned(
              bottom: 14,
              left: 14,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(30),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      height: 7,
                      width: 7,
                      decoration: const BoxDecoration(
                        color: Color(0xFF00E5FF),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      "Preview",
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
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

  Widget _buildModernField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    int maxLines = 1,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: TextField(
        controller: controller,
        maxLines: maxLines,
        cursorColor: const Color(0xFF00E5FF),
        style: GoogleFonts.poppins(
          color: Colors.white,
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: GoogleFonts.poppins(
            color: Colors.white.withValues(alpha: 0.85),
            fontSize: 14,
          ),
          floatingLabelStyle: GoogleFonts.poppins(
            color: const Color(0xFF00E5FF),
            fontSize: 14,
          ),
          hintText: hint,
          hintStyle: GoogleFonts.poppins(
            color: Colors.white.withValues(alpha: 0.75),
            fontSize: 13,
          ),
          prefixIcon: Container(
            margin: const EdgeInsets.only(left: 6, right: 4),
            child: Icon(icon, color: const Color(0xFF9C27B0), size: 22),
          ),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 18,
          ),
        ),
      ),
    );
  }

  Widget _buildUploadButton() {
    return Container(
      width: double.infinity,
      height: 58,
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: _accentGradient),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF3D5AFE).withValues(alpha: 0.45),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: _isPreparingVideo || uploadController.isUploading.value
              ? null
              : _handleUpload,
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.cloud_upload_rounded,
                  color: Colors.white,
                  size: 22,
                ),
                const SizedBox(width: 10),
                Text(
                  _isPreparingVideo ? "Preparing..." : "Upload Now",
                  style: GoogleFonts.poppins(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.3,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUploadForm(Size size) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "Details",
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: _generatingMetadata ? null : _generateVideoDetails,
            icon: _generatingMetadata
                ? const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.auto_awesome_rounded),
            label: Text(
              _generatingMetadata
                  ? 'Generating title and description…'
                  : 'Generate title and description with AI',
              textAlign: TextAlign.center,
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFFB49BFF),
              side: BorderSide(
                color: const Color(0xFFB49BFF).withValues(alpha: 0.45),
              ),
              minimumSize: const Size(double.infinity, 48),
            ),
          ),
          const SizedBox(height: 14),
          _buildModernField(
            controller: artistSongTextEditingControler,
            label: "Video Title",
            hint: "Write Title ",
            icon: Icons.music_note_rounded,
          ),
          const SizedBox(height: 14),
          _buildModernField(
            controller: descriptionTextEditingControler,
            label: "Description & Tags",
            hint: "Write something... #viral #dance",
            icon: Icons.tag_rounded,
            maxLines: 3,
          ),
          const SizedBox(height: 22), 
          _buildUploadButton(),
        ],
      ),
    );
  }

  Widget _buildMusicPicker() {
    final selectedTrack = _selectedTrack;
    final customAudio = _customAudioFile;
    final hasMusic = selectedTrack != null || customAudio != null;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.library_music_rounded,
                color: Color(0xFFB49BFF),
                size: 21,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  selectedTrack?.title ??
                      _jioTitle ??
                      (customAudio == null
                          ? 'Choose your music'
                          : 'Device audio: ${customAudio.uri.pathSegments.last}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.poppins(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (hasMusic)
                IconButton(
                  tooltip: 'Remove music',
                  onPressed: _removeMusic,
                  icon: const Icon(Icons.close_rounded, color: Colors.white70),
                ),
            ],
          ),
          if (selectedTrack != null)
            Padding(
              padding: const EdgeInsets.only(left: 30, bottom: 8),
              child: Text(
                '${selectedTrack.artist} · ${selectedTrack.license}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.poppins(
                  color: const Color(0xFFBAC7DF),
                  fontSize: 11,
                ),
              ),
            ),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _isPreparingVideo || uploadController.isUploading.value
                  ? null
                  : _chooseMusic,
              icon: Icon(
                selectedTrack == null
                    ? Icons.add_rounded
                    : Icons.swap_horiz_rounded,
              ),
              label: Text(
                selectedTrack == null ? 'LinkUp Audio' : 'Change LinkUp Audio track',
              )
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _isPreparingVideo || uploadController.isUploading.value
                  ? null
                  : _chooseJioMusic,
              icon: const Icon(Icons.music_note_rounded),
              label: Text(
                _jioTitle == null ? 'LinkUp Music' : 'Change LinkUp Music track',
              ),
            ),
          ),
          const SizedBox(height: 6), 
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _isPreparingVideo || uploadController.isUploading.value
                  ? null
                  : _chooseDeviceAudio,
              icon: const Icon(Icons.folder_open_rounded),
              label: const Text('Choose audio from device'),
            ),
          ),
          Text(
            'The audio name shows in a black box on your video.',
            style: GoogleFonts.poppins(
              color: const Color(0xFFBAC7DF),
              fontSize: 10,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUploadOverlay() {
    return Positioned.fill(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          color: Colors.black.withValues(alpha: 0.55),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 34),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SimpleCircularProgressBar(
                    progressColors: _accentGradient,
                    size: 150,
                    backColor: Colors.white.withValues(alpha: 0.08),
                    progressStrokeWidth: 12,
                    backStrokeWidth: 12,
                    valueNotifier: progressNotifier,
                  ),
                  const SizedBox(height: 26),
                  Obx(() {
                    final progress = uploadController.uploadProgress.value;
                    if (_isPreparingVideo) {
                      return Text(
                        _preparingLabel,
                        style: GoogleFonts.poppins(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      );
                    }
                    if (progress < 0.15) {
                      final compressionPercent =
                          (progress / 0.15 * 100).clamp(0, 100).round();
                      return Text(
                        "Compressing video $compressionPercent%",
                        style: GoogleFonts.poppins(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      );
                    }
                    final phaseText = progress < 0.95
                        ? "Uploading ${((progress - 0.15) / 0.8 * 100).clamp(0, 100).round()}%"
                        : "Publishing ${(((progress - 0.95) / 0.05) * 100).clamp(0, 100).round()}%";
                    return Text(
                      phaseText,
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    );
                  }),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: 240,
                    child: ValueListenableBuilder<double>(
                      valueListenable: progressNotifier,
                      builder: (context, percent, _) =>
                          LinearProgressIndicator(
                            value: _isPreparingVideo
                                ? null
                                : (percent / 100).clamp(0.0, 1.0),
                            minHeight: 8,
                            borderRadius: BorderRadius.circular(8),
                            backgroundColor: Colors.white.withValues(
                              alpha: 0.12,
                            ),
                            valueColor: const AlwaysStoppedAnimation(
                              Color(0xFF00E5FF),
                            ),
                          ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    "Keep LinkUp open while rendering and publishing. "
                    "During Uploading you can switch apps; the transfer "
                    "continues in the background.",
                    style: GoogleFonts.poppins(
                      color: Colors.white.withValues(alpha: 0.8),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // BUILD
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;

    return Scaffold(
      backgroundColor: const Color(0xFF001527),
      body: SafeArea(
        child: Stack(
          children: [
            SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
              child: Column(
                children: [
                  _buildHeader(),
                  const SizedBox(height: 18),
                  // Everything is on this main upload screen: preview,
                  // timeline trim/split, crop, Choose your music with
                  // Trim audio & Music delay, text, filters, speed,
                  // aspect, background and overlay. Scroll down;
                  // nothing opens a separate editor screen.
                  VideoEditorScreen(
                    key: _editorKey,
                    videoFile: _activeVideoFile,
                    embedded: true,
                  ),
                  const SizedBox(height: 22), 
                  _buildUploadForm(size),
                ],
              ),
            ),

            /// Full-screen blurred progress overlay while uploading
            Obx(() {
              if (uploadController.isUploading.value || _isPreparingVideo) {
                return _buildUploadOverlay();
              }
              return const SizedBox.shrink();
            }),
          ],
        ),
      ),
    );
  }
}
