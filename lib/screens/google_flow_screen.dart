import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vibely/screens/upload_form.dart';
import 'package:vibely/services/device_video_picker.dart';
import 'package:vibely/services/video_download_service.dart';

/// External AI video site opened inside LinkUp (Google Flow,
/// Infinall AI, idea.ai, Raphael AI): generate there, download,
/// the video saves to LinkUp Downloads and opens in upload form.
class GoogleFlowScreen extends StatefulWidget {
  const GoogleFlowScreen({
    super.key,
    this.name = 'Google Flow',
    this.url = 'https://flow.google.com/',
    this.hosts = const ['flow.google.com', 'labs.google'],
  });

  final String name;
  final String url;
  final List<String> hosts;

  static const infinall = GoogleFlowScreen(
    name: 'Infinall AI',
    url: 'https://infinall.ai/',
    hosts: ['infinall.ai'],
  );
  static const idea = GoogleFlowScreen(
    name: 'idea.ai',
    url: 'https://www.idea.ai/ai-video-generator',
    hosts: ['idea.ai'],
  );
  static const raphael = GoogleFlowScreen(
    name: 'Raphael AI',
    url: 'https://raphael.app/ai-video-generator',
    hosts: ['raphael.app'],
  );
  // Daily-reset free credits (checked 2026-12-26).
  static const dreamina = GoogleFlowScreen(
    name: 'Dreamina',
    url: 'https://dreamina.capcut.com/tools/ai-video-generator',
    hosts: ['capcut.com'],
  );
  static const leonardo = GoogleFlowScreen(
    name: 'Leonardo AI',
    url: 'https://leonardo.ai/',
    hosts: ['leonardo.ai'],
  );
  static const pixverse = GoogleFlowScreen(
    name: 'PixVerse',
    url: 'https://app.pixverse.ai/',
    hosts: ['pixverse.ai'],
  );
  static const vidu = GoogleFlowScreen(
    name: 'Vidu',
    url: 'https://www.vidu.com/',
    hosts: ['vidu.com'],
  );
  static const krea = GoogleFlowScreen(
    name: 'Krea',
    url: 'https://www.krea.ai/',
    hosts: ['krea.ai'],
  );

  @override
  State<GoogleFlowScreen> createState() => _GoogleFlowScreenState();
}

class _GoogleFlowScreenState extends State<GoogleFlowScreen> {
  Uri get _flowUri => Uri.parse(widget.url);
  String get _name => widget.name;
  String get _defaultFileName => '$_name video.mp4';
  static const _maxFlowBytes = 250 * 1024 * 1024;
  final String _bridgeKey = base64UrlEncode(
    List<int>.generate(16, (_) => _random.nextInt(256)),
  );
  static final _random = Random.secure();
  InAppWebViewController? _webViewController;
  File? _blobFile;
  IOSink? _blobSink;
  int _blobBytes = 0;
  int _blobExpected = 0;
  String _blobName = 'flow-video.mp4';
  bool _importingVideo = false;

  bool _isFlow(Uri? uri) {
    if (uri?.scheme != 'https') return false;
    final host = uri?.host ?? '';
    return widget.hosts.any(
      (allowed) => host == allowed || host.endsWith('.$allowed'),
    );
  }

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
    await _downloadFlowUrl(uri, name);
  }

  Future<void> _downloadFlowUrl(Uri uri, String name) async {
    if (!mounted || _importingVideo) return;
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
          'Download failed. Try the site download button again.',
        );
      }
    } finally {
      if (mounted) setState(() => _importingVideo = false);
    }
  }

  Future<void> _downloadCurrentFlowVideo() async {
    final controller = _webViewController;
    if (controller == null || _importingVideo) return;

    try {
      final source = await controller.evaluateJavascript(
        source: 'window.linkupGetCurrentVideo?.() ?? null',
      );
      if (!mounted) return;
      if (source is! String || source.isEmpty) {
        _showError('Open the generated video preview, then tap this button.');
        return;
      }

      final uri = Uri.tryParse(source);
      if (uri == null) {
        _showError('Could not read the current video.'); 
      } else if (uri.scheme == 'blob') {
        final downloadName = _defaultFileName;
        await controller.evaluateJavascript(
          source:
              'window.linkupSaveFlowBlob?.(${jsonEncode(source)}, ${jsonEncode(downloadName)});',
        );
      } else if (uri.scheme == 'https') {
        await _downloadFlowUrl(uri, _nameFromUri(uri));
      } else {
        _showError(
          'This preview is protected. Use the site download button, then import the saved video.',
        );
      }
    } catch (_) {
      if (mounted) {
        _showError('Could not import the current video.'); 
      }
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
            sourceUrl: '$_name export',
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
          'Could not import this video. Try downloading the MP4 again.',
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
    return hasVideoExtension ? lastSegment : _defaultFileName;
  }

  String _safeFileName(String value) =>
      value.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  static const _flowDownloadScript = r'''(() => {
    if (window !== window.top) return;
    const hosts = __LINKUP_HOSTS__;
    const defaultName = __LINKUP_DEFAULT_NAME__;
    const isFlowPage = hosts.some(h =>
      location.hostname === h || location.hostname.endsWith('.' + h));
    const bridgeKey = __LINKUP_BRIDGE_KEY__;
    const bridge = (payload) => window.flutter_inappwebview.callHandler('linkupFlowDownload', {
      ...payload, key: bridgeKey
    });
    let downloading = false;
    window.linkupSaveFlowBlob = async (url, name) => {
      if (!isFlowPage || downloading || !url.startsWith('blob:' + location.origin + '/')) return;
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
    window.linkupGetCurrentVideo = () => {
      if (!isFlowPage) return null;
      const videos = [...document.querySelectorAll('video')].filter(video => {
        const rect = video.getBoundingClientRect();
        const style = getComputedStyle(video);
        return rect.width > 80 && rect.height > 80 && style.display !== 'none' &&
          style.visibility !== 'hidden' && (video.currentSrc || video.src);
      });
      if (!videos.length) return null;
      const playing = videos.find(video => !video.paused && !video.ended);
      const selected = playing || videos.sort((a, b) => {
        const aRect = a.getBoundingClientRect();
        const bRect = b.getBoundingClientRect();
        return (bRect.width * bRect.height) - (aRect.width * aRect.height);
      })[0];
      return selected.currentSrc || selected.src || null;
    };
    window.open = function (url, ...args) {
      if (typeof url === 'string' && url.startsWith('blob:')) {
        window.linkupSaveFlowBlob(url, defaultName);
        return null;
      }
      if (typeof url === 'string' && url.length > 0) {
        window.location.assign(new URL(url, location.href).href);
      }
      return null;
    };
    const intercept = (anchor) => {
      if (!isFlowPage || !anchor?.href?.startsWith('blob:')) return false;
      window.linkupSaveFlowBlob(anchor.href, anchor.download || defaultName);
      return true;
    };
    const click = HTMLAnchorElement.prototype.click;
    HTMLAnchorElement.prototype.click = function () {
      if (!intercept(this)) click.call(this);
    };
    document.addEventListener('click', (event) => {
      const anchor = event.target instanceof Element ? event.target.closest('a') : null;
      if (intercept(anchor)) {
        event.preventDefault();
      } else if (anchor?.target === '_blank' && anchor.href) {
        event.preventDefault();
        window.location.assign(anchor.href);
      }
    }, true);
  })();''';

  void _showError(String message) {
    Get.snackbar(
      _name,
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
        title: Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis),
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
              useShouldOverrideUrlLoading: true,
              supportMultipleWindows: false,
            ),
            initialUserScripts: UnmodifiableListView([
              UserScript(
                source: _flowDownloadScript
                    .replaceFirst(
                      '__LINKUP_BRIDGE_KEY__',
                      jsonEncode(_bridgeKey),
                    )
                    .replaceFirst(
                      '__LINKUP_HOSTS__',
                      jsonEncode(widget.hosts),
                    )
                    .replaceFirst(
                      '__LINKUP_DEFAULT_NAME__',
                      jsonEncode(_defaultFileName),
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
            onDownloadStartRequest: (controller, request) =>
                _handleDownloadStart(request),
            shouldOverrideUrlLoading: (controller, action) async {
              final scheme = action.request.url?.scheme;
              if (scheme == null ||
                  scheme == 'http' ||
                  scheme == 'https' ||
                  scheme == 'blob' ||
                  scheme == 'about') {
                return NavigationActionPolicy.ALLOW;
              }
              return NavigationActionPolicy.CANCEL;
            },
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
