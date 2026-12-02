import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class EmbeddedWebPageScreen extends StatefulWidget {
  const EmbeddedWebPageScreen({
    super.key,
    required this.title,
    required this.url,
  });

  final String title;
  final Uri url;

  @override
  State<EmbeddedWebPageScreen> createState() => _EmbeddedWebPageScreenState();
}

class _EmbeddedWebPageScreenState extends State<EmbeddedWebPageScreen> {
  InAppWebViewController? _controller;
  int _progress = 0;
  String? _loadError;

  @override
  Widget build(BuildContext context) {
    final validUrl = widget.url.hasAuthority &&
        (widget.url.scheme == 'https' || widget.url.scheme == 'http');

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        foregroundColor: Colors.white,
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: 'Reload',
            onPressed: validUrl ? () => _controller?.reload() : null,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
        bottom: _progress < 100 && _loadError == null
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(
                  value: _progress == 0 ? null : _progress / 100,
                  minHeight: 2,
                  color: const Color(0xFF5CE0B5),
                  backgroundColor: Colors.white12,
                ),
              )
            : null,
      ),
      body: !validUrl
          ? const _WebPageMessage(
              icon: Icons.link_off_rounded,
              message: 'This dashboard URL is invalid.',
            )
          : _loadError != null
              ? _WebPageMessage(
                  icon: Icons.wifi_off_rounded,
                  message: _loadError!,
                  onRetry: () {
                    setState(() => _loadError = null);
                    _controller?.reload();
                  },
                )
              : InAppWebView(
                  initialUrlRequest: URLRequest(
                    url: WebUri(widget.url.toString()),
                  ),
                  initialSettings: InAppWebViewSettings(
                    javaScriptEnabled: true,
                    domStorageEnabled: true,
                    thirdPartyCookiesEnabled: true,
                  ),
                  onWebViewCreated: (controller) => _controller = controller,
                  onProgressChanged: (controller, progress) {
                    if (mounted) setState(() => _progress = progress);
                  },
                  onLoadStart: (controller, url) {
                    if (mounted) {
                      setState(() {
                        _loadError = null;
                        _progress = 0;
                      });
                    }
                  },
                  onLoadStop: (controller, url) {
                    if (mounted) setState(() => _progress = 100);
                  },
                  onReceivedError: (controller, request, error) {
                    if (request.isForMainFrame == true && mounted) {
                      setState(() {
                        _loadError = 'Could not load this page. Check your connection and try again.';
                      });
                    }
                  },
                ),
    );
  }
}

class _WebPageMessage extends StatelessWidget {
  const _WebPageMessage({
    required this.icon,
    required this.message,
    this.onRetry,
  });

  final IconData icon;
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white54, size: 42),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Try again'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
