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

enum _AiIntent { text, image, video }

class LinkUpAIView extends StatefulWidget {
  const LinkUpAIView({super.key});

  @override
  State<LinkUpAIView> createState() => _LinkUpAIViewState();
}

class _LinkUpAIViewState extends State<LinkUpAIView>
    with SingleTickerProviderStateMixin {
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
  bool _listening = false;
  bool _speechReady = false;
  // Voice-call mode, like talking to Muse: tap call once and a
  // full-screen call screen opens with the LinkUp AI avatar,
  // mute/unmute and end-call controls. It keeps listening after
  // every spoken reply until the call is ended.
  bool _voiceCall = false;
  bool _muted = false;
  bool _speaking = false;
  int _callSeconds = 0;
  Timer? _callTimer;
  // Registration name (users.name), used to greet first on a call.
  String? _registeredName;
  String? _callGreeting;
  late final AnimationController _pulseController;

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
  }

  @override
  void dispose() {
    _chatInput.dispose();
    _chatScrollController.dispose();
    _callTimer?.cancel();
    _pulseController.dispose();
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
    setState(() {
      _voiceCall = true;
      _muted = false;
      _speaking = false;
      _callSeconds = 0;
      _callGreeting = null;
    });
    _callTimer?.cancel();
    _callTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _voiceCall) setState(() => _callSeconds += 1);
    });
    // LinkUp AI greets first, by the user's registration name,
    // then starts listening (see _speakReply).
    await _greetFirst();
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

  Future<void> _greetFirst() async {
    final name = await _loadRegisteredName();
    if (!_voiceCall || !mounted) return;
    final greeting = name == null
        ? 'আসসালামু আলাইকুম! আমি LinkUp AI. বলুন, আজ আমি আপনাকে কীভাবে সাহায্য করতে পারি?'
        : 'আসসালামু আলাইকুম, $name! আমি LinkUp AI. বলুন, আজ আমি আপনাকে কীভাবে সাহায্য করতে পারি?';
    setState(() => _callGreeting = greeting);
    // _speakReply starts listening right after the greeting,
    // unless muted or the call was ended meanwhile.
    await _speakReply(greeting);
  }

  Future<void> _endVoiceCall() async {
    _callTimer?.cancel();
    _callTimer = null;
    if (mounted) {
      setState(() {
        _voiceCall = false;
        _muted = false;
        _speaking = false;
        _listening = false;
        _callSeconds = 0;
        _callGreeting = null;
      });
    } else {
      _voiceCall = false;
      _muted = false;
      _speaking = false;
      _listening = false;
    }
    await _speech.stop();
    await _tts.stop();
  }

  Future<void> _toggleMute() async {
    if (!_voiceCall) return;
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

  Future<void> _listenOnce() async {
    if (_listening || _sendingMessage || _muted || !_voiceCall) return;
    await _tts.stop();
    if (!_speechReady) {
      _speechReady = await _speech.initialize(
        onStatus: (status) {
          if ((status == 'done' || status == 'notListening') && mounted) {
            setState(() => _listening = false);
            // Keep the call alive like Muse: if the recognizer
            // timed out in silence (nothing was sent), listen
            // again. A final result sets _sendingMessage first,
            // so this does not double-listen after a real turn.
            unawaited(
              Future<void>.delayed(const Duration(milliseconds: 700), () async {
                if (_voiceCall &&
                    !_muted &&
                    !_listening &&
                    !_sendingMessage &&
                    !_speaking &&
                    mounted) {
                  await _listenOnce();
                }
              }),
            );
          }
        },
        onError: (_) {
          if (mounted) setState(() => _listening = false);
        },
      );
    }
    if (!_speechReady) {
      await _endVoiceCall();
      Get.snackbar(
        'Voice not available',
        'Speech recognition is not available on this phone. '
            'Check microphone permission and Google speech services.',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: const Color(0xFF303030),
        colorText: Colors.white,
        margin: const EdgeInsets.all(16),
      );
      return;
    }
    if (_muted || !_voiceCall || !mounted) return;
    setState(() => _listening = true);
    await _speech.listen(
      listenOptions: SpeechListenOptions(
        localeId: 'bn_BD',
        partialResults: true,
        listenFor: const Duration(seconds: 60),
        pauseFor: const Duration(seconds: 4),
      ),
      onResult: (result) {
        // Ignore anything heard after mute / end call.
        if (!mounted || _muted || !_voiceCall) return;
        setState(() => _chatInput.text = result.recognizedWords);
        if (result.finalResult && result.recognizedWords.trim().isNotEmpty) {
          setState(() => _listening = false);
          _sendMessage(fromVoice: true);
        }
      },
    );
  }

  Future<void> _speakReply(String text) async {
    final spoken = text
        .split('Sources:')
        .first
        .replaceAll(RegExp(r'[*#`>]'), '')
        .replaceAll(RegExp(r'\[([^\]]+)\]\([^)]+\)'), r'$1')
        .trim();
    if (spoken.isEmpty || !_voiceCall) return;
    final bengali = RegExp(r'[\u0980-\u09FF]').hasMatch(spoken);
    await _tts.setLanguage(bengali ? 'bn-BD' : 'en-US');
    await _tts.setSpeechRate(0.5);
    await _tts.awaitSpeakCompletion(true);
    if (mounted) setState(() => _speaking = true);
    try {
      await _tts.speak(spoken);
    } finally {
      if (mounted) setState(() => _speaking = false);
    }
    // Voice call continues: listen again after the reply, unless
    // muted or the call was ended while speaking. The short wait
    // lets _sendMessage finish clearing its busy flag.
    if (_voiceCall && !_muted && mounted) {
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 400), () async {
          if (_voiceCall && !_muted && mounted) await _listenOnce();
        }),
      );
    }
  }

  Future<void> _sendMessage({bool fromVoice = false}) async {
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
        await _generateInChat(intent, message);
        if (fromVoice) {
          await _speakReply(
            intent == _AiIntent.image
                ? 'Here is your image.'
                : 'Here is your video.',
          );
        }
        return;
      }

      // Like Grok/Gemini: LinkUp AI answers any topic, and the
      // server searches the web by itself only when current facts
      // are needed. The app only shows the searching label; it no
      // longer searches separately (that double-searched and, when
      // it failed silently, left the model refusing current facts).
      if (_wantsWebSearch(message)) {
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
                !text.contains('cannot perform live web searches') &&
                !text.contains('not in the linkup app guide') &&
                !text.contains("don't have the current");
          })
          .map((entry) => {'role': entry.role, 'content': entry.text})
          .toList();
      // No star formatting in answers, even if the model slips.
      // Sources, when the server searched, arrive inside reply.
      final reply = (await _aiService.chat(requestMessages))
          .replaceAll('**', '')
          .replaceAll(RegExp(r'^\s*\*\s+', multiLine: true), '- ');
      if (!mounted) return;
      setState(() => _chat.add(_ChatEntry(role: 'assistant', text: reply)));
      await _persistMemory();
      if (fromVoice) await _speakReply(reply);
    } catch (error) {
      if (!mounted) return;
      final message = error.toString();
      setState(() => _chat.add(_ChatEntry(role: 'assistant', text: message)));
      await _persistMemory();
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
      'baniye',
      'toiri',
      'kore de',
      'kore dao',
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
    return Stack(
      children: [
        Scaffold(
          backgroundColor: const Color(0xFF212121),
          appBar: AppBar(
            backgroundColor: const Color(0xFF212121),
            foregroundColor: Colors.white,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'LinkUp AI',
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
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          IconButton(
                            tooltip: 'Voice call with LinkUp AI',
                            // Web search is automatic in every reply.
                            // This mic is free voice chat: phone speech
                            // recognition in, phone voice out.
                            onPressed: _sendingMessage ? null : _toggleVoice,
                            style: IconButton.styleFrom(
                              foregroundColor: _listening
                                  ? Colors.white
                                  : Colors.white70,
                              backgroundColor: _listening
                                  ? const Color(0xFFB91C1C)
                                  : const Color(0xFF303030),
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
                              style: const TextStyle(color: Colors.white),
                              decoration: _inputDecoration(
                                _listening
                                    ? 'Listening... speak now'
                                    : 'Message, or tap call to talk',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filled(
                            onPressed: _sendingMessage ? null : _sendMessage,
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
                                : const Icon(Icons.arrow_upward_rounded),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        // Muse-like full-screen call screen over the chat.
        if (_voiceCall) Positioned.fill(child: _buildCallScreen()),
      ],
    );
  }

  /// Muse-like voice call screen: avatar with a soft pulse,
  /// live status and transcript, mute/unmute and end call.
  Widget _buildCallScreen() {
    final status = _speaking
        ? 'Speaking...'
        : _muted
        ? 'Muted'
        : _sendingMessage
        ? _pendingLabel
        : _listening
        ? 'Listening... speak now'
        : 'Connecting...';
    final heard = _chatInput.text.trim();
    String? lastReply;
    for (final entry in _chat.reversed) {
      if (entry.role == 'assistant') {
        lastReply = entry.text.split('Sources:').first.trim();
        break;
      }
    }
    final transcript = heard.isNotEmpty
        ? heard
        : (_callGreeting ??
              (lastReply == null || lastReply.isEmpty
                  ? 'Say something, LinkUp AI will reply by voice.'
                  : lastReply));
    // Responsive: small phones, landscape and large system font
    // must never overflow. The middle scrolls, controls stay
    // pinned at the bottom, and the avatar shrinks on short
    // screens.
    final screenSize = MediaQuery.sizeOf(context);
    final compact = screenSize.height < 640;
    final avatarSize = (screenSize.height * 0.20).clamp(96.0, 140.0);
    final active = !_muted && (_listening || _speaking);
    final ringColor = _muted
        ? Colors.white38
        : _speaking
        ? const Color(0xFF7DD3FC)
        : const Color(0xFF10A37F);
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0B3B32), Color(0xFF161616), Color(0xFF212121)],
        ),
      ),
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, 16, 24, compact ? 16 : 28),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: _muted
                          ? Colors.redAccent
                          : const Color(0xFF10A37F),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Voice call  -  $_callDurationLabel',
                    style: GoogleFonts.poppins(
                      color: Colors.white70,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) => SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: constraints.maxHeight,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(height: compact ? 8 : 20),
                          AnimatedBuilder(
                            animation: _pulseController,
                            builder: (context, child) {
                              final pulse = active
                                  ? _pulseController.value
                                  : 0.0;
                              return Stack(
                                alignment: Alignment.center,
                                children: [
                                  Container(
                                    width: avatarSize + 56 + 14 * pulse,
                                    height: avatarSize + 56 + 14 * pulse,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: ringColor.withValues(
                                          alpha: 0.18 + 0.22 * pulse,
                                        ),
                                        width: 2,
                                      ),
                                    ),
                                  ),
                                  Container(
                                    width: avatarSize + 28 + 8 * pulse,
                                    height: avatarSize + 28 + 8 * pulse,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: ringColor.withValues(
                                        alpha: 0.10 + 0.10 * pulse,
                                      ),
                                    ),
                                  ),
                                  child!,
                                ],
                              );
                            },
                            child: Stack(
                              children: [
                                ClipOval(
                                  child: Image.asset(
                                    'assets/icon.png',
                                    width: avatarSize,
                                    height: avatarSize,
                                    fit: BoxFit.cover,
                                    errorBuilder:
                                        (context, error, stackTrace) =>
                                            Container(
                                              width: avatarSize,
                                              height: avatarSize,
                                              color: const Color(0xFF123D35),
                                              child: const Icon(
                                                Icons.psychology_alt_rounded,
                                                color: Color(0xFF5CE0B5),
                                                size: 64,
                                              ),
                                            ),
                                  ),
                                ),
                                if (_muted)
                                  Positioned(
                                    right: 2,
                                    bottom: 2,
                                    child: Container(
                                      width: 38,
                                      height: 38,
                                      decoration: const BoxDecoration(
                                        color: Color(0xFFE53935),
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(
                                        Icons.mic_off_rounded,
                                        color: Colors.white,
                                        size: 20,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          SizedBox(height: compact ? 14 : 24),
                          Text(
                            'LinkUp AI',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.poppins(
                              color: Colors.white,
                              fontSize: 26,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.poppins(
                              color: _muted ? Colors.redAccent : Colors.white70,
                              fontSize: 14,
                            ),
                          ),
                          SizedBox(height: compact ? 12 : 22),
                          Container(
                            width: double.infinity,
                            constraints: BoxConstraints(
                              minHeight: compact ? 56 : 76,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.07),
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Text(
                              transcript,
                              textAlign: TextAlign.center,
                              maxLines: compact ? 2 : 3,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.poppins(
                                color: Colors.white70,
                                fontSize: 13,
                                height: 1.45,
                              ),
                            ),
                          ),
                          SizedBox(height: compact ? 8 : 20),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _callControlButton(
                    icon: _muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                    label: _muted ? 'Unmute' : 'Mute',
                    background: _muted
                        ? Colors.white
                        : Colors.white.withValues(alpha: 0.14),
                    foreground: _muted ? Colors.black : Colors.white,
                    size: compact ? 56 : 64,
                    onPressed: _toggleMute,
                  ),
                  SizedBox(width: compact ? 24 : 36),
                  _callControlButton(
                    icon: Icons.call_end_rounded,
                    label: 'End call',
                    background: const Color(0xFFE53935),
                    foreground: Colors.white,
                    size: compact ? 64 : 72,
                    onPressed: _endVoiceCall,
                  ),
                ],
              ),
            ],
          ),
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: background,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, color: foreground, size: 28),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: GoogleFonts.poppins(color: Colors.white70, fontSize: 12),
        ),
      ],
    );
  }

  Widget _buildWelcome() {
    final suggestions = <MapEntry<String, IconData>>[
      const MapEntry(
        'একটা ছবি generate করে দাও: sunset over a river',
        Icons.image_outlined,
      ),
      const MapEntry(
        'একটা video বানিয়ে দাও: a city street at sunset',
        Icons.movie_creation_outlined,
      ),
      const MapEntry('Write a status caption', Icons.edit_note_rounded),
      const MapEntry(
        'Give me ideas for a short video',
        Icons.lightbulb_outline_rounded,
      ),
    ];
    return Center(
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
                  color: const Color(0xFF2B2B2B),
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
    );
  }

  Widget _buildConversation() => ListView.builder(
    controller: _chatScrollController,
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 18),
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
    fillColor: const Color(0xFF303030),
    contentPadding: const EdgeInsets.all(14),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(24),
      borderSide: BorderSide.none,
    ),
  );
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
      backgroundColor: const Color(0xFF303030),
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
            color: const Color(0xFF303030),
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
          color: const Color(0xFF303030),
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
            AspectRatio(
              aspectRatio: controller.value.aspectRatio,
              child: VideoPlayer(controller),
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
            backgroundColor: const Color(0xFF3B3B3B),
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
      backgroundColor: const Color(0xFF303030),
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
        color: const Color(0xFF171717),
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
              decoration: const BoxDecoration(color: Color(0xFF303030)),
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
