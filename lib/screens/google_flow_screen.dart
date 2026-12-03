import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';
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
  static const _maxFlowBytes = 250 * 1024 * 1024;
  final String _bridgeKey = base64UrlEncode(
    List<int>.generate(16, (_) => _random.nextInt(256)),
  );
  static final _random = Random.secure();
  InAppWebViewController? _webViewController;
  bool _needsBrowser = false;
  File? _blobFile;
  IOSink? _blobSink;
  int _blobBytes = 0;
  int _blobExpected = 0;
  String _blobName = 'flow-video.mp4';
  bool _importingVideo = false;

  bool _isFlow(Uri? uri) =>
      uri?.scheme == 'https' &&
      (uri?.host == 'flow.google.com' ||
          (uri?.host == 'labs.google' &&
              (uri?.path.contains('/flow') ?? false)));

  Future<void> _handleDownloadStart(DownloadStartRequest request) async {
    if (!_isFlow(await _webViewController?.getUrl()) ||
        !mounted ||
        _importingVideo) {
      return;
    }
    final uri = Uri.tryParse(request.url.toString());
    if (uri == null) return;
    if (uri.scheme == 'blob') {
      await _webViewController?.evaluateJavascript(
        source:
            'window.linkupSaveFlowBlob?.(${jsonEncode(uri.toString())}, ${jsonEncode(request.suggestedFilename)})',
      );
      return;
    }
    if (uri.scheme != 'https' || !mounted) return;
    final name = request.suggestedFilename ?? _nameFromUri(uri);
    setState(() => _importingVideo = true);
    try {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(uri.toString()),
      );
      final cookieHeader = cookies
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
      final userAgent = await _webViewController?.evaluateJavascript(
        source: 'navigator.userAgent',
      );
      final saved = await VideoDownloadService.instance.downloadUrl(
        videoId: 'flow-${DateTime.now().microsecondsSinceEpoch}',
        title: name,
        url: uri.toString(),
        requireVideo: true,
        headers: {
          if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
          if (userAgent is String) 'User-Agent': userAgent,
        },
      );
      if (mounted) await _openUploadForm(File(saved.path));
    } catch (_) {
      if (mounted) {
        _showError(
          'Could not download this Flow video. Try opening Flow in your browser.',
        );
      }
    } finally {
      if (mounted) setState(() => _importingVideo = false);
    }
  }

  Future<bool> _handleBlobDownload(List<dynamic> arguments) async {
    if (!mounted || arguments.isEmpty || arguments.first is! Map) return false;
    final payload = arguments.first as Map;
    if (payload['key'] != _bridgeKey) return false;
    try {
      switch (payload['action']) {
        case 'start':
          final size = payload['size'];
          if (_importingVideo ||
              size is! int ||
              size <= 0 ||
              size > _maxFlowBytes) {
            return false;
          }
          setState(() => _importingVideo = true);
          _blobExpected = size;
          _blobBytes = 0;
          final name = payload['name'];
          _blobName = name is String && name.trim().isNotEmpty
              ? name
              : 'flow-video.mp4';
          final directory = await getTemporaryDirectory();
          if (!mounted) return false;
          _blobFile = File(
            '${directory.path}/flow_${DateTime.now().microsecondsSinceEpoch}_${_safeFileName(_blobName)}',
          );
          _blobSink = _blobFile!.openWrite();
          return true;
        case 'chunk':
          final data = payload['data'];
          if (_blobSink == null || data is! String || data.length > 180000) {
            return false;
          }
          final bytes = base64Decode(data);
          _blobBytes += bytes.length;
          if (_blobBytes > _blobExpected) {
            throw const FormatException('Invalid video size.');
          }
          _blobSink!.add(bytes);
          await _blobSink!.flush();
          return true;
        case 'finish':
          final file = _blobFile;
          if (file == null || _blobBytes != _blobExpected) {
            throw const FormatException('The video download was incomplete.');
          }
          await _blobSink?.close();
          _blobSink = null;
          final saved = await VideoDownloadService.instance.saveLocalFile(
            file,
            title: _blobName,
            sourceUrl: 'Google Flow export',
          );
          await _cleanBlob();
          if (mounted) {
            await _openUploadForm(File(saved.path));
            if (mounted) setState(() => _importingVideo = false);
          }
          return true;
        case 'error':
          throw const FormatException('The video could not be downloaded.');
      }
    } catch (_) {
      await _cleanBlob();
      if (mounted) {
        setState(() => _importingVideo = false);
        _showError(
          'Could not import this Flow video. Try downloading MP4 in your browser.',
        );
      }
    }
    return false;
  }

  Future<void> _cleanBlob() async {
    final sink = _blobSink;
    final file = _blobFile;
    _blobSink = null;
    _blobFile = null;
    try {
      await sink?.close();
    } finally {
      if (file != null && await file.exists()) await file.delete();
    }
  }

  @override
  void dispose() {
    _cleanBlob();
    super.dispose();
  }

  Future<void> _openUploadForm(File file) async {
    await Get.to(() => UploadForm(videoFile: file, videoPath: file.path));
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
    final lastSegment = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
    final hasVideoExtension = RegExp(
      r'\.(mp4|m4v|mov|webm)$',
      caseSensitive: false,
    ).hasMatch(lastSegment);
    return hasVideoExtension ? lastSegment : 'Google Flow video.mp4';
  }

  String _safeFileName(String value) =>
      value.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  static const _flowDownloadScript = r'''(() => {
    if (window !== window.top || (location.hostname !== 'flow.google.com' &&
        !(location.hostname === 'labs.google' && location.pathname.includes('/flow')))) return;
    const bridgeKey = __LINKUP_BRIDGE_KEY__;
    const bridge = (payload) => window.flutter_inappwebview.callHandler('linkupFlowDownload', {
      ...payload, key: bridgeKey
    });
    let downloading = false;
    window.linkupSaveFlowBlob = async (url, name) => {
      if (downloading || !url.startsWith('blob:' + location.origin + '/')) return;
      downloading = true;
      try {
        const response = await fetch(url);
        const blob = await response.blob();
        if (blob.type && !blob.type.startsWith('video/') &&
            blob.type !== 'application/octet-stream') throw new Error('Expected video');
        if (!await bridge({action: 'start', size: blob.size, name})) throw new Error('Download unavailable');
        for (let offset = 0; offset < blob.size; offset += 128 * 1024) {
          const data = await new Promise((resolve, reject) => {
            const reader = new FileReader();
            reader.onload = () => resolve(reader.result.split(',')[1]);
            reader.onerror = reject;
            reader.readAsDataURL(blob.slice(offset, offset + 128 * 1024));
          });
          if (!await bridge({action: 'chunk', data})) throw new Error('Download interrupted');
        }
        await bridge({action: 'finish'});
      } catch (_) {
        await bridge({action: 'error'});
      } finally {
        downloading = false;
      }
    };
    const intercept = (anchor) => {
      if (!anchor?.hasAttribute('download') || !anchor.href.startsWith('blob:')) return false;
      window.linkupSaveFlowBlob(anchor.href, anchor.download);
      return true;
    };
    const click = HTMLAnchorElement.prototype.click;
    HTMLAnchorElement.prototype.click = function () {
      if (!intercept(this)) click.call(this);
    };
    document.addEventListener('click', (event) => {
      if (intercept(event.target instanceof Element ? event.target.closest('a') : null)) {
        event.preventDefault();
      }
    }, true);
  })();''';

  Future<void> _openBrowser() async {
    if (!await launchUrl(_flowUri, mode: LaunchMode.externalApplication) &&
        mounted) {
      _showError('Could not open Google Flow in your browser.');
    }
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
            tooltip: 'Open in browser to sign in or download',
            onPressed: _openBrowser,
            icon: const Icon(Icons.open_in_browser),
          ),
          IconButton(
            tooltip: 'Import a downloaded video',
            onPressed: _importingVideo ? null : _pickDownloadedVideo,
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
            initialUserScripts: UnmodifiableListView([
              UserScript(
                source: _flowDownloadScript.replaceFirst(
                  '__LINKUP_BRIDGE_KEY__',
                  jsonEncode(_bridgeKey),
                ),
                injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                forMainFrameOnly: true,
              ),
            ]),
            onWebViewCreated: (controller) {
              _webViewController = controller;
              controller.addJavaScriptHandler(
                handlerName: 'linkupFlowDownload',
                callback: _handleBlobDownload,
              );
            },
            onLoadStart: (_, url) {
              final needsBrowser = url?.host == 'accounts.google.com';
              if (needsBrowser != _needsBrowser && mounted) {
                setState(() => _needsBrowser = needsBrowser);
              }
            },
            onDownloadStartRequest: (controller, request) =>
                _handleDownloadStart(request),
          ),
          if (_needsBrowser && !_importingVideo)
            Positioned.fill(
              child: ColoredBox(
                color: const Color(0xFF081226),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Open Flow in your browser to sign in. After downloading an MP4, share it to LinkUp or import it here.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _openBrowser,
                          icon: const Icon(Icons.open_in_browser),
                          label: const Text('Open Flow in browser'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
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
