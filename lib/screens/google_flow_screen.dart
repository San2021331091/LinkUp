import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vibely/screens/upload_form.dart';
import 'package:vibely/services/device_video_picker.dart';
import 'package:vibely/services/video_download_service.dart';

class GoogleFlowScreen extends StatefulWidget {
  const GoogleFlowScreen({super.key});

  @override
  State<GoogleFlowScreen> createState() => _GoogleFlowScreenState();
}

class _GoogleFlowScreenState extends State<GoogleFlowScreen> {
  static final Uri _flowUri = Uri.parse('https://flow.google.com/');
  InAppWebViewController? _webViewController;
  bool _importingVideo = false;

  Future<void> _handleDownloadStart(WebUri? webUri) async {
    final uri = Uri.tryParse(webUri?.toString() ?? '');
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return;
    }
    await _downloadRemoteVideo(uri);
  }

  Future<void> _downloadRemoteVideo(Uri uri) async {
    if (_importingVideo) return;
    final name = _nameFromUri(uri);
    setState(() => _importingVideo = true);
    try {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(uri.toString()),
      );
      final cookieHeader = cookies
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
      final saved = await VideoDownloadService.instance.downloadUrl(
        videoId: 'flow-${DateTime.now().microsecondsSinceEpoch}',
        title: name,
        url: uri.toString(),
        headers: cookieHeader.isEmpty ? null : {'Cookie': cookieHeader},
      );
      if (!mounted) return;
      await _openUploadForm(File(saved.path));
    } catch (error) {
      if (mounted) _showError('Could not download this Flow video: $error');
    } finally {
      if (mounted) setState(() => _importingVideo = false);
    }
  }

  Future<void> _handleBlobDownload(List<dynamic> arguments) async {
    if (_importingVideo || arguments.isEmpty || arguments.first is! Map) return;
    final payload = Map<String, dynamic>.from(arguments.first as Map);
    final dataUrl = payload['dataUrl'];
    if (dataUrl is! String || !dataUrl.startsWith('data:')) return;

    final comma = dataUrl.indexOf(',');
    if (comma < 0) return;
    final bytes = base64Decode(dataUrl.substring(comma + 1));
    final rawName = payload['name'] as String? ?? 'flow-video.mp4';
    final name = rawName.trim().isEmpty ? 'flow-video.mp4' : rawName;

    setState(() => _importingVideo = true);
    File? temporaryFile;
    try {
      final tempDirectory = await getTemporaryDirectory();
      temporaryFile = File(
        '${tempDirectory.path}${Platform.pathSeparator}'
        'flow_${DateTime.now().microsecondsSinceEpoch}_${_safeFileName(name)}',
      );
      await temporaryFile.writeAsBytes(bytes, flush: true);
      final saved = await VideoDownloadService.instance.saveLocalFile(
        temporaryFile,
        title: name,
        sourceUrl: 'Google Flow export',
      );
      if (!mounted) return;
      await _openUploadForm(File(saved.path));
    } catch (error) {
      if (mounted) _showError('Could not import this Flow video: $error');
    } finally {
      if (temporaryFile != null && await temporaryFile.exists()) {
        await temporaryFile.delete();
      }
      if (mounted) setState(() => _importingVideo = false);
    }
  }

  Future<void> _openUploadForm(File file) async {
    await Get.to(
      () => UploadForm(videoFile: file, videoPath: file.path),
    );
  }

  Future<void> _pickDownloadedVideo() async {
    try {
      final file = await DeviceVideoPicker().pickFromStorage();
      if (file != null && mounted) await _openUploadForm(file);
    } catch (error) {
      if (mounted) _showError('Could not open device storage: $error');
    }
  }

  String _nameFromUri(Uri uri) {
    final lastSegment = uri.pathSegments.isEmpty
        ? ''
        : uri.pathSegments.last;
    final hasVideoExtension =
        RegExp(r'\.(mp4|m4v|mov|webm)$', caseSensitive: false)
            .hasMatch(lastSegment);
    return hasVideoExtension ? lastSegment : 'Google Flow video.mp4';
  }

  String _safeFileName(String value) =>
      value.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  Future<void> _installBlobDownloadHook() async {
    await _webViewController?.evaluateJavascript(
      source: r'''(() => {
        if (window.__linkupFlowDownloadHook) return;
        window.__linkupFlowDownloadHook = true;
        document.addEventListener('click', (event) => {
          const target = event.target instanceof Element ? event.target : null;
          const anchor = target?.closest('a');
          if (!anchor || !anchor.href.startsWith('blob:')) return;
          event.preventDefault();
          event.stopImmediatePropagation();
          fetch(anchor.href).then((response) => response.blob()).then((blob) => {
            const reader = new FileReader();
            reader.onloadend = () => {
              window.flutter_inappwebview.callHandler('linkupFlowDownload', {
                name: anchor.download || 'flow-video.mp4',
                dataUrl: reader.result
              });
            };
            reader.readAsDataURL(blob);
          });
        }, true);
      })();''',
    );
  }

  void _showError(String message) {
    Get.snackbar(
      'Google Flow',
      message,
      snackPosition: SnackPosition.BOTTOM,
      backgroundColor: const Color(0xFF172443),
      colorText: Colors.white,
      margin: const EdgeInsets.all(16),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF081226),
      appBar: AppBar(
        backgroundColor: const Color(0xFF081226),
        title: const Text('Google Flow'),
        actions: [
          IconButton(
            tooltip: 'Import a downloaded video',
            onPressed: _pickDownloadedVideo,
            icon: const Icon(Icons.folder_open_rounded),
          ),
        ],
      ),
      body: Stack(
        children: [
          InAppWebView(
            initialUrlRequest: URLRequest(url: WebUri(_flowUri.toString())),
            initialSettings: InAppWebViewSettings(
              javaScriptEnabled: true,
              domStorageEnabled: true,
              thirdPartyCookiesEnabled: true,
              useOnDownloadStart: true,
            ),
            onWebViewCreated: (controller) {
              _webViewController = controller;
              controller.addJavaScriptHandler(
                handlerName: 'linkupFlowDownload',
                callback: _handleBlobDownload,
              );
            },
            onLoadStop: (controller, url) => _installBlobDownloadHook(),
            onDownloadStartRequest: (controller, request) =>
                _handleDownloadStart(request.url),
          ),
          if (_importingVideo)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.65),
                child: const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: Colors.white),
                      SizedBox(height: 14),
                      Text(
                        'Saving video and opening upload…',
                        style: TextStyle(color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
