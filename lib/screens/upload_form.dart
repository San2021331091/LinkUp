import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:simple_circular_progress_bar/simple_circular_progress_bar.dart';
import 'package:vibely/controller/upload_controller.dart';
import 'package:vibely/services/linkup_ai_service.dart';
import 'package:vibely/screens/video_editor_screen.dart';
import 'package:vibely/services/video_editor_draft.dart';

class UploadForm extends StatefulWidget {
  final File videoFile;
  final String videoPath;
  final VideoEditorDraft? draft;
  final bool ownsInput;

  const UploadForm({
    super.key,
    required this.videoFile,
    required this.videoPath,
    this.draft,
    this.ownsInput = false,
  });

  @override
  State<UploadForm> createState() => _UploadFormState();
}

class _UploadFormState extends State<UploadForm> {
  bool _isPreparingVideo = false;
  bool _generatingMetadata = false;
  // The editor lives inline on this main upload screen; Upload
  // exports its edits through this key. No separate editor screen.
  final GlobalKey<VideoEditorScreenState> _editorKey =
      GlobalKey<VideoEditorScreenState>();
  late final Worker _progressWorker;

  final TextEditingController artistSongTextEditingControler =
      TextEditingController();
  final TextEditingController descriptionTextEditingControler =
      TextEditingController();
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
              onPressed: () =>
                  Navigator.of(dialogContext).pop(notesController.text),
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

  @override
  void dispose() {
    if (widget.ownsInput) unawaited(_deleteInput());
    _progressWorker.dispose();
    progressNotifier.dispose();
    artistSongTextEditingControler.dispose();
    descriptionTextEditingControler.dispose();
    super.dispose();
  }

  Future<void> _deleteInput() async {
    try {
      if (await widget.videoFile.exists()) await widget.videoFile.delete();
    } on FileSystemException {
      // The operating system can reclaim temporary media.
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

    final editor = _editorKey.currentState;
    if (editor == null || !editor.isReady || editor.isBusy) {
      Get.snackbar(
        'Editor unavailable',
        'Wait for the video preview before uploading.',
      );
      return;
    }
    File? exported;
    try {
      setState(() => _isPreparingVideo = true);
      final result = await editor.exportForUpload();
      if (result == null) return;
      exported = result.file;
      if (!mounted) return;
      setState(() => _isPreparingVideo = false);
      await uploadController.saveVideoInformationToSupabaseDatabase(
        artistSongName: title,
        audioTrackName: result.audioTrackName,
        descriptionTags: description,
        videoFilePath: exported.path,
        context: context,
      );
    } catch (error) {
      Get.snackbar(
        "Video Editing Failed",
        error is StateError ? error.message : error.toString(),
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red.shade600,
        colorText: Colors.white,
      );
    } finally {
      if (mounted) setState(() => _isPreparingVideo = false);
      if (exported != null && await exported.exists()) await exported.delete();
    }
  }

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
        IconButton(
          tooltip: 'Save draft and exit',
          onPressed: _isPreparingVideo
              ? null
              : () => _editorKey.currentState?.saveDraftAndExit(),
          icon: const Icon(Icons.save_outlined, color: Colors.white),
        ),
      ],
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
                        'Rendering your edits...',
                        style: GoogleFonts.poppins(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      );
                    }
                    if (progress < 0.15) {
                      final compressionPercent = (progress / 0.15 * 100)
                          .clamp(0, 100)
                          .round();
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
                      builder: (context, percent, _) => LinearProgressIndicator(
                        value: _isPreparingVideo
                            ? null
                            : (percent / 100).clamp(0.0, 1.0),
                        minHeight: 8,
                        borderRadius: BorderRadius.circular(8),
                        backgroundColor: Colors.white.withValues(alpha: 0.12),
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
                    videoFile: widget.videoFile,
                    draft: widget.draft,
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
