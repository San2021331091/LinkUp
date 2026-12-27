import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:vibely/controller/status_controller.dart';
import 'package:vibely/screens/status_screen.dart';
import 'package:vibely/screens/upload_form.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/services/linkup_ai_service.dart';
import 'package:vibely/services/linkup_api_service.dart';

enum _AiIntent { text, image, video }

class LinkUpAIView extends StatefulWidget {
  const LinkUpAIView({super.key});

  @override
  State<LinkUpAIView> createState() => _LinkUpAIViewState();
}

class _LinkUpAIViewState extends State<LinkUpAIView>
    with TickerProviderStateMixin {
  static const _legacyMemoryKey = 'linkup_ai_chat_memory_v1';

  final LinkUpAIService _aiService = LinkUpAIService();
  final TextEditingController _chatInput = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();
  final List<_ChatEntry> _chat = [];
  late final Future<void> _memoryLoadFuture;
  late final String _memoryKey;
  bool _sendingMessage = false;
  String _pendingLabel = 'Thinking...';
  // Free voice chat: speech_to_text uses the phone's built-in speech
  // recognition and flutter_tts uses the phone's built-in voice.
  // No paid voice API or package is needed.
  final SpeechToText _speech = SpeechToText();
  final FlutterTts _tts = FlutterTts();
  bool _maleVoiceReady = false;
  Map<String, String>? _maleVoice;
  bool _listening = false;
  bool _speechReady = false;
  // Voice-call mode, like talking to Muse: tap call once and a
  // full-screen call screen opens with the LinkUp AI avatar,
  // mute/unmute and end-call controls. It keeps listening after
  // every spoken reply until the call is ended.
  bool _voiceCall = false;
  // Incremented on every call start/end. Async work from an ended
  // call (greeting, AI reply, TTS, relisten) checks this and stops,
  // so End call can never be undone by a late callback.
  int _callSession = 0;
  bool _muted = false;
  bool _speaking = false;
  int _callSeconds = 0;
  Timer? _callTimer;
  // Registration name (users.name), used to greet first on a call.
  String? _registeredName;
  String? _callGreeting;
  late final AnimationController _pulseController;
  late final AnimationController _mouthController;
  Timer? _silenceTimer;
  Timer? _relistenTimer;
  bool _voiceTurnSent = false;
  bool _listenPaused = false;
  int _emptyListenRestarts = 0;
  DateTime? _lastListenEndedAt;
  double _mouthOpen = 0;

  @override
  void initState() {
    super.initState();
    final userId = SupabaseAuth.currentUserId;
    _memoryKey =
        'linkup_ai_chat_memory_v2_${userId.isEmpty ? 'guest' : userId}';
    _memoryLoadFuture = _loadMemory();
    unawaited(_loadRegisteredName());
    // Soft pulse around the avatar while listening / speaking.
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    // Lip-sync: mouth opens/closes while the AI voice is speaking.
    _mouthController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 190),
    )..repeat(reverse: true);
    _tts.setStartHandler(() {
      if (mounted) setState(() => _speaking = true);
    });
    _tts.setCompletionHandler(() {
      if (mounted) {
        setState(() {
          _speaking = false;
          _mouthOpen = 0;
        });
      }
    });
    _tts.setErrorHandler((_) {
      if (mounted) {
        setState(() {
          _speaking = false;
          _mouthOpen = 0;
        });
      }
    });
    _tts.setProgressHandler((text, start, end, word) {
      if (!mounted || !_speaking) return;
      final vowels = RegExp(
        r'[aeiouAEIOU\u0985-\u0994]',
      ).allMatches(word).length;
      setState(
        () => _mouthOpen = (0.35 + vowels * 0.18).clamp(0.35, 1.0).toDouble(),
      );
    });
  }

  @override
  void dispose() {
    _chatInput.dispose();
    _chatScrollController.dispose();
    _callTimer?.cancel();
    _silenceTimer?.cancel();
    _relistenTimer?.cancel();
    _pulseController.dispose();
    _mouthController.dispose();
    _speech.stop();
    _tts.stop();
    super.dispose();
  }

  Future<void> _toggleVoice() async {
    if (_voiceCall) {
      await _endVoiceCall();
      return;
    }
    if (_sendingMessage) return;
    _relistenTimer?.cancel();
    _emptyListenRestarts = 0;
    _callSession += 1;
    final session = _callSession;
    setState(() {
      _voiceCall = true;
      _muted = false;
      _speaking = false;
      _listenPaused = false;
      _callSeconds = 0;
      _callGreeting = null;
    });
    _callTimer?.cancel();
    _callTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _voiceCall) setState(() => _callSeconds += 1);
    });
    // LinkUp AI greets first, by the user's registration name,
    // then starts listening (see _speakReply).
    await _greetFirst(session);
  }

  String? _cleanName(Object? value) {
    if (value is! String) return null;
    final name = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty || name.startsWith('User_') || name.contains('@')) {
      return null;
    }
    return name.length > 40 ? name.substring(0, 40).trim() : name;
  }

  Future<String?> _loadRegisteredName() async {
    if (_registeredName != null) return _registeredName;
    final client = SupabaseAuth.maybeClient;
    final userId = SupabaseAuth.currentUserId;
    if (client == null || userId.isEmpty) return null;
    try {
      // The name given at registration lives in users.name.
      final row = await client
          .from('users')
          .select('name')
          .eq('uid', userId)
          .maybeSingle()
          .timeout(const Duration(seconds: 3));
      _registeredName = _cleanName(row?['name']);
    } catch (_) {
      _registeredName = null;
    }
    if (_registeredName == null) {
      final metadata = client.auth.currentUser?.userMetadata;
      _registeredName =
          _cleanName(metadata?['full_name']) ?? _cleanName(metadata?['name']);
    }
    return _registeredName;
  }

  Future<void> _greetFirst(int session) async {
    final name = await _loadRegisteredName();
    if (!_voiceCall || session != _callSession || !mounted) return;
    final greeting = name == null
        ? 'Hello! I am LinkUp AI. How can I help you today?'
        : 'Hello, $name! I am LinkUp AI. How can I help you today?';
    setState(() => _callGreeting = greeting);
    // _speakReply starts listening right after the greeting,
    // unless muted or the call was ended meanwhile.
    await _speakReply(greeting, session: session);
  }

  Future<void> _endVoiceCall() async {
    // Invalidate every async callback from this call first, then
    // close the call screen immediately. Stopping the mic/TTS is
    // fire-and-forget so a hanging platform call can never keep
    // the call screen open.
    _callSession += 1;
    _callTimer?.cancel();
    _callTimer = null;
    _silenceTimer?.cancel();
    _relistenTimer?.cancel();
    _voiceTurnSent = false;
    _emptyListenRestarts = 0;
    _mouthOpen = 0;
    _chatInput.clear();
    if (mounted) {
      setState(() {
        _voiceCall = false;
        _muted = false;
        _speaking = false;
        _listening = false;
        _listenPaused = false;
        _callSeconds = 0;
        _callGreeting = null;
      });
    } else {
      _voiceCall = false;
      _muted = false;
      _speaking = false;
      _listening = false;
    }
    unawaited(_speech.cancel().catchError((_) => false));
    unawaited(_tts.stop().catchError((_) => 0));
  }

  Future<void> _toggleMute() async {
    if (!_voiceCall) return;
    if (_listenPaused && !_muted) {
      _emptyListenRestarts = 0;
      setState(() => _listenPaused = false);
      if (!_sendingMessage && !_speaking) await _listenOnce();
      return;
    }
    if (_muted) {
      // Unmute: start listening again unless the AI is still
      // thinking or speaking, in which case _speakReply resumes
      // listening as soon as the reply finishes.
      setState(() => _muted = false);
      if (!_sendingMessage && !_speaking) await _listenOnce();
      return;
    }
    // Mute: stop the mic now and drop any half-heard words so
    // they are not sent as a message.
    _silenceTimer?.cancel();
    _relistenTimer?.cancel();
    setState(() {
      _muted = true;
      _listening = false;
      _chatInput.clear();
    });
    await _speech.stop();
  }

  String get _callDurationLabel {
    final hours = _callSeconds ~/ 3600;
    final minutes = (_callSeconds % 3600) ~/ 60;
    final seconds = _callSeconds % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
  }

  /// Send the heard words exactly once. Some phones never deliver a
  /// final speech result (only partial text), which left the call
  /// showing the transcript with no AI answer ever requested.
  void _submitVoiceTurn() {
    if (_voiceTurnSent || _sendingMessage || _muted || !_voiceCall) return;
    if (_chatInput.text.trim().isEmpty) return;
    _voiceTurnSent = true;
    _emptyListenRestarts = 0;
    _silenceTimer?.cancel();
    _relistenTimer?.cancel();
    if (mounted) setState(() => _listening = false);
    unawaited(_speech.stop());
    unawaited(_sendMessage(fromVoice: true));
  }

  /// One relisten timer only. The old code scheduled a fresh timer
  /// from every recognizer status/error event, so the microphone
  /// kept starting and closing in a loop and could stop the TTS
  /// voice before the answer was heard.
  void _scheduleRelisten([
    int attempt = 0,
    Duration delay = const Duration(milliseconds: 900),
  ]) {
    final session = _callSession;
    _relistenTimer?.cancel();
    _relistenTimer = Timer(delay, () async {
      if (!_voiceCall ||
          session != _callSession ||
          _muted ||
          _listenPaused ||
          !mounted) {
        return;
      }
      if (_sendingMessage || _speaking || _listening) {
        if (attempt < 20) {
          _scheduleRelisten(attempt + 1, const Duration(milliseconds: 700));
        }
        return;
      }
      await _listenOnce();
    });
  }

  void _onRecognizerEnded({required bool error}) {
    if (!mounted) return;
    _lastListenEndedAt = DateTime.now();
    setState(() => _listening = false);
    if (!_voiceCall || _muted || _speaking || _sendingMessage) return;
    if (_chatInput.text.trim().isNotEmpty && !_voiceTurnSent) {
      _submitVoiceTurn();
      return;
    }
    _emptyListenRestarts += 1;
    if (_emptyListenRestarts >= 3) {
      // Stop the start/close loop; the user taps Talk to resume.
      setState(() => _listenPaused = true);
      return;
    }
    _scheduleRelisten(0, Duration(milliseconds: error ? 2200 : 1400));
  }

  Future<void> _listenOnce() async {
    final session = _callSession;
    if (_listening ||
        _sendingMessage ||
        _speaking ||
        _muted ||
        _listenPaused ||
        !_voiceCall ||
        _speech.isListening) {
      return;
    }
    final endedAt = _lastListenEndedAt;
    if (endedAt != null &&
        DateTime.now().difference(endedAt) <
            const Duration(milliseconds: 900)) {
      _scheduleRelisten(0, const Duration(milliseconds: 1000));
      return;
    }
    // Never stop TTS here: a late relisten used to kill the AI
    // voice, so the answer text appeared with no sound.
    if (!_speechReady) {
      _speechReady = await _speech.initialize(
        onStatus: (status) {
          if (status == 'done' || status == 'notListening') {
            _onRecognizerEnded(error: false);
          }
        },
        onError: (_) => _onRecognizerEnded(error: true),
      );
    }
    if (!_speechReady) {
      await _endVoiceCall();
      Get.snackbar(
        'Voice not available',
        'Speech recognition is not available on this phone. '
            'Check microphone permission and Google speech services.',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: const Color(0xFF16294D),
        colorText: Colors.white,
        margin: const EdgeInsets.all(16),
      );
      return;
    }
    if (_muted ||
        _listenPaused ||
        _speaking ||
        _sendingMessage ||
        !_voiceCall ||
        session != _callSession ||
        !mounted) {
      return;
    }
    _voiceTurnSent = false;
    _silenceTimer?.cancel();
    setState(() {
      _listening = true;
      _chatInput.clear();
    });
    await _speech.listen(
      listenOptions: SpeechListenOptions(
        localeId: 'en_US',
        partialResults: true,
        listenFor: const Duration(seconds: 60),
        pauseFor: const Duration(seconds: 3),
      ),
      onResult: (result) {
        // Ignore anything heard after mute / end call.
        if (!mounted ||
            _muted ||
            !_voiceCall ||
            session != _callSession ||
            _voiceTurnSent) {
          return;
        }
        if (result.recognizedWords.trim().isNotEmpty) {
          _emptyListenRestarts = 0;
        }
        setState(() => _chatInput.text = result.recognizedWords);
        if (result.finalResult && result.recognizedWords.trim().isNotEmpty) {
          _submitVoiceTurn();
          return;
        }
        // No final result on some phones: 2.8s without new words
        // means the turn is finished, so ask the AI then.
        _silenceTimer?.cancel();
        if (result.recognizedWords.trim().isNotEmpty) {
          _silenceTimer = Timer(
            const Duration(milliseconds: 2800),
            _submitVoiceTurn,
          );
        }
      },
    );
  }

  /// Pick a male English voice on the phone. The default en-US
  /// voice is female on many phones, so scan the installed voices
  /// once and choose a male one (name/gender hints from Android
  /// Google TTS and iOS voice names), falling back to a lower
  /// pitch if the phone has no male English voice at all.
  Future<void> _useMaleVoice() async {
    // Re-apply the chosen male voice every time: calling
    // setLanguage again would reset to the default female voice.
    if (_maleVoice != null) {
      await _tts.setVoice(_maleVoice!);
      await _tts.setPitch(0.8);
      return;
    }
    await _tts.setLanguage('en-US');
    try {
      final raw = await _tts.getVoices;
      final voices = <Map<String, String>>[];
      if (raw is List) {
        for (final voice in raw) {
          if (voice is Map) {
            voices.add({
              'name': '${voice['name'] ?? ''}',
              'locale': '${voice['locale'] ?? ''}',
            });
          }
        }
      }
      const maleNames = [
        'male',
        'david',
        'mark',
        'james',
        'daniel',
        'george',
        'ryan',
        'christopher',
        'eric',
        'guy',
        'brian',
        'matthew',
        'alex',
        'fred',
        'thomas',
        'oliver',
        'arthur',
        'aaron',
        'gordon',
        'rishi',
        'x-iom',
        'x-iog',
        'x-tpd',
        'x-iob',
      ];
      const femaleNames = [
        'female',
        'samantha',
        'zira',
        'karen',
        'moira',
        'tessa',
        'fiona',
        'veena',
        'siri',
        'x-sfg',
        'x-tpf',
        'x-iob-female',
      ];
      Map<String, String>? best;
      var bestScore = -1;
      for (final voice in voices) {
        final locale = voice['locale']!.toLowerCase().replaceAll('_', '-');
        if (!locale.startsWith('en')) continue;
        final name = voice['name']!.toLowerCase();
        if (femaleNames.any(name.contains)) continue;
        var score = locale.startsWith('en-us') ? 2 : 1;
        if (maleNames.any(name.contains)) score += 10;
        if (score > bestScore) {
          bestScore = score;
          best = voice;
        }
      }
      debugPrint(
        'LinkUp AI voices: ${voices.map((v) => '${v['name']}/${v['locale']}').join(', ')}',
      );
      if (best != null && bestScore >= 10) {
        _maleVoice = best;
        await _tts.setVoice(best);
        await _tts.setPitch(0.8);
        _maleVoiceReady = true;
        debugPrint('LinkUp AI male voice: ${best['name']}');
        return;
      }
    } catch (_) {
      // Voice list unavailable; pitch fallback below still applies.
    }
    // No male English voice found on this phone: lower the pitch
    // a lot so the voice does not sound female, retry next call.
    await _tts.setPitch(0.6);
  }

  Future<void> _speakReply(String text, {int? session}) async {
    final callSession = session ?? _callSession;
    bool callAlive() => _voiceCall && callSession == _callSession && mounted;
    final spoken = text
        .split('Sources:')
        .first
        .replaceAll(RegExp(r'[*#`>]'), '')
        .replaceAll(RegExp(r'\[([^\]]+)\]\([^)]+\)'), r'$1')
        .trim();
    if (spoken.isEmpty || !callAlive()) {
      if (callAlive()) _scheduleRelisten();
      return;
    }
    // Voice call is English only: English greeting, English speech
    // recognition, English AI reply and English TTS voice.
    _relistenTimer?.cancel();
    _silenceTimer?.cancel();
    _emptyListenRestarts = 0;
    if (_listening || _speech.isListening) {
      if (mounted) setState(() => _listening = false);
      await _speech.stop();
    }
    await _useMaleVoice();
    await _tts.setSpeechRate(0.5);
    await _tts.setVolume(1);
    await _tts.setPitch(_maleVoiceReady ? 0.8 : 0.6);
    await _tts.awaitSpeakCompletion(true);
    if (mounted) {
      setState(() {
        _speaking = true;
        _mouthOpen = 0.6;
      });
    }
    try {
      // Android TTS drops very long single utterances; speak the
      // answer in sentence-sized chunks instead.
      for (final chunk in _speechChunks(spoken)) {
        if (!callAlive()) break;
        var result = await _tts.speak(chunk);
        if (result == 0) {
          // Engine was not ready; reset it once and retry the chunk.
          await _tts.stop();
          _maleVoiceReady = false;
          _maleVoice = null;
          await _useMaleVoice();
          await _tts.awaitSpeakCompletion(true);
          result = await _tts.speak(chunk);
        }
      }
    } catch (_) {
      // The reply text is already on screen; keep the call alive.
    } finally {
      if (mounted) {
        setState(() {
          _speaking = false;
          _mouthOpen = 0;
        });
      }
    }
    if (callAlive()) _scheduleRelisten();
  }

  List<String> _speechChunks(String text) {
    final sentences = text
        .split(RegExp(r'(?<=[.!?\u0964])\s+'))
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty);
    final chunks = <String>[];
    var current = '';
    for (final sentence in sentences) {
      if (sentence.length > 450) {
        if (current.isNotEmpty) chunks.add(current);
        current = '';
        var rest = sentence;
        while (rest.length > 450) {
          var cut = rest.lastIndexOf(' ', 450);
          if (cut < 100) cut = 450;
          chunks.add(rest.substring(0, cut).trim());
          rest = rest.substring(cut).trim();
        }
        if (rest.isNotEmpty) current = rest;
      } else if (current.isEmpty) {
        current = sentence;
      } else if (current.length + sentence.length + 1 <= 450) {
        current = '$current $sentence';
      } else {
        chunks.add(current);
        current = sentence;
      }
    }
    if (current.isNotEmpty) chunks.add(current);
    return chunks.isEmpty ? [text] : chunks;
  }

  Future<void> _sendMessage({bool fromVoice = false}) async {
    final callSession = _callSession;
    final message = _chatInput.text.trim();
    if (message.isEmpty || _sendingMessage) return;
    setState(() {
      _chatInput.clear();
      _sendingMessage = true;
      if (fromVoice) _callGreeting = null;
    });
    try {
      await _memoryLoadFuture;
      if (!mounted) return;
      setState(() {
        _chat.add(_ChatEntry(role: 'user', text: message));
      });
      _scrollChatToBottom();
      await _persistMemory();

      // One chat for everything, like Grok: asking for an image or a
      // video generates it right here instead of opening another screen.
      final intent = _detectIntent(message);
      if (intent != _AiIntent.text) {
        // Tell the user by voice what is happening, while the
        // generation runs in parallel.
        final generating = _generateInChat(intent, message);
        if (fromVoice && _voiceCall && callSession == _callSession) {
          await _speakReply(
            intent == _AiIntent.image
                ? 'Creating your image. Please wait a moment.'
                : 'Creating your video. This may take a little while.',
            session: callSession,
          );
        }
        await generating;
        if (fromVoice && _voiceCall && callSession == _callSession) {
          await _speakReply(
            intent == _AiIntent.image
                ? 'Here is your image.'
                : 'Here is your video.',
            session: callSession,
          );
        }
        return;
      }

      // Like Grok/Gemini: LinkUp AI answers any topic, and the
      // server searches the web by itself only when current facts
      // are needed. The app only shows the searching label; it no
      // longer searches separately (that double-searched and, when
      // it failed silently, left the model refusing current facts).
      final searching = _wantsWebSearch(message);
      if (searching) {
        setState(() => _pendingLabel = 'Searching the web...');
      }
      final recent = _chat.length <= 24
          ? List<_ChatEntry>.of(_chat)
          : _chat.sublist(_chat.length - 24);
      // Never send old error/refusal bubbles back as history: they
      // poison the next reply (a plain 'hi' repeated the refusal).
      final requestMessages = recent
          .where((entry) {
            if (entry.role != 'assistant') return true;
            final text = entry.text.toLowerCase();
            return !text.contains('returned an empty response') &&
                !text.contains('temporarily unavailable') &&
                !text.startsWith('sorry,') &&
                !text.contains('no internet connection') &&
                !text.contains('busy right now') &&
                !text.contains('cannot perform live web searches') &&
                !text.contains('not in the linkup app guide') &&
                !text.contains("don't have the current");
          })
          .map((entry) => {'role': entry.role, 'content': entry.text})
          .toList();
      if (fromVoice && requestMessages.isNotEmpty) {
        final last = requestMessages.last;
        requestMessages[requestMessages.length - 1] = {
          'role': last['role']!,
          'content':
              '${last['content']}\n\n'
              '[Voice call: reply in English only, in a short, '
              'natural spoken style. No headings, lists or links.]',
        };
      }
      // No star formatting in answers, even if the model slips.
      // Sources, when the server searched, arrive inside reply.
      // Ask the backend and, in parallel, tell the user by voice
      // that LinkUp AI is looking into it.
      final replyFuture = _aiService.chat(requestMessages);
      if (fromVoice && _voiceCall && callSession == _callSession) {
        await _speakReply(
          searching
              ? 'Let me search for that and get back to you.'
              : 'Let me think about that for a moment.',
          session: callSession,
        );
      }
      final reply = (await replyFuture)
          .replaceAll('**', '')
          .replaceAll(RegExp(r'^\s*\*\s+', multiLine: true), '- ');
      if (!mounted) return;
      setState(() => _chat.add(_ChatEntry(role: 'assistant', text: reply)));
      await _persistMemory();
      if (fromVoice && _voiceCall && callSession == _callSession) {
        await _speakReply(reply, session: callSession);
      }
    } catch (error) {
      if (!mounted) return;
      // Friendly, formatted message only: no raw exception text,
      // provider names, or HTTP log lines in the chat.
      final message = 'Sorry, ${LinkUpApiException.friendlyMessage(error)}';
      setState(() => _chat.add(_ChatEntry(role: 'assistant', text: message)));
      await _persistMemory();
      if (fromVoice && _voiceCall && callSession == _callSession) {
        await _speakReply(
          'Sorry, I could not get an answer. Please say it again.',
          session: callSession,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _sendingMessage = false;
          _pendingLabel = 'Thinking...';
        });
        _scrollChatToBottom();
      }
    }
  }

  /// Only decides the 'Searching the web...' label. The server
  /// makes the real search decision, like Grok/Gemini: search
  /// when the user asks or current facts are needed, never for
  /// normal chat or LinkUp help.
  bool _wantsWebSearch(String message) {
    final lower = message.toLowerCase();
    const phrases = [
      // Explicit request.
      'web search', 'search the web', 'search online', 'internet e',
      'internet-e', 'google koro', 'google kore', 'ওয়েব সার্চ',
      'ওয়েব সার্চ', 'ওয়েবে সার্চ', 'ইন্টারনেটে খুঁজ', 'ইন্টারনেটে সার্চ',
      'সার্চ করে দেখ', 'search kore dekho', 'search kore dao',
      'web e khujo', 'webe khujo', '/search',
      // Needs current facts.
      'today', 'আজকের', 'আজকে', 'ajker', 'latest', 'সর্বশেষ',
      'news', 'খবর', 'khabar', 'weather', 'আবহাওয়া', 'abohawa',
      'price', 'দাম কত', 'dam koto', 'score', 'স্কোর', 'match result',
      'ম্যাচের ফল', 'election', 'নির্বাচন', 'current', 'বর্তমানে',
      'এখন কত', 'ekhon koto', 'release date', 'কবে আসবে', 'kobe asbe',
      // Recent events anywhere, e.g. Bangladesh or Pakistan.
      'সাম্প্রতিক', 'samprotik', 'ঘটনা', 'ghotona', 'কী ঘটেছে',
      'কি ঘটেছে', 'ki ghoteche', 'recent event', 'what happened',
      'কী হয়েছে', 'কি হয়েছে', 'ki hoyeche', 'আপডেট', 'update ki',
      'বাংলাদেশে কী', 'বাংলাদেশে কি', 'পাকিস্তানে কী', 'পাকিস্তানে কি',
      'ভারতে কী', 'ভারতে কি', 'দেশে কী', 'দেশে কি',
      'in bangladesh', 'in pakistan', 'in india', 'happening in',
      'prime minister', 'president of', 'chief adviser', 'minister of',
      'ceo of', 'who won', 'প্রধানমন্ত্রী', 'রাষ্ট্রপতি', 'প্রধান উপদেষ্টা',
      'বর্তমান', 'এখন কে', 'ekhon ke', 'prodhan montri',
    ];
    return phrases.any(lower.contains);
  }

  /// Text, image and video live in this one chat. A message that asks
  /// to create an image or a video generates it inline; anything else
  /// is a normal chat reply. Bengali, Roman Bengali and English all work,
  /// e.g. "একটা ছবি generate করে দে" or "make a video of a sunset".
  _AiIntent _detectIntent(String message) {
    final lower = message.toLowerCase().trim();
    if (lower.startsWith('/video') || lower.startsWith('video:')) {
      return _AiIntent.video;
    }
    if (lower.startsWith('/image') || lower.startsWith('image:')) {
      return _AiIntent.image;
    }
    if (lower.startsWith('animate')) return _AiIntent.video;
    if (lower.startsWith('draw ') || lower.startsWith('আঁকো')) {
      return _AiIntent.image;
    }
    const textOnlyWords = [
      'idea',
      'ideas',
      'আইডিয়া',
      'caption',
      'ক্যাপশন',
      'script',
      'স্ক্রিপ্ট',
      'plan',
      'পরিকল্পনা',
      'suggest',
      'পরামর্শ',
      'how to',
      'কীভাবে',
      'কিভাবে',
      'money',
      'earn',
      'আয়',
    ];
    if (textOnlyWords.any(lower.contains)) return _AiIntent.text;
    const createVerbs = [
      'generate',
      'create',
      'make',
      'draw',
      'বানাও',
      'বানিয়ে',
      'বানিয়ে',
      'তৈরি',
      'করে দে',
      'করে দাও',
      'করে দেন',
      'আঁকো',
      'banaw',
      'banao',
      'baniye',
      'toiri',
      'kore de',
      'kore dao',
      'koro',
      'korun',
      'dao',
      'please',
    ];
    if (!createVerbs.any(lower.contains)) return _AiIntent.text;
    const videoWords = [
      'video',
      'ভিডিও',
      'clip',
      'ক্লিপ',
      'animation',
      'অ্যানিমেশন',
    ];
    if (videoWords.any(lower.contains)) return _AiIntent.video;
    const imageWords = [
      'image',
      'ছবি',
      'chobi',
      'picture',
      'photo',
      'ফটো',
      'poster',
      'পোস্টার',
      'wallpaper',
      'illustration',
      'drawing',
      'আঁকা',
    ];
    if (imageWords.any(lower.contains)) return _AiIntent.image;
    return _AiIntent.text;
  }

  Future<void> _generateInChat(_AiIntent intent, String message) async {
    final prompt = message
        .replaceFirst(
          RegExp(r'^\s*/(image|video)\s*', caseSensitive: false),
          '',
        )
        .replaceFirst(
          RegExp(r'^\s*(image|video)\s*:\s*', caseSensitive: false),
          '',
        )
        .trim();
    final effectivePrompt = prompt.isEmpty ? message : prompt;
    if (intent == _AiIntent.image) {
      setState(() => _pendingLabel = 'Creating your image...');
      _scrollChatToBottom();
      final generated = await _aiService.generateImage(effectivePrompt);
      final file = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'linkup_ai_${DateTime.now().microsecondsSinceEpoch}.${generated.fileExtension}',
      );
      await file.writeAsBytes(generated.bytes, flush: true);
      if (!mounted) return;
      setState(
        () => _chat.add(
          _ChatEntry(
            role: 'assistant',
            text: 'Here is your image.',
            imagePath: file.path,
          ),
        ),
      );
      await _persistMemory();
      return;
    }
    setState(() => _pendingLabel = 'Starting video generation...');
    _scrollChatToBottom();
    var project = await _aiService.generateVideo(effectivePrompt);
    for (var attempt = 0; attempt < 120; attempt += 1) {
      if (!mounted) return;
      if (project.status == 'complete') break;
      if (project.status == 'error' || project.status == 'canceled') {
        throw LinkUpAIException(
          project.error?.trim().isNotEmpty == true
              ? project.error!
              : 'LinkUp AI could not finish this video.',
        );
      }
      setState(
        () => _pendingLabel = project.status == 'queued'
            ? 'Waiting for LinkUp AI...'
            : 'Creating your video...',
      );
      await Future<void>.delayed(const Duration(seconds: 5));
      if (!mounted) return;
      project = await _aiService.getVideoStatus(project.id);
    }
    if (project.status != 'complete') {
      throw const LinkUpAIException(
        'Video generation is taking longer than expected. Please try again later.',
      );
    }
    final videoUrl = project.videoUrl;
    if (videoUrl == null || videoUrl.isEmpty) {
      throw const LinkUpAIException('LinkUp AI finished without a video file.');
    }
    if (mounted) {
      setState(() => _pendingLabel = 'Downloading your video...');
    }
    final file = await _aiService.downloadGeneratedVideo(videoUrl);
    if (!mounted) return;
    setState(
      () => _chat.add(
        _ChatEntry(
          role: 'assistant',
          text: project.silent
              ? 'Here is your video. It has no sound — add music in '
                    'the editor before uploading.'
              : 'Here is your video.',
          videoPath: file.path,
          silentVideo: project.silent,
        ),
      ),
    );
    await _persistMemory();
  }

  Future<void> _loadMemory() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved =
          preferences.getString(_memoryKey) ??
          preferences.getString(_legacyMemoryKey);
      if (saved == null) return;
      final decoded = jsonDecode(saved);
      if (decoded is! List) return;
      final entries = decoded
          .whereType<Map>()
          .map((entry) => _ChatEntry.fromJson(Map<String, dynamic>.from(entry)))
          .whereType<_ChatEntry>()
          .toList(growable: false);
      if (!mounted || _chat.isNotEmpty || entries.isEmpty) return;
      setState(() => _chat.addAll(entries));
      if (preferences.getString(_memoryKey) == null) {
        await preferences.setString(_memoryKey, saved);
        await preferences.remove(_legacyMemoryKey);
      }
      _scrollChatToBottom();
    } catch (error) {
      debugPrint('Unable to restore LinkUp AI chat memory: $error');
    }
  }

  Future<void> _persistMemory() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final start = _chat.length > 80 ? _chat.length - 80 : 0;
      await preferences.setString(
        _memoryKey,
        jsonEncode(_chat.skip(start).map((entry) => entry.toJson()).toList()),
      );
    } catch (error) {
      debugPrint('Unable to save LinkUp AI chat memory: $error');
    }
  }

  Future<void> _newChat() async {
    if (_sendingMessage) return;
    await _memoryLoadFuture;
    setState(() {
      _chat.clear();
      _chatInput.clear();
    });
    if (_chatScrollController.hasClients) _chatScrollController.jumpTo(0);
    await _persistMemory();
  }

  void _scrollChatToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_chatScrollController.hasClients) return;
      _chatScrollController.animateTo(
        _chatScrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _postImageAsStatus(File file) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final controller = Get.isRegistered<StatusController>()
        ? Get.find<StatusController>()
        : Get.put(StatusController());
    await showComposeSheet(context, controller, initialImage: file);
  }

  Future<void> _useVideoInLinkUp(File file) async {
    await Get.to(
      () => UploadForm(videoFile: file, videoPath: file.path, ownsInput: false),
    );
  }

  // Web search is automatic in every text reply, so the old tools
  // sheet (and its _searchNextMessage flag) is gone.

  @override
  Widget build(BuildContext context) {
    final connected = _aiService.isChatConfigured;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.35,
      child: Stack(
        children: [
          Scaffold(
            backgroundColor: const Color(0xFF0A1A33),
            appBar: AppBar(
              backgroundColor: const Color(0xFF0A1A33),
              foregroundColor: Colors.white,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'LinkUp AI',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
                  ),
                  Row(
                    children: [
                      Icon(
                        connected
                            ? Icons.psychology_alt_rounded
                            : Icons.wifi_off_rounded,
                        color: connected
                            ? const Color(0xFF10A37F)
                            : Colors.amberAccent,
                        size: 12,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          'Your Personal AI Assistant',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.poppins(
                            color: connected
                                ? Colors.white60
                                : Colors.amberAccent,
                            fontSize: 10,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: 'Voice call with LinkUp AI',
                  onPressed: _sendingMessage ? null : _toggleVoice,
                  icon: const Icon(Icons.call_rounded),
                ),
                IconButton(
                  tooltip: 'New chat',
                  onPressed: _sendingMessage ? null : () => _newChat(),
                  icon: const Icon(Icons.add_comment_outlined),
                ),
              ],
            ),
            body: Column(
              children: [
                if (!connected)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF332B1D),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          color: Colors.amberAccent,
                          size: 18,
                        ),
                        SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            'Sign in to use LinkUp AI and its generation tools.',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: _chat.isEmpty ? _buildWelcome() : _buildConversation(),
                ),
                SafeArea(
                  top: false,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 820),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: const Color(0xFF0F2142),
                                borderRadius: BorderRadius.circular(30),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.10),
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.35),
                                    blurRadius: 18,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  IconButton(
                                    tooltip: 'Voice call with LinkUp AI',
                                    // Web search is automatic in every reply.
                                    // This mic is free voice chat: phone speech
                                    // recognition in, phone voice out.
                                    onPressed: _sendingMessage
                                        ? null
                                        : _toggleVoice,
                                    style: IconButton.styleFrom(
                                      foregroundColor: _listening
                                          ? Colors.white
                                          : Colors.white70,
                                      backgroundColor: _listening
                                          ? const Color(0xFFB91C1C)
                                          : const Color(0xFF10A37F),
                                    ),
                                    icon: const Icon(Icons.call_rounded),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: TextField(
                                      controller: _chatInput,
                                      minLines: 1,
                                      maxLines: 5,
                                      textInputAction: TextInputAction.send,
                                      onSubmitted: (_) => _sendMessage(),
                                      style: const TextStyle(
                                        color: Colors.white,
                                      ),
                                      decoration: _inputDecoration(
                                        _listening
                                            ? 'Listening... speak now'
                                            : 'Message, or tap call to talk',
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  IconButton.filled(
                                    onPressed: _sendingMessage
                                        ? null
                                        : _sendMessage,
                                    style: IconButton.styleFrom(
                                      backgroundColor: const Color(0xFF10A37F),
                                      foregroundColor: Colors.white,
                                    ),
                                    icon: _sendingMessage
                                        ? const SizedBox(
                                            width: 20,
                                            height: 20,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.arrow_upward_rounded,
                                          ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Muse-style call popup over the chat.
          if (_voiceCall) Positioned.fill(child: _buildCallScreen()),
        ],
      ),
    );
  }

  /// Muse-like voice call screen: avatar with a soft pulse,
  /// live status and transcript, mute/unmute and end call.
  String _lastUserText() {
    for (final entry in _chat.reversed) {
      if (entry.role == 'user') return entry.text;
    }
    return _chatInput.text.trim();
  }

  Widget _buildCallScreen() {
    final status = _speaking
        ? 'Speaking...'
        : _muted
        ? 'Muted'
        : _listenPaused
        ? 'Microphone paused - tap Talk'
        : _sendingMessage
        ? _pendingLabel
        : _listening
        ? 'Listening... speak now'
        : 'Connecting...';
    final heard = _chatInput.text.trim();
    final ringColor = _muted
        ? Colors.white38
        : _speaking
        ? const Color(0xFF7DD3FC)
        : const Color(0xFF10A37F);
    // Last few question/answer turns, shown inside the popup.
    final turns = _chat.length <= 6 ? _chat : _chat.sublist(_chat.length - 6);
    // Muse-style call popup: a floating panel over the LinkUp AI
    // screen (the chat stays visible behind it), with the avatar,
    // live status, question/answer transcript and call controls.
    return Material(
      color: Colors.transparent,
      child: DefaultTextStyle(
        style: const TextStyle(decoration: TextDecoration.none),
        child: Stack(
          children: [
            // Dim the chat behind the popup; tapping outside does
            // not end the call (End call button does).
            Positioned.fill(
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.45)),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                top: false,
                child: Container(
                  margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  constraints: BoxConstraints(
                    maxWidth: 560,
                    maxHeight: MediaQuery.sizeOf(context).height * 0.86,
                  ),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0xFF0B2A52),
                        Color(0xFF0A1A33),
                        Color(0xFF071224),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(32),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.12),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.5),
                        blurRadius: 30,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 44,
                          height: 5,
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            AnimatedBuilder(
                              animation: _mouthController,
                              builder: (context, _) => Container(
                                padding: const EdgeInsets.all(3),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: ringColor,
                                    width: 2.5,
                                  ),
                                ),
                                child: _LipSyncAvatar(
                                  size: MediaQuery.sizeOf(context).height < 620
                                      ? 54
                                      : 72,
                                  speaking: _speaking,
                                  listening: _listening && !_muted,
                                  muted: _muted,
                                  mouthOpen: _speaking
                                      ? (_mouthOpen *
                                            (0.35 +
                                                0.65 * _mouthController.value))
                                      : 0,
                                  blink: _pulseController.value > 0.96,
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'LinkUp AI',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.poppins(
                                      color: Colors.white,
                                      fontSize: 20,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '$status  ·  $_callDurationLabel',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.poppins(
                                      color: _muted
                                          ? Colors.redAccent
                                          : Colors.white70,
                                      fontSize: 13,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  AnimatedBuilder(
                                    animation: _mouthController,
                                    builder: (context, _) {
                                      final level = _speaking
                                          ? (0.25 + 0.75 * _mouthOpen)
                                          : _listening && !_muted
                                          ? (0.2 + 0.5 * _pulseController.value)
                                          : 0.08;
                                      const factors = [
                                        0.4,
                                        0.7,
                                        1.0,
                                        0.8,
                                        0.55,
                                        0.9,
                                        0.65,
                                        1.0,
                                        0.75,
                                        0.45,
                                      ];
                                      return Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.center,
                                        children: [
                                          for (final factor in factors)
                                            Container(
                                              width: 4,
                                              height:
                                                  5 +
                                                  20 *
                                                      level *
                                                      factor *
                                                      (0.5 +
                                                          0.5 *
                                                              _mouthController
                                                                  .value),
                                              margin:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 2,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: _muted
                                                    ? Colors.white24
                                                    : ringColor,
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                              ),
                                            ),
                                        ],
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        // Question / answer transcript inside the popup.
                        Flexible(
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(
                                0xFF0F2142,
                              ).withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.10),
                              ),
                            ),
                            child: SingleChildScrollView(
                              reverse: true,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_callGreeting != null)
                                    _callTurn(
                                      'LinkUp AI',
                                      _callGreeting!,
                                      isUser: false,
                                    ),
                                  for (final entry in turns)
                                    _callTurn(
                                      entry.role == 'user'
                                          ? 'You'
                                          : 'LinkUp AI',
                                      entry.imagePath != null
                                          ? 'Here is your image.'
                                          : entry.videoPath != null
                                          ? 'Here is your video.'
                                          : entry.text
                                                .split('Sources:')
                                                .first
                                                .trim(),
                                      isUser: entry.role == 'user',
                                    ),
                                  if (heard.isNotEmpty)
                                    _callTurn('You', heard, isUser: true),
                                  if (_sendingMessage)
                                    _callTurn(
                                      'LinkUp AI',
                                      _pendingLabel,
                                      isUser: false,
                                    ),
                                  if (turns.isEmpty &&
                                      _callGreeting == null &&
                                      heard.isEmpty &&
                                      !_sendingMessage)
                                    Text(
                                      'Say something, LinkUp AI will reply by voice.',
                                      style: GoogleFonts.poppins(
                                        color: Colors.white60,
                                        fontSize: 13,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 18,
                          runSpacing: 8,
                          children: [
                            _callControlButton(
                              icon: _muted
                                  ? Icons.mic_off_rounded
                                  : Icons.mic_rounded,
                              label: _muted
                                  ? 'Unmute'
                                  : _listenPaused
                                  ? 'Talk'
                                  : 'Mute',
                              background: _muted || _listenPaused
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.14),
                              foreground: _muted || _listenPaused
                                  ? Colors.black
                                  : Colors.white,
                              size: 56,
                              onPressed: _toggleMute,
                            ),
                            _callControlButton(
                              icon: Icons.call_end_rounded,
                              label: 'End call',
                              background: const Color(0xFFE53935),
                              foreground: Colors.white,
                              size: 64,
                              onPressed: _endVoiceCall,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _callTurn(String who, String text, {required bool isUser}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: RichText(
        text: TextSpan(
          style: GoogleFonts.poppins(
            color: Colors.white70,
            fontSize: 13,
            height: 1.45,
          ),
          children: [
            TextSpan(
              text: '$who: ',
              style: GoogleFonts.poppins(
                color: isUser
                    ? const Color(0xFF7DD3FC)
                    : const Color(0xFF34D399),
                fontWeight: FontWeight.w600,
              ),
            ),
            TextSpan(text: text),
          ],
        ),
      ),
    );
  }

  Widget _callControlButton({
    required IconData icon,
    required String label,
    required Color background,
    required Color foreground,
    required VoidCallback onPressed,
    double size = 64,
  }) {
    // The whole control (circle + label) is one tap target, so
    // End call responds even if the tap lands beside the circle.
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    color: background,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon, color: foreground, size: 28),
                ),
                const SizedBox(height: 8),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: GoogleFonts.poppins(
                      color: Colors.white70,
                      fontSize: 12,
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

  Widget _buildWelcome() {
    final suggestions = <MapEntry<String, IconData>>[
      const MapEntry(
        'Generate an image: sunset over a river',
        Icons.image_outlined,
      ),
      const MapEntry(
        'Make a video: a city street at sunset',
        Icons.movie_creation_outlined,
      ),
      const MapEntry('Write a status caption', Icons.edit_note_rounded),
      const MapEntry(
        'Give me ideas for a short video',
        Icons.lightbulb_outline_rounded,
      ),
    ];
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 24, 22, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  color: const Color(0xFF123D35),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Icon(
                  Icons.psychology_alt_rounded,
                  color: Color(0xFF5CE0B5),
                  size: 30,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'What can I help with?',
                textAlign: TextAlign.center,
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                'Chat, web search, image, video and voice — all in this '
                'one chat. Just ask, or tap call and talk.',
                textAlign: TextAlign.center,
                style: GoogleFonts.poppins(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 5),
              Text(
                'Conversation memory is saved on this device.',
                textAlign: TextAlign.center,
                style: GoogleFonts.poppins(color: Colors.white38, fontSize: 11),
              ),
              const SizedBox(height: 22),
              for (final item in suggestions)
                Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: Material(
                    color: const Color(0xFF16294D),
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        _chatInput.text = item.key;
                        _sendMessage();
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 13,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              item.value,
                              color: const Color(0xFF8BD9C0),
                              size: 19,
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Text(
                                item.key,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            const Icon(
                              Icons.arrow_forward_rounded,
                              color: Colors.white38,
                              size: 17,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConversation() => ListView.builder(
    controller: _chatScrollController,
    padding: EdgeInsets.fromLTRB(
      MediaQuery.sizeOf(context).width > 700 ? 48 : 16,
      20,
      MediaQuery.sizeOf(context).width > 700 ? 48 : 16,
      18,
    ),
    itemCount: _chat.length + (_sendingMessage ? 1 : 0),
    itemBuilder: (context, index) {
      if (index == _chat.length) {
        return _ChatBubble(text: _pendingLabel, isUser: false, canCopy: false);
      }
      final entry = _chat[index];
      return _ChatBubble(
        text: entry.text,
        isUser: entry.role == 'user',
        imagePath: entry.imagePath,
        videoPath: entry.videoPath,
        silentVideo: entry.silentVideo,
        onPostImage: entry.imagePath == null
            ? null
            : () => _postImageAsStatus(File(entry.imagePath!)),
        onUseVideo: entry.videoPath == null
            ? null
            : () => _useVideoInLinkUp(File(entry.videoPath!)),
      );
    },
  );

  InputDecoration _inputDecoration(String hint) => InputDecoration(
    hintText: hint,
    hintStyle: const TextStyle(color: Colors.white38),
    filled: true,
    fillColor: Colors.transparent,
    contentPadding: const EdgeInsets.all(14),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(24),
      borderSide: BorderSide.none,
    ),
  );
}

/// Human avatar for the voice call. Two aligned frames of the
/// same person (mouth closed / mouth open) are crossfaded by
/// [mouthOpen], which follows the TTS word progress, so the lips
/// move in time with the spoken reply.
class _LipSyncAvatar extends StatelessWidget {
  const _LipSyncAvatar({
    required this.size,
    required this.speaking,
    required this.listening,
    required this.muted,
    required this.mouthOpen,
    required this.blink,
  });

  final double size;
  final bool speaking;
  final bool listening;
  final bool muted;
  final double mouthOpen;
  final bool blink;

  @override
  Widget build(BuildContext context) {
    final open = speaking ? mouthOpen.clamp(0.0, 1.0).toDouble() : 0.0;
    return ClipOval(
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.asset('assets/ai_avatar_closed.png', fit: BoxFit.cover),
            Opacity(
              opacity: open,
              child: Image.asset(
                'assets/ai_avatar_open.png',
                fit: BoxFit.cover,
              ),
            ),
            if (muted) const ColoredBox(color: Color(0x33000000)),
          ],
        ),
      ),
    );
  }
}

class _ChatEntry {
  const _ChatEntry({
    required this.role,
    required this.text,
    this.imagePath,
    this.videoPath,
    this.silentVideo = false,
  });

  final String role;
  final String text;
  final bool silentVideo;

  /// Generated media stays in the chat. Only the temp file path is saved
  /// in chat memory; if the system cleans the file, the text remains.
  final String? imagePath;
  final String? videoPath;

  Map<String, dynamic> toJson() => {
    'role': role,
    'text': text,
    'imagePath': ?imagePath,
    'videoPath': ?videoPath,
    if (silentVideo) 'silentVideo': true,
  };

  static _ChatEntry? fromJson(Map<String, dynamic> json) {
    final role = json['role'];
    final text = json['text'];
    if ((role != 'user' && role != 'assistant') || text is! String) {
      return null;
    }
    final imagePath = json['imagePath'];
    final videoPath = json['videoPath'];
    return _ChatEntry(
      role: role as String,
      text: text,
      imagePath: imagePath is String ? imagePath : null,
      videoPath: videoPath is String ? videoPath : null,
      silentVideo: json['silentVideo'] == true,
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({
    required this.text,
    required this.isUser,
    this.canCopy = true,
    this.imagePath,
    this.videoPath,
    this.silentVideo = false,
    this.onPostImage,
    this.onUseVideo,
  });

  final String text;
  final bool isUser;
  final bool canCopy;
  final String? imagePath;
  final String? videoPath;
  final bool silentVideo;
  final VoidCallback? onPostImage;
  final VoidCallback? onUseVideo;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: text));
    Get.snackbar(
      'Copied',
      'Message copied to clipboard.',
      snackPosition: SnackPosition.BOTTOM,
      backgroundColor: const Color(0xFF16294D),
      colorText: Colors.white,
      margin: const EdgeInsets.all(16),
      duration: const Duration(seconds: 2),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: (MediaQuery.sizeOf(context).width * 0.82).clamp(
              0.0,
              340.0,
            ),
          ),
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
          decoration: BoxDecoration(
            color: const Color(0xFF16294D),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            text,
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontSize: 14,
              height: 1.5,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 30,
                height: 30,
                margin: const EdgeInsets.only(top: 2),
                decoration: const BoxDecoration(
                  color: Color(0xFF10A37F),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.auto_awesome,
                  color: Colors.white,
                  size: 17,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _FormattedReply(text: text),
                    if (imagePath != null && File(imagePath!).existsSync()) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: Image.file(
                          File(imagePath!),
                          width: double.infinity,
                          fit: BoxFit.cover,
                        ),
                      ),
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        onPressed: onPostImage,
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF2563EB),
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(46),
                        ),
                        icon: const Icon(Icons.add_to_photos_outlined),
                        label: const Text(
                          'Post image as status',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    if (videoPath != null && File(videoPath!).existsSync()) ...[
                      const SizedBox(height: 8),
                      _InlineVideoPlayer(path: videoPath!),
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        onPressed: onUseVideo,
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF2563EB),
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(46),
                        ),
                        icon: Icon(
                          silentVideo
                              ? Icons.music_note_rounded
                              : Icons.upload_rounded,
                        ),
                        label: Text(
                          silentVideo
                              ? 'Add music in editor and upload'
                              : 'Use this video in LinkUp',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    if (canCopy)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: IconButton(
                          tooltip: 'Copy response',
                          visualDensity: VisualDensity.compact,
                          onPressed: _copy,
                          icon: const Icon(
                            Icons.copy_rounded,
                            size: 16,
                            color: Colors.white54,
                          ),
                        ),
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

class _InlineVideoPlayer extends StatefulWidget {
  const _InlineVideoPlayer({required this.path});

  final String path;

  @override
  State<_InlineVideoPlayer> createState() => _InlineVideoPlayerState();
}

class _InlineVideoPlayerState extends State<_InlineVideoPlayer> {
  VideoPlayerController? _controller;

  @override
  void initState() {
    super.initState();
    final controller = VideoPlayerController.file(File(widget.path));
    _controller = controller;
    controller.initialize().then((_) {
      if (!mounted) return;
      controller.setLooping(true);
      setState(() {});
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return Container(
        height: 220,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xFF16294D),
          borderRadius: BorderRadius.circular(16),
        ),
        child: const CircularProgressIndicator(color: Color(0xFF9B86FF)),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: GestureDetector(
        onTap: () {
          setState(() {
            if (controller.value.isPlaying) {
              controller.pause();
            } else {
              controller.play();
            }
          });
        },
        child: Stack(
          alignment: Alignment.center,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.55,
              ),
              child: AspectRatio(
                aspectRatio: controller.value.aspectRatio <= 0
                    ? 16 / 9
                    : controller.value.aspectRatio,
                child: VideoPlayer(controller),
              ),
            ),
            if (!controller.value.isPlaying)
              Container(
                width: 56,
                height: 56,
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 34,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _FormattedReply extends StatelessWidget {
  const _FormattedReply({required this.text});

  final String text;

  static final _headingPattern = RegExp(r'^#{1,6}\s+');
  static final _listPattern = RegExp(r'^\s*(?:[-*+]\s+|\d+[.)]\s+)');

  bool _isBlockStart(List<String> lines, int index) {
    final line = lines[index].trimLeft();
    if (line.startsWith('```') ||
        line.startsWith('>') ||
        _headingPattern.hasMatch(line) ||
        _listPattern.hasMatch(line) ||
        RegExp(r'^(---+|___+|\*\*\*+)\s*$').hasMatch(line)) {
      return true;
    }
    return line.startsWith('|') &&
        index + 1 < lines.length &&
        RegExp(r'^\s*\|?[\s:|-]+\|\s*$').hasMatch(lines[index + 1]);
  }

  List<String> _tableCells(String line) => line
      .trim()
      .replaceFirst(RegExp(r'^\|'), '')
      .replaceFirst(RegExp(r'\|$'), '')
      .split('|')
      .map((cell) => cell.trim())
      .toList();

  @override
  Widget build(BuildContext context) {
    final lines = text.replaceAll('\r', '').split('\n');
    final blocks = <Widget>[];
    var index = 0;

    while (index < lines.length) {
      final line = lines[index].trim();
      if (line.isEmpty) {
        index++;
        continue;
      }

      if (line.startsWith('```')) {
        final language = line.substring(3).trim();
        final code = <String>[];
        index++;
        while (index < lines.length &&
            !lines[index].trimLeft().startsWith('```')) {
          code.add(lines[index]);
          index++;
        }
        if (index < lines.length) index++;
        blocks.add(_CodeReplyBlock(code: code.join('\n'), language: language));
        continue;
      }

      final heading = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(line);
      if (heading != null) {
        final level = heading.group(1)!.length;
        final size = switch (level) {
          1 => 23.0,
          2 => 20.0,
          3 => 18.0,
          _ => 16.0,
        };
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 6),
            child: _InlineMarkdown(
              text: heading.group(2)!,
              style: GoogleFonts.poppins(
                color: Colors.white,
                fontSize: size,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ),
        );
        index++;
        continue;
      }

      if (RegExp(r'^(---+|___+|\*\*\*+)\s*$').hasMatch(line)) {
        blocks.add(
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(color: Colors.white24, height: 1),
          ),
        );
        index++;
        continue;
      }

      if (line.startsWith('|') &&
          index + 1 < lines.length &&
          RegExp(r'^\s*\|?[\s:|-]+\|\s*$').hasMatch(lines[index + 1])) {
        final header = _tableCells(lines[index]);
        index += 2;
        final rows = <List<String>>[];
        while (index < lines.length && lines[index].trim().startsWith('|')) {
          rows.add(_tableCells(lines[index]));
          index++;
        }
        blocks.add(_ReplyTable(header: header, rows: rows));
        continue;
      }

      if (line.startsWith('>')) {
        final quoteLines = <String>[];
        while (index < lines.length &&
            lines[index].trimLeft().startsWith('>')) {
          quoteLines.add(
            lines[index].trimLeft().replaceFirst(RegExp(r'^>\s?'), ''),
          );
          index++;
        }
        blocks.add(
          Container(
            margin: const EdgeInsets.symmetric(vertical: 5),
            padding: const EdgeInsets.only(left: 12),
            decoration: const BoxDecoration(
              border: Border(
                left: BorderSide(color: Color(0xFF10A37F), width: 3),
              ),
            ),
            child: _InlineMarkdown(
              text: quoteLines.join(' '),
              style: GoogleFonts.poppins(
                color: Colors.white70,
                fontSize: 14,
                height: 1.5,
              ),
            ),
          ),
        );
        continue;
      }

      if (_listPattern.hasMatch(line)) {
        final items = <String>[];
        final numbered = RegExp(r'^\s*\d+[.)]\s+').hasMatch(line);
        while (index < lines.length && _listPattern.hasMatch(lines[index])) {
          items.add(
            lines[index]
                .replaceFirst(RegExp(r'^\s*(?:[-*+]\s+|\d+[.)]\s+)'), '')
                .trim(),
          );
          index++;
        }
        blocks.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var itemIndex = 0; itemIndex < items.length; itemIndex++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 22,
                          child: Text(
                            numbered ? '${itemIndex + 1}.' : '•',
                            style: GoogleFonts.poppins(
                              color: Colors.white70,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        Expanded(
                          child: _InlineMarkdown(
                            text: items[itemIndex],
                            style: GoogleFonts.poppins(
                              color: Colors.white,
                              fontSize: 14,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
        continue;
      }

      final paragraph = <String>[line];
      index++;
      while (index < lines.length &&
          lines[index].trim().isNotEmpty &&
          !_isBlockStart(lines, index)) {
        paragraph.add(lines[index].trim());
        index++;
      }
      blocks.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _InlineMarkdown(
            text: paragraph.join(' '),
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontSize: 14,
              height: 1.55,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: blocks,
    );
  }
}

class _InlineMarkdown extends StatefulWidget {
  const _InlineMarkdown({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<_InlineMarkdown> createState() => _InlineMarkdownState();
}

class _InlineMarkdownState extends State<_InlineMarkdown> {
  final List<TapGestureRecognizer> _linkRecognizers = [];

  @override
  void didUpdateWidget(covariant _InlineMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    _disposeRecognizers();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _linkRecognizers) {
      recognizer.dispose();
    }
    _linkRecognizers.clear();
  }

  List<InlineSpan> _parse(String source, TextStyle style) {
    final spans = <InlineSpan>[];
    final plain = StringBuffer();

    void flushPlain() {
      if (plain.isEmpty) return;
      spans.add(TextSpan(text: plain.toString(), style: style));
      plain.clear();
    }

    for (var index = 0; index < source.length;) {
      if (source[index] == '[') {
        final closeLabel = source.indexOf('](', index + 1);
        final closeUrl = closeLabel == -1
            ? -1
            : source.indexOf(')', closeLabel + 2);
        if (closeLabel > index && closeUrl > closeLabel) {
          final label = source.substring(index + 1, closeLabel);
          final url = source.substring(closeLabel + 2, closeUrl);
          final uri = Uri.tryParse(url);
          if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) {
            flushPlain();
            final recognizer = TapGestureRecognizer()
              ..onTap = () {
                launchUrl(uri, mode: LaunchMode.externalApplication);
              };
            _linkRecognizers.add(recognizer);
            spans.add(
              TextSpan(
                text: label,
                style: style.copyWith(
                  color: const Color(0xFF8AB4F8),
                  decoration: TextDecoration.underline,
                ),
                recognizer: recognizer,
              ),
            );
            index = closeUrl + 1;
            continue;
          }
        }
      }

      final delimiters = <(String, TextStyle)>[
        ('**', style.copyWith(fontWeight: FontWeight.w700)),
        ('__', style.copyWith(fontWeight: FontWeight.w700)),
        ('~~', style.copyWith(decoration: TextDecoration.lineThrough)),
        ('*', style.copyWith(fontStyle: FontStyle.italic)),
        ('_', style.copyWith(fontStyle: FontStyle.italic)),
        (
          '`',
          style.copyWith(
            fontFamily: 'monospace',
            fontSize: (style.fontSize ?? 14) - 1,
            backgroundColor: const Color(0xFF1E3560),
          ),
        ),
      ];
      var matched = false;
      for (final (delimiter, formattedStyle) in delimiters) {
        if (!source.startsWith(delimiter, index)) continue;
        final close = source.indexOf(delimiter, index + delimiter.length);
        if (close <= index + delimiter.length) continue;
        flushPlain();
        spans.addAll(
          delimiter == '`'
              ? [
                  TextSpan(
                    text: source.substring(index + 1, close),
                    style: formattedStyle,
                  ),
                ]
              : _parse(
                  source.substring(index + delimiter.length, close),
                  formattedStyle,
                ),
        );
        index = close + delimiter.length;
        matched = true;
        break;
      }
      if (!matched) {
        plain.write(source[index]);
        index++;
      }
    }

    flushPlain();
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        style: widget.style,
        children: _parse(widget.text, widget.style),
      ),
    );
  }
}

class _CodeReplyBlock extends StatelessWidget {
  const _CodeReplyBlock({required this.code, required this.language});

  final String code;
  final String language;

  Future<void> _copyCode() async {
    await Clipboard.setData(ClipboardData(text: code));
    Get.snackbar(
      'Copied',
      'Code copied to clipboard.',
      snackPosition: SnackPosition.BOTTOM,
      backgroundColor: const Color(0xFF16294D),
      colorText: Colors.white,
      margin: const EdgeInsets.all(16),
      duration: const Duration(seconds: 2),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF0F2142),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 7, 6, 7),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    language.isEmpty ? 'Code' : language,
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                ),
                IconButton(
                  tooltip: 'Copy code',
                  visualDensity: VisualDensity.compact,
                  onPressed: _copyCode,
                  icon: const Icon(
                    Icons.copy_rounded,
                    size: 16,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(12),
            child: Text(
              code,
              style: const TextStyle(
                color: Color(0xFFE5E7EB),
                fontFamily: 'monospace',
                fontSize: 13,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReplyTable extends StatelessWidget {
  const _ReplyTable({required this.header, required this.rows});

  final List<String> header;
  final List<List<String>> rows;

  Widget _cell(String value, {bool isHeader = false}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    child: _InlineMarkdown(
      text: value,
      style: GoogleFonts.poppins(
        color: Colors.white,
        fontSize: 12,
        fontWeight: isHeader ? FontWeight.w600 : FontWeight.w400,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final columnCount = header.length;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white24),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(color: Colors.white12),
          children: [
            TableRow(
              decoration: const BoxDecoration(color: Color(0xFF16294D)),
              children: [
                for (final cell in header) _cell(cell, isHeader: true),
              ],
            ),
            for (final row in rows)
              TableRow(
                children: [
                  for (var column = 0; column < columnCount; column++)
                    _cell(column < row.length ? row[column] : ''),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
