import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:get/get.dart' hide navigator;
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/authentication/supabase_auth.dart';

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

class LiveStreamHostScreen extends StatefulWidget {
  const LiveStreamHostScreen({super.key, required this.title});

  final String title;

  @override
  State<LiveStreamHostScreen> createState() => _LiveStreamHostScreenState();
}

class _LiveStreamHostScreenState extends State<LiveStreamHostScreen> {
  final RTCVideoRenderer _cameraRenderer = RTCVideoRenderer();
  final Dio _http = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 18),
    ),
  );
  late final Future<void> _rendererInitialization;
  RTCPeerConnection? _peer;
  MediaStream? _cameraStream;
  MediaStreamTrack? _cameraTrack;
  MediaStreamTrack? _microphoneTrack;
  String? _liveStreamId;
  String? _publishResourceUrl;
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

      final peer = await createPeerConnection({
        'iceServers': [
          {'urls': 'stun:stun.l.google.com:19302'},
        ],
      });
      if (!mounted || _ending) {
        await peer.close();
        await peer.dispose();
        return;
      }
      _peer = peer;
      final connected = Completer<void>();
      peer.onConnectionState = (state) {
        if (!mounted || _ending) return;
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected &&
            !connected.isCompleted) {
          connected.complete();
        } else if (state ==
            RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          if (!connected.isCompleted) {
            connected.complete();
          } else if (_isLive) {
            _cleanupPublisher(endOnServer: true);
            setState(() {
              _isLive = false;
              _error = 'Connection to the live service was lost.';
            });
          }
        }
      };
      for (final track in cameraStream.getTracks()) {
        await peer.addTrack(track, cameraStream);
      }

      final offer = await peer.createOffer();
      final iceComplete = _waitForIceGathering(peer);
      await peer.setLocalDescription(offer);
      await iceComplete;
      final localDescription = await peer.getLocalDescription();
      final sdp = localDescription?.sdp;
      if (sdp == null || sdp.isEmpty) {
        throw StateError('Could not prepare the camera stream.');
      }

      final created = await SupabaseAuth.supabase.functions.invoke(
        'create-live-stream',
        body: {'title': widget.title},
      );
      final details = Map<String, dynamic>.from(created.data as Map);
      _liveStreamId = details['id'] as String?;
      final publishUrl = details['publish_url'] as String?;
      if (!mounted || _ending) {
        await _cleanupPublisher(endOnServer: true);
        return;
      }
      if (_liveStreamId == null || publishUrl == null) {
        throw StateError(
          'The live service returned incomplete stream details.',
        );
      }

      final publishResponse = await _http.post<String>(
        publishUrl,
        data: sdp,
        options: Options(
          contentType: 'application/sdp',
          responseType: ResponseType.plain,
          headers: const {'Accept': 'application/sdp'},
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      final answerSdp = publishResponse.data;
      if ((publishResponse.statusCode ?? 500) >= 300 ||
          answerSdp == null ||
          answerSdp.isEmpty) {
        throw StateError('The live service rejected the camera connection.');
      }
      final resourceLocation = publishResponse.headers.value('location');
      if (resourceLocation != null) {
        _publishResourceUrl = Uri.parse(
          publishUrl,
        ).resolve(resourceLocation).toString();
      }
      await peer.setRemoteDescription(
        RTCSessionDescription(answerSdp, 'answer'),
      );
      if (!mounted || _ending) {
        await _cleanupPublisher(endOnServer: true);
        return;
      }
      await connected.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () => throw StateError(
          'The live connection timed out. Check your network and retry.',
        ),
      );
      if (!mounted || _ending) return;
      if (peer.connectionState !=
          RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        throw StateError('Could not connect to the live service.');
      }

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
    if (error is DioException) {
      return 'Could not reach the live video provider. Check your connection and retry.';
    }
    final message = error.toString();
    if (message.contains('Permission') || message.contains('permission')) {
      return 'Allow camera and microphone access to start a live stream.';
    }
    return message
        .replaceFirst('Exception: ', '')
        .replaceFirst('Bad state: ', '');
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
    final publishResource = _publishResourceUrl;
    _publishResourceUrl = null;
    final stream = _cameraStream;
    _cameraStream = null;
    final peer = _peer;
    _peer = null;
    final id = _liveStreamId;
    _liveStreamId = null;

    if (publishResource != null) {
      try {
        await _http
            .delete<void>(publishResource)
            .timeout(const Duration(seconds: 4));
      } catch (_) {}
    }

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
    if (peer != null) {
      try {
        await peer.close();
        await peer.dispose();
      } catch (_) {}
    }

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
  final Dio _http = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 18),
    ),
  );
  late final Future<void> _rendererInitialization;
  RTCPeerConnection? _peer;
  String? _watchResourceUrl;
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
      final playbackUrl = widget.stream['playback_url'] as String?;
      if (playbackUrl == null || !playbackUrl.startsWith('https://')) {
        throw StateError('This live stream is unavailable.');
      }

      final peer = await createPeerConnection({
        'iceServers': [
          {'urls': 'stun:stun.l.google.com:19302'},
        ],
      });
      if (!mounted) {
        await peer.close();
        await peer.dispose();
        return;
      }
      _peer = peer;
      peer.onTrack = (event) {
        if (event.streams.isNotEmpty) {
          _viewerRenderer.srcObject = event.streams.first;
        }
      };
      await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      final offer = await peer.createOffer();
      final iceComplete = _waitForIceGathering(peer);
      await peer.setLocalDescription(offer);
      await iceComplete;
      final localDescription = await peer.getLocalDescription();
      final sdp = localDescription?.sdp;
      if (sdp == null || sdp.isEmpty) {
        throw StateError('Could not connect to this live stream.');
      }

      final response = await _http.post<String>(
        playbackUrl,
        data: sdp,
        options: Options(
          contentType: 'application/sdp',
          responseType: ResponseType.plain,
          headers: const {'Accept': 'application/sdp'},
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      final answerSdp = response.data;
      if ((response.statusCode ?? 500) >= 300 ||
          answerSdp == null ||
          answerSdp.isEmpty) {
        throw StateError('This creator is no longer live.');
      }
      final resourceLocation = response.headers.value('location');
      if (resourceLocation != null) {
        _watchResourceUrl = Uri.parse(
          playbackUrl,
        ).resolve(resourceLocation).toString();
      }
      if (!mounted) {
        await _cleanupViewer();
        return;
      }
      await peer.setRemoteDescription(
        RTCSessionDescription(answerSdp, 'answer'),
      );
      final connected = Completer<bool>();
      peer.onConnectionState = (state) {
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          if (!connected.isCompleted) connected.complete(true);
        } else if (state ==
            RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          if (!connected.isCompleted) {
            connected.complete(false);
          } else if (mounted) {
            setState(() => _error = 'The live connection was lost.');
          }
        }
      };
      if (peer.connectionState ==
              RTCPeerConnectionState.RTCPeerConnectionStateConnected &&
          !connected.isCompleted) {
        connected.complete(true);
      }
      if (!await connected.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () => false,
      )) {
        throw StateError('Could not connect to this live stream. Try again.');
      }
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

  Future<void> _cleanupViewer() async {
    final watchResource = _watchResourceUrl;
    _watchResourceUrl = null;
    final peer = _peer;
    _peer = null;
    try {
      _viewerRenderer.srcObject = null;
    } catch (_) {}
    if (watchResource != null) {
      try {
        await _http
            .delete<void>(watchResource)
            .timeout(const Duration(seconds: 4));
      } catch (_) {}
    }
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
