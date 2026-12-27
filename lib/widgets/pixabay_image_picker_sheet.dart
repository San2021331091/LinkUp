import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vibely/services/linkup_api_service.dart';

/// Pixabay stock-image picker for the video editor (overlay or
/// background). Popular images load as soon as it opens; tapping one
/// downloads it and returns the local file.
class PixabayImagePickerSheet extends StatefulWidget {
  const PixabayImagePickerSheet({super.key, required this.title});

  final String title;

  @override
  State<PixabayImagePickerSheet> createState() =>
      _PixabayImagePickerSheetState();
}

class _PixabayImagePickerSheetState extends State<PixabayImagePickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _images = const [];
  String? _error;
  String? _busyId;
  bool _loading = false;
  Timer? _debounce;

  /// Live search: results update as letters are typed.
  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      if (value.trim().isEmpty) {
        unawaited(_search(trending: true));
      } else if (value.trim().length >= 2) {
        unawaited(_search());
      }
    });
  }

  @override
  void initState() {
    super.initState();
    unawaited(_search(trending: true));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _search({bool trending = false}) async {
    final query = trending ? '' : _searchController.text.trim();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await LinkUpApiService().get(
        '/v1/music/pixabay',
        queryParameters: {'q': query},
      );
      final raw = result['images'];
      final images = raw is List
          ? raw.whereType<Map>().map(Map<String, dynamic>.from).toList()
          : <Map<String, dynamic>>[];
      if (!mounted) return;
      setState(() {
        _images = images;
        if (images.isEmpty) _error = 'No LinkUp images matched.';
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Could not load LinkUp images: $error');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _looksLikeImage(List<int> bytes) {
    if (bytes.length < 12) return false;
    final jpeg = bytes[0] == 0xff && bytes[1] == 0xd8;
    final png = bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4e;
    final webp =
        String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
        String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP';
    final gif = String.fromCharCodes(bytes.sublist(0, 3)) == 'GIF';
    final bmp = bytes[0] == 0x42 && bytes[1] == 0x4d;
    return jpeg || png || webp || gif || bmp;
  }

  /// Download, verify and normalize the image before the editor sees it.
  /// A CDN can return WebP/CMYK/oversized data under a .jpg name; handing
  /// that straight to the native exporter is what surfaced as a raw
  /// platform exception. The editor only ever receives a plain PNG,
  /// at most 1280px on its longest side.
  Future<File> _downloadNormalized(String url, Object? id) async {
    final response = await Dio().get<List<int>>(
      url,
      options: Options(
        responseType: ResponseType.bytes,
        followRedirects: true,
        validateStatus: (status) => status == 200,
      ),
    );
    final bytes = response.data;
    if (bytes == null || bytes.isEmpty || !_looksLikeImage(bytes)) {
      throw StateError('This image could not be downloaded. Try another.');
    }
    final descriptor = await ui.ImageDescriptor.encoded(
      await ui.ImmutableBuffer.fromUint8List(Uint8List.fromList(bytes)),
    );
    try {
      if (descriptor.width <= 0 || descriptor.height <= 0) {
        throw StateError('This image could not be read. Try another.');
      }
      final scale = math.min(
        1.0,
        1280 / math.max(descriptor.width, descriptor.height),
      );
      final codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          final png = await frame.image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          if (png == null) {
            throw StateError('This image could not be prepared.');
          }
          final directory = await getTemporaryDirectory();
          final file = File(
            '${directory.path}${Platform.pathSeparator}'
            'linkup_image_${id}_${DateTime.now().millisecondsSinceEpoch}.png',
          );
          await file.writeAsBytes(
            png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
            flush: true,
          );
          return file;
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  }

  Future<void> _pick(Map<String, dynamic> image) async {
    final url = image['image_url']?.toString() ?? '';
    if (url.isEmpty) return;
    setState(() => _busyId = image['id']?.toString());
    try {
      final file = await _downloadNormalized(url, image['id']);
      if (mounted) Navigator.of(context).pop(file);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is StateError
                  ? error.message
                  : 'Could not download this image. Try another.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.72,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.title,
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Free stock photos from LinkUp Images. Tap one to use it.',
                style: GoogleFonts.poppins(
                  color: const Color(0xFFBAC7DF),
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      textInputAction: TextInputAction.search,
                      onChanged: _onSearchChanged,
                      onSubmitted: (_) => _search(),
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Search LinkUp Image',
                        prefixIcon: const Icon(Icons.search_rounded),
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.07),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  IconButton.filled(
                    onPressed: _loading ? null : _search,
                    icon: const Icon(Icons.search_rounded),
                    tooltip: 'Search images',
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Expanded(
                child: _loading
                    ? const Center(
                        child: CircularProgressIndicator(color: Colors.white),
                      )
                    : _images.isEmpty
                    ? Center(
                        child: Text(
                          _error ?? 'Search LinkUp Image to discover photos.',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.poppins(
                            color: const Color(0xFFBAC7DF),
                            fontSize: 13,
                          ),
                        ),
                      )
                    : GridView.builder(
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 3,
                              crossAxisSpacing: 8,
                              mainAxisSpacing: 8,
                            ),
                        itemCount: _images.length,
                        itemBuilder: (context, index) {
                          final image = _images[index];
                          final preview =
                              image['preview_url']?.toString() ?? '';
                          final busy = _busyId == image['id']?.toString();
                          return GestureDetector(
                            onTap: _busyId == null ? () => _pick(image) : null,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Image.network(
                                    preview,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => const ColoredBox(
                                      color: Color(0xFF243D78),
                                      child: Icon(
                                        Icons.image_outlined,
                                        color: Colors.white70,
                                      ),
                                    ),
                                  ),
                                  if (busy)
                                    const ColoredBox(
                                      color: Colors.black54,
                                      child: Center(
                                        child: CircularProgressIndicator(
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
