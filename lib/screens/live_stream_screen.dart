import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:get/get.dart' hide navigator;
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/services/live_signaling_service.dart';
import 'package:vibely/widgets/live_chat_panel.dart';

const _liveBackground = Color(0xFF001527);
const _liveAccent = Color(0xFFFF3E67);

Future<void> _waitForIceGathering(RTCPeerConnection peer) async {
  if (peer.iceGatheringState ==
      RTCIceGatheringState.RTCIceGatheringStateComplete) {
    return;
  }
  final complete = Completer<void>();
  peer.onIceGatheringState = (state) {
    if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
        !complete.isCompleted) {
      complete.complete();
    }
  };
  if (peer.iceGatheringState ==
      RTCIceGatheringState.RTCIceGatheringStateComplete) {
    return;
  }
  await complete.future.timeout(const Duration(seconds: 6), onTimeout: () {});
  peer.onIceGatheringState = null;
}

List<Map<String, dynamic>> _parseIceServers(dynamic raw) {
  if (raw is! List) throw StateError('The signaling server did not provide ICE servers.');
  return raw.whereType<Map>().map((server) => Map<String, dynamic>.from(server)).toList();
}

class LiveStreamHostScreen extends StatefulWidget {
  const LiveStreamHostScreen({super.key, required this.title});

  final String title;

  @override
  State<LiveStreamHostScreen> createState() => _LiveStreamHostScreenState();
}

class _LiveStreamHostScreenState extends State<LiveStreamHostScreen> {
  final RTCVideoRenderer _cameraRenderer = RTCVideoRenderer();
  late final Future<void> _rendererInitialization;
  final Map<String, RTCPeerConnection> _viewerPeers = {};
  final List<Map<String, dynamic>> _chatMessages = [];
  LiveSignalingClient? _signaling;
  StreamSubscription<Map<String, dynamic>>? _signalingSubscription;
  Completer<Map<String, dynamic>>? _joinedCompleter;
  List<Map<String, dynamic>> _iceServers = const [];
  MediaStream? _cameraStream;
  MediaStreamTrack? _cameraTrack;
  MediaStreamTrack? _microphoneTrack;
  String? _liveStreamId;
  String? _liveJoinCode;
  String? _error;
  bool _busy = true;
  bool _isLive = false;
  bool _ending = false;
  bool _microphoneEnabled = true;
  bool _cameraEnabled = true;
  bool _frontCamera = true;

  @override
  void initState() {
    super.initState();
    _rendererInitialization = _cameraRenderer.initialize();
    unawaited(_startBroadcast());
  }

  Future<void> _startBroadcast() async {
    try {
      await _rendererInitialization;
      if (!mounted || _ending) return;
      final cameraStream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': {
          'facingMode': 'user',
          'width': {'ideal': 1280},
          'height': {'ideal': 720},
        },
      });
      if (!mounted || _ending) {
        for (final track in cameraStream.getTracks()) {
          await track.stop();
        }
        return;
      }
      _cameraStream = cameraStream;
      _cameraRenderer.srcObject = cameraStream;
      final videoTracks = cameraStream.getVideoTracks();
      final audioTracks = cameraStream.getAudioTracks();
      _cameraTrack = videoTracks.isEmpty ? null : videoTracks.first;
      _microphoneTrack = audioTracks.isEmpty ? null : audioTracks.first;
      if (_cameraTrack == null || _microphoneTrack == null) {
        throw StateError('Camera and microphone are required to go live.');
      }

      final created = await SupabaseAuth.supabase.functions.invoke(
        'create-live-stream',
        body: {'title': widget.title},
      );
      final details = Map<String, dynamic>.from(created.data as Map);
      _liveStreamId = details['id'] as String?;
      _liveJoinCode = details['join_code']?.toString();
      final streamId = _liveStreamId;
      final serverUrl = dotenv.env['LIVE_SIGNALING_URL']?.trim();
      final accessToken = SupabaseAuth.supabase.auth.currentSession?.accessToken;
      if (streamId == null || streamId.isEmpty || serverUrl == null || serverUrl.isEmpty || accessToken == null) {
        throw StateError('Live signaling is not configured. Set LIVE_SIGNALING_URL and sign in again.');
      }
      final joined = Completer<Map<String, dynamic>>();
      _joinedCompleter = joined;
      _signaling = await LiveSignalingClient.connect(
        serverUrl: serverUrl,
        accessToken: accessToken,
        roomId: streamId,
        role: 'host',
      );
      _signalingSubscription = _signaling!.messages.listen(
        _handleHostSignal,
        onError: (Object error) {
          if (!joined.isCompleted) joined.completeError(error);
        },
        onDone: () {
          if (!joined.isCompleted) joined.completeError(StateError('Signaling connection closed.'));
          if (mounted && _isLive && !_ending) {
            setState(() { _isLive = false; _error = 'Connection to the live service was lost.'; });
          }
        },
      );
      final hello = await joined.future.timeout(const Duration(seconds: 15));
      _iceServers = _parseIceServers(hello['ice_servers']);
      if (!mounted || _ending) return;

      await SupabaseAuth.supabase.functions.invoke(
        'activate-live-stream',
        body: {'live_stream_id': _liveStreamId},
      );
      if (!mounted) return;
      setState(() {
        _isLive = true;
        _busy = false;
      });
    } catch (error) {
      await _cleanupPublisher(endOnServer: true);
      if (!mounted) return;
      setState(() {
        _error = _friendlyLiveError(error);
        _busy = false;
        _isLive = false;
      });
    }
  }

  String _friendlyLiveError(Object error) {
    if (error is FunctionException) {
      final details = error.details;
      if (details is Map && details['error'] is String) {
        final summary = details['error'] as String;
        final providerDetails = details['details'];
        if (providerDetails is List) {
          final messages = providerDetails
              .whereType<String>()
              .where((message) => message.trim().isNotEmpty)
              .join('\n');
          if (messages.isNotEmpty) return '$summary\n$messages';
        }
        return summary;
      }
      return 'The live service returned an error (${error.status}).';
    }
    final message = error.toString();
    if (message.contains('Permission') || message.contains('permission')) {
      return 'Allow camera and microphone access to start a live stream.';
    }
    return message
        .replaceFirst('Exception: ', '')
        .replaceFirst('Bad state: ', '');
  }

  void _receiveChat(Map<String, dynamic> message) {
    if (!mounted) return;
    setState(() {
      _chatMessages.add(message);
      if (_chatMessages.length > 100) _chatMessages.removeAt(0);
    });
  }

  void _sendChatText(String text) {
    _signaling?.send({'type': 'chat', 'kind': 'text', 'text': text});
  }

  void _sendChatSticker(String sticker) {
    _signaling?.send({'type': 'chat', 'kind': 'sticker', 'sticker': sticker});
  }

  Future<void> _shareLive() async {
    final joinCode = _liveJoinCode;
    if (joinCode == null || joinCode.isEmpty) return;
    await SharePlus.instance.share(
      ShareParams(
        text: "I'm live on LinkUp: ${widget.title}\n"
            'Open Upload, tap “Join by code,” and enter: $joinCode',
      ),
    );
  }

  void _handleHostSignal(Map<String, dynamic> message) {
    switch (message['type']) {
      case 'chat':
        _receiveChat(message);
        break;
      case 'chat_error':
        Get.snackbar('Live chat', message['error']?.toString() ?? 'Message could not be sent.');
        break;
      case 'joined':
        final completer = _joinedCompleter;
        if (completer != null && !completer.isCompleted) completer.complete(message);
        break;
      case 'viewer_joined':
        final viewerId = message['viewer_id']?.toString();
        if (viewerId != null && viewerId.isNotEmpty) unawaited(_offerToViewer(viewerId));
        break;
      case 'answer':
        final viewerId = message['viewer_id']?.toString();
        final sdp = message['sdp']?.toString();
        final peer = viewerId == null ? null : _viewerPeers[viewerId];
        if (peer != null && sdp != null && sdp.isNotEmpty) {
          unawaited(peer.setRemoteDescription(RTCSessionDescription(sdp, 'answer')));
        }
        break;
      case 'viewer_left':
        final viewerId = message['viewer_id']?.toString();
        final peer = viewerId == null ? null : _viewerPeers.remove(viewerId);
        if (peer != null) unawaited(_disposePeer(peer));
        break;
      case 'error':
        final completer = _joinedCompleter;
        final error = StateError(message['error']?.toString() ?? 'Signaling failed.');
        if (completer != null && !completer.isCompleted) {
          completer.completeError(error);
        } else if (mounted) setState(() => _error = error.message);
        break;
    }
  }

  Future<void> _offerToViewer(String viewerId) async {
    if (_viewerPeers.containsKey(viewerId) || _cameraStream == null || _ending) return;
    try {
      final peer = await createPeerConnection({'iceServers': _iceServers});
      _viewerPeers[viewerId] = peer;
      for (final track in _cameraStream!.getTracks()) {
        await peer.addTrack(track, _cameraStream!);
      }
      final offer = await peer.createOffer();
      final iceComplete = _waitForIceGathering(peer);
      await peer.setLocalDescription(offer);
      await iceComplete;
      final local = await peer.getLocalDescription();
      final sdp = local?.sdp;
      if (sdp == null || sdp.isEmpty) throw StateError('Could not prepare the camera stream.');
      _signaling?.send({'type': 'offer', 'viewer_id': viewerId, 'sdp': sdp});
    } catch (error) {
      final peer = _viewerPeers.remove(viewerId);
      if (peer != null) await _disposePeer(peer);
      if (mounted) setState(() => _error = 'Could not connect a viewer: $error');
    }
  }

  Future<void> _disposePeer(RTCPeerConnection peer) async {
    try { await peer.close(); } catch (_) {}
    try { await peer.dispose(); } catch (_) {}
  }

  Future<void> _toggleMicrophone() async {
    final track = _microphoneTrack;
    if (track == null) return;
    final next = !_microphoneEnabled;
    track.enabled = next;
    if (mounted) setState(() => _microphoneEnabled = next);
  }

  Future<void> _toggleCamera() async {
    final track = _cameraTrack;
    if (track == null) return;
    final next = !_cameraEnabled;
    track.enabled = next;
    if (mounted) setState(() => _cameraEnabled = next);
  }

  Future<void> _switchCamera() async {
    final track = _cameraTrack;
    if (track == null) return;
    try {
      await Helper.switchCamera(track);
      if (mounted) setState(() => _frontCamera = !_frontCamera);
    } catch (error) {
      Get.snackbar('Camera unavailable', error.toString());
    }
  }

  Future<void> _cleanupPublisher({required bool endOnServer}) async {
    await _signalingSubscription?.cancel();
    _signalingSubscription = null;
    final signaling = _signaling;
    _signaling = null;
    if (signaling != null) {
      try { await signaling.close(); } catch (_) {}
    }
    final stream = _cameraStream;
    _cameraStream = null;
    final peers = _viewerPeers.values.toList(growable: false);
    _viewerPeers.clear();
    final id = _liveStreamId;
    _liveStreamId = null;

    if (stream != null) {
      for (final track in stream.getTracks()) {
        try {
          await track.stop();
        } catch (_) {}
      }
    }
    try {
      _cameraRenderer.srcObject = null;
    } catch (_) {}
    for (final peer in peers) { await _disposePeer(peer); }

    if (endOnServer && id != null) {
      try {
        await SupabaseAuth.supabase.functions.invoke(
          'end-live-stream',
          body: {'live_stream_id': id},
        );
      } catch (_) {}
    }
  }

  Future<void> _finish() async {
    if (_ending) return;
    _ending = true;
    await _cleanupPublisher(endOnServer: true);
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
  }

  @override
  void dispose() {
    _ending = true;
    unawaited(_disposePublisher());
    super.dispose();
  }

  Future<void> _disposePublisher() async {
    try {
      await _rendererInitialization;
    } catch (_) {}
    await _cleanupPublisher(endOnServer: true);
    try {
      await _cameraRenderer.dispose();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _liveBackground,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
              child: Row(
                children: [
                  IconButton(
                    onPressed: _finish,
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                  ),
                  Expanded(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  if (_isLive)
                    const _LiveBadge(label: 'LIVE')
                  else if (_busy)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xFF101E31),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RTCVideoView(_cameraRenderer, mirror: _frontCamera),
                    if (_busy || _error != null)
                      ColoredBox(
                        color: Colors.black.withValues(alpha: 0.58),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_busy)
                                  const CircularProgressIndicator(
                                    color: Colors.white,
                                  ),
                                if (_error != null) ...[
                                  const Icon(
                                    Icons.error_outline_rounded,
                                    color: Colors.white,
                                    size: 36,
                                  ),
                                  const SizedBox(height: 10),
                                ],
                                const SizedBox(height: 12),
                                Text(
                                  _error ?? 'Connecting to the live service…',
                                  textAlign: TextAlign.center,
                                  style: GoogleFonts.poppins(
                                    color: Colors.white,
                                    fontSize: 14,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (_isLive)
                      const Positioned(
                        left: 14,
                        top: 14,
                        child: _LiveBadge(label: 'LIVE'),
                      ),
                    if (_isLive && _liveJoinCode != null)
                      Positioned(
                        right: 14,
                        top: 14,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.2),
                            ),
                          ),
                          child: Text(
                            'JOIN CODE  $_liveJoinCode',
                            style: GoogleFonts.poppins(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1,
                            ),
                          ),
                        ),
                      ),
                    if (_isLive)
                      Positioned(
                        left: 9,
                        right: 9,
                        bottom: 9,
                        child: LiveChatPanel(
                          messages: _chatMessages,
                          onSendText: _sendChatText,
                          onSendSticker: _sendChatSticker,
                          onShare: () => unawaited(_shareLive()),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
              child: _error != null
                  ? SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _finish,
                        icon: const Icon(Icons.close_rounded),
                        label: const Text('Close'),
                      ),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _RoundControl(
                          icon: _microphoneEnabled
                              ? Icons.mic_rounded
                              : Icons.mic_off_rounded,
                          label: _microphoneEnabled ? 'Mute' : 'Unmute',
                          onTap: _toggleMicrophone,
                        ),
                        _RoundControl(
                          icon: _cameraEnabled
                              ? Icons.videocam_rounded
                              : Icons.videocam_off_rounded,
                          label: _cameraEnabled ? 'Camera off' : 'Camera on',
                          onTap: _toggleCamera,
                        ),
                        _RoundControl(
                          icon: Icons.cameraswitch_rounded,
                          label: 'Flip',
                          onTap: _switchCamera,
                        ),
                        _RoundControl(
                          icon: Icons.call_end_rounded,
                          label: 'End live',
                          onTap: _finish,
                          destructive: true,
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

class LiveStreamViewerScreen extends StatefulWidget {
  const LiveStreamViewerScreen({super.key, required this.stream});

  final Map<String, dynamic> stream;

  @override
  State<LiveStreamViewerScreen> createState() => _LiveStreamViewerScreenState();
}

class _LiveStreamViewerScreenState extends State<LiveStreamViewerScreen> {
  final RTCVideoRenderer _viewerRenderer = RTCVideoRenderer();
  late final Future<void> _rendererInitialization;
  RTCPeerConnection? _peer;
  final List<Map<String, dynamic>> _chatMessages = [];
  LiveSignalingClient? _signaling;
  StreamSubscription<Map<String, dynamic>>? _signalingSubscription;
  Completer<void>? _joinedCompleter;
  final Completer<void> _connectedCompleter = Completer<void>();
  List<Map<String, dynamic>> _iceServers = const [];
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _rendererInitialization = _viewerRenderer.initialize();
    unawaited(_startWatching());
  }

  Future<void> _startWatching() async {
    try {
      await _rendererInitialization;
      if (!mounted) return;
      final signalingUrl = dotenv.env['LIVE_SIGNALING_URL']?.trim();
      final accessToken = SupabaseAuth.supabase.auth.currentSession?.accessToken;
      final streamId = widget.stream['id']?.toString();
      if (signalingUrl == null || signalingUrl.isEmpty || accessToken == null || streamId == null || streamId.isEmpty) {
        throw StateError('Live signaling is not configured.');
      }
      final joined = Completer<void>();
      _joinedCompleter = joined;
      _signaling = await LiveSignalingClient.connect(
        serverUrl: signalingUrl,
        accessToken: accessToken,
        roomId: streamId,
        role: 'viewer',
      );
      _signalingSubscription = _signaling!.messages.listen(
        _handleViewerSignal,
        onError: (Object error) {
          if (!joined.isCompleted) joined.completeError(error);
          if (!_connectedCompleter.isCompleted) _connectedCompleter.completeError(error);
        },
        onDone: () {
          if (!joined.isCompleted) joined.completeError(StateError('Signaling connection closed.'));
          if (!_connectedCompleter.isCompleted) _connectedCompleter.completeError(StateError('The creator disconnected.'));
          if (mounted) setState(() => _error = 'The live connection was lost.');
        },
      );
      await joined.future.timeout(const Duration(seconds: 15));
      _signaling!.send({'type': 'ready'});
      await _connectedCompleter.future.timeout(
        const Duration(seconds: 35),
        onTimeout: () => throw StateError('Could not connect to this live stream. Try again.'),
      );
      if (mounted) setState(() => _loading = false);
    } catch (error) {
      await _cleanupViewer();
      if (!mounted) return;
      setState(() {
        _error = error.toString().replaceFirst('Bad state: ', '');
        _loading = false;
      });
    }
  }

  void _receiveChat(Map<String, dynamic> message) {
    if (!mounted) return;
    setState(() {
      _chatMessages.add(message);
      if (_chatMessages.length > 100) _chatMessages.removeAt(0);
    });
  }

  void _sendChatText(String text) {
    _signaling?.send({'type': 'chat', 'kind': 'text', 'text': text});
  }

  void _sendChatSticker(String sticker) {
    _signaling?.send({'type': 'chat', 'kind': 'sticker', 'sticker': sticker});
  }

  Future<void> _shareLive() async {
    final title = widget.stream['title']?.toString() ?? 'Live stream';
    var joinCode = widget.stream['join_code']?.toString().trim().toUpperCase() ?? '';
    if (joinCode.isEmpty) {
      final streamId = widget.stream['id']?.toString() ?? '';
      if (streamId.isEmpty) return;
      try {
        final row = await SupabaseAuth.supabase
            .from('live_streams')
            .select('join_code')
            .eq('id', streamId)
            .eq('status', 'live')
            .maybeSingle();
        joinCode = row?['join_code']?.toString().trim().toUpperCase() ?? '';
      } catch (_) {}
    }
    if (joinCode.isEmpty) {
      Get.snackbar('Invite unavailable', 'This live has no join code.');
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        text: 'Join "$title" live on LinkUp.\n'
            'Open Upload, tap “Join by code,” and enter: $joinCode',
      ),
    );
  }

  void _handleViewerSignal(Map<String, dynamic> message) {
    switch (message['type']) {
      case 'chat':
        _receiveChat(message);
        break;
      case 'chat_error':
        Get.snackbar('Live chat', message['error']?.toString() ?? 'Message could not be sent.');
        break;
      case 'joined':
        try {
          _iceServers = _parseIceServers(message['ice_servers']);
          final joined = _joinedCompleter;
          if (joined != null && !joined.isCompleted) joined.complete();
        } catch (error) {
          final joined = _joinedCompleter;
          if (joined != null && !joined.isCompleted) joined.completeError(error);
        }
        break;
      case 'offer':
        final sdp = message['sdp']?.toString();
        if (sdp != null && sdp.isNotEmpty) unawaited(_answerHostOffer(sdp));
        break;
      case 'host_left':
        if (!_connectedCompleter.isCompleted) _connectedCompleter.completeError(StateError('The creator disconnected.'));
        if (mounted) setState(() => _error = 'The creator disconnected.');
        break;
      case 'error':
        final error = StateError(message['error']?.toString() ?? 'Signaling failed.');
        final joined = _joinedCompleter;
        if (joined != null && !joined.isCompleted) joined.completeError(error);
        if (!_connectedCompleter.isCompleted) _connectedCompleter.completeError(error);
        break;
    }
  }

  Future<void> _answerHostOffer(String sdp) async {
    try {
      final peer = await createPeerConnection({'iceServers': _iceServers});
      _peer = peer;
      peer.onTrack = (event) {
        if (event.streams.isNotEmpty) _viewerRenderer.srcObject = event.streams.first;
      };
      peer.onConnectionState = (state) {
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          if (!_connectedCompleter.isCompleted) _connectedCompleter.complete();
        } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          if (!_connectedCompleter.isCompleted) {
            _connectedCompleter.completeError(StateError('Could not connect to this live stream.'));
          } else if (mounted) setState(() => _error = 'The live connection was lost.');
        }
      };
      await peer.addTransceiver(kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly));
      await peer.addTransceiver(kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly));
      await peer.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
      final answer = await peer.createAnswer();
      final iceComplete = _waitForIceGathering(peer);
      await peer.setLocalDescription(answer);
      await iceComplete;
      final local = await peer.getLocalDescription();
      final answerSdp = local?.sdp;
      if (answerSdp == null || answerSdp.isEmpty) throw StateError('Could not prepare the live connection.');
      _signaling?.send({'type': 'answer', 'sdp': answerSdp});
    } catch (error) {
      if (!_connectedCompleter.isCompleted) _connectedCompleter.completeError(error);
    }
  }

  Future<void> _cleanupViewer() async {
    await _signalingSubscription?.cancel();
    _signalingSubscription = null;
    final signaling = _signaling;
    _signaling = null;
    if (signaling != null) {
      try { await signaling.close(); } catch (_) {}
    }
    final peer = _peer;
    _peer = null;
    try {
      _viewerRenderer.srcObject = null;
    } catch (_) {}
    if (peer != null) {
      try {
        await peer.close();
        await peer.dispose();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    unawaited(_disposeViewer());
    super.dispose();
  }

  Future<void> _disposeViewer() async {
    try {
      await _rendererInitialization;
    } catch (_) {}
    await _cleanupViewer();
    try {
      await _viewerRenderer.dispose();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _liveBackground,
      appBar: AppBar(
        backgroundColor: _liveBackground,
        foregroundColor: Colors.white,
        title: Text(
          widget.stream['title']?.toString() ?? 'Live stream',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.poppins(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        actions: const [
          Padding(
            padding: EdgeInsets.only(right: 16),
            child: Center(child: _LiveBadge(label: 'LIVE')),
          ),
        ],
      ),
      body: Center(
        child: AspectRatio(
          aspectRatio: 9 / 16,
          child: Container(
            margin: const EdgeInsets.all(12),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: const Color(0xFF101E31),
              borderRadius: BorderRadius.circular(22),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                RTCVideoView(_viewerRenderer),
                if (_loading || _error != null)
                  ColoredBox(
                    color: Colors.black.withValues(alpha: 0.68),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_loading)
                              const CircularProgressIndicator(
                                color: Colors.white,
                              ),
                            if (_error != null)
                              const Icon(
                                Icons
                                    .signal_wifi_connected_no_internet_4_rounded,
                                color: Colors.white,
                                size: 36,
                              ),
                            const SizedBox(height: 14),
                            Text(
                              _error ?? 'Connecting to live stream…',
                              textAlign: TextAlign.center,
                              style: GoogleFonts.poppins(color: Colors.white),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (!_loading && _error == null)
                  Positioned(
                    left: 9,
                    right: 9,
                    bottom: 9,
                    child: LiveChatPanel(
                      messages: _chatMessages,
                      onSendText: _sendChatText,
                      onSendSticker: _sendChatSticker,
                      onShare: () => unawaited(_shareLive()),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveBadge extends StatelessWidget {
  const _LiveBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: _liveAccent,
        borderRadius: BorderRadius.circular(100),
      ),
      child: Text(
        label,
        style: GoogleFonts.poppins(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.7,
        ),
      ),
    );
  }
}

class _RoundControl extends StatelessWidget {
  const _RoundControl({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: SizedBox(
          width: 72,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: destructive
                    ? _liveAccent
                    : Colors.white.withValues(alpha: 0.12),
                child: Icon(icon, color: Colors.white),
              ),
              const SizedBox(height: 7),
              Text(
                label,
                textAlign: TextAlign.center,
                style: GoogleFonts.poppins(color: Colors.white, fontSize: 10),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
