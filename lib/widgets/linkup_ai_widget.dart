import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:vibely/controller/status_controller.dart';
import 'package:vibely/screens/status_screen.dart';
import 'package:vibely/screens/ai_video_generator_screen.dart';
import 'package:vibely/screens/upload_form.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/services/linkup_ai_service.dart';

class LinkUpAIView extends StatefulWidget {
  const LinkUpAIView({super.key});

  @override
  State<LinkUpAIView> createState() => _LinkUpAIViewState();
}

class _LinkUpAIViewState extends State<LinkUpAIView> {
  static const _legacyMemoryKey = 'linkup_ai_chat_memory_v1';

  final LinkUpAIService _aiService = LinkUpAIService();
  final TextEditingController _chatInput = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();
  final List<_ChatEntry> _chat = [];
  late final Future<void> _memoryLoadFuture;
  late final String _memoryKey;
  bool _sendingMessage = false;
  bool _searchNextMessage = false;

  @override
  void initState() {
    super.initState();
    final userId = SupabaseAuth.currentUserId;
    _memoryKey = 'linkup_ai_chat_memory_v2_${userId.isEmpty ? 'guest' : userId}';
    _memoryLoadFuture = _loadMemory();
  }

  @override
  void dispose() {
    _chatInput.dispose();
    _chatScrollController.dispose();
    super.dispose();
  }

  Future<void> _sendMessage() async {
    final message = _chatInput.text.trim();
    if (message.isEmpty || _sendingMessage) return;
    final searchThisMessage = _searchNextMessage;
    setState(() {
      _chatInput.clear();
      _sendingMessage = true;
    });
    try {
      await _memoryLoadFuture;
      if (!mounted) return;
      setState(() {
        _searchNextMessage = false;
        _chat.add(_ChatEntry(role: 'user', text: message));
      });
      _scrollChatToBottom();
      await _persistMemory();

      final searchResults = searchThisMessage
          ? await _aiService.searchWeb(message)
          : null;
      final recent = _chat.length <= 24
          ? List<_ChatEntry>.of(_chat)
          : _chat.sublist(_chat.length - 24);
      final requestMessages = recent
          .map((entry) => {'role': entry.role, 'content': entry.text})
          .toList();
      if (searchResults != null) {
        final sourceContext = searchResults.indexed
            .map((entry) {
              final (index, result) = entry;
              final snippet = result.content.length > 1200
                  ? '${result.content.substring(0, 1200)}…'
                  : result.content;
              return '[${index + 1}] ${result.title}\nURL: ${result.url}\n$snippet';
            })
            .join('\n\n');
        final lastUserIndex = requestMessages.lastIndexWhere(
          (entry) => entry['role'] == 'user',
        );
        if (lastUserIndex >= 0) {
          requestMessages[lastUserIndex] = {
            'role': 'user',
            'content':
                '$message\n\nUse these Tavily web search results to answer. Cite factual claims with the supplied URLs. If the results are insufficient, say so.\n\n$sourceContext',
          };
        }
      }
      final reply = await _aiService.chat(requestMessages);
      if (!mounted) return;
      final formattedReply = searchResults == null
          ? reply
          : '$reply\n\n### Sources\n${searchResults.map((result) {
              final title = result.title.replaceAll('[', '').replaceAll(']', '');
              final url = result.url.replaceAll('(', '%28').replaceAll(')', '%29');
              return '- [$title]($url)';
            }).join('\n')}';
      setState(
        () => _chat.add(_ChatEntry(role: 'assistant', text: formattedReply)),
      );
      await _persistMemory();
    } catch (error) {
      if (!mounted) return;
      final message = error.toString();
      setState(
        () => _chat.add(
          _ChatEntry(role: 'assistant', text: message),
        ),
      );
      await _persistMemory();
    } finally {
      if (mounted) {
        setState(() => _sendingMessage = false);
        _scrollChatToBottom();
      }
    }
  }

  Future<void> _loadMemory() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = preferences.getString(_memoryKey) ??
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
      _searchNextMessage = false;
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

  Future<void> _openTools() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF292929),
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(
                Icons.travel_explore_rounded,
                color: Color(0xFF5CE0B5),
              ),
              title: const Text(
                'Search the web',
                style: TextStyle(color: Colors.white),
              ),
              subtitle: Text(
                _aiService.isSearchConfigured
                    ? 'Use web results for your next message'
                    : 'Sign in to search the web',
                style: const TextStyle(color: Colors.white60),
              ),
              onTap: () => Navigator.of(ctx).pop<String>('search'),
            ),
            ListTile(
              leading: const Icon(
                Icons.image_outlined,
                color: Color(0xFFB49BFF),
              ),
              title: const Text(
                'Generate an image',
                style: TextStyle(color: Colors.white),
              ),
              subtitle: const Text(
                'Create an image for a status',
                style: TextStyle(color: Colors.white60),
              ),
              onTap: () => Navigator.of(ctx).pop<String>('image'),
            ),
            ListTile(
              leading: const Icon(
                Icons.movie_creation_outlined,
                color: Color(0xFFB49BFF),
              ),
              title: const Text(
                'Generate a video',
                style: TextStyle(color: Colors.white),
              ),
              subtitle: const Text(
                'Create a short video with Linkup AI',
                style: TextStyle(color: Colors.white60),
              ),
              onTap: () => Navigator.of(ctx).pop<String>('video'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    // Bottom-sheet futures resolve when popped, before their reverse animation
    // has removed the route's inherited widgets from the navigator overlay.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!mounted) return;
    if (action == 'image') {
      final image = await Navigator.of(context).push<File>(
        MaterialPageRoute(
          builder: (_) => _ImageCreatorScreen(service: _aiService),
        ),
      );
      if (mounted && image != null) {
        // Wait for the image route's reverse transition before opening the
        // status composer route above it.
        await Future<void>.delayed(const Duration(milliseconds: 350));
        if (mounted) await _postImageAsStatus(image);
      }
    } else if (action == 'video') {
      final video = await Navigator.of(context).push<File>(
        MaterialPageRoute(
          builder: (_) => AiVideoGeneratorScreen(service: _aiService),
        ),
      );
      if (video == null || !mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (mounted) {
        await Get.to(
          () => UploadForm(
            videoFile: video,
            videoPath: video.path,
            ownsInput: true,
          ),
        );
      }
    } else if (action == 'search') {
      setState(() => _searchNextMessage = true);
      Get.snackbar(
        'Web search ready',
        'Your next message will be searched with Tavily.',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: const Color(0xFF303030),
        colorText: Colors.white,
        margin: const EdgeInsets.all(16),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final connected = _aiService.isChatConfigured;
    return Scaffold(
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
                Text(
                  'Your Personal AI Assistant',
                  style: GoogleFonts.poppins(
                    color: connected ? Colors.white60 : Colors.amberAccent,
                    fontSize: 10,
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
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
                  if (_searchNextMessage)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: 8),
                        child: InputChip(
                          avatar: const Icon(
                            Icons.travel_explore_rounded,
                            color: Color(0xFF5CE0B5),
                            size: 17,
                          ),
                          label: const Text('Web search'),
                          labelStyle: const TextStyle(color: Colors.white),
                          deleteIconColor: Colors.white70,
                          backgroundColor: const Color(0xFF263B36),
                          onDeleted: () =>
                              setState(() => _searchNextMessage = false),
                        ),
                      ),
                    ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      IconButton(
                        tooltip: 'Search, image, and video tools',
                        onPressed: _openTools,
                        style: IconButton.styleFrom(
                          foregroundColor: Colors.white70,
                          backgroundColor: const Color(0xFF303030),
                        ),
                        icon: const Icon(Icons.add_rounded),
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
                          decoration: _inputDecoration('Message LinkUp AI'),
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
    );
  }

  Widget _buildWelcome() {
    final suggestions = <MapEntry<String, IconData>>[
      const MapEntry('Write a status caption', Icons.edit_note_rounded),
      const MapEntry(
        'Give me ideas for a short video',
        Icons.movie_creation_outlined,
      ),
      const MapEntry('Help me plan a post', Icons.lightbulb_outline_rounded),
      const MapEntry('Explain something simply', Icons.auto_awesome_outlined),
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
              'Ask, brainstorm, or make something for LinkUp.',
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
        return const _ChatBubble(
          text: 'Thinking...',
          isUser: false,
          canCopy: false,
        );
      }
      final entry = _chat[index];
      return _ChatBubble(text: entry.text, isUser: entry.role == 'user');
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

class _ImageCreatorScreen extends StatefulWidget {
  const _ImageCreatorScreen({required this.service});
  final LinkUpAIService service;

  @override
  State<_ImageCreatorScreen> createState() => _ImageCreatorScreenState();
}

class _ImageCreatorScreenState extends State<_ImageCreatorScreen> {
  final TextEditingController _prompt = TextEditingController();
  bool _generating = false;
  String? _error;
  Uint8List? _imageBytes;
  File? _imageFile;

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _generate() async {
    if (_prompt.text.trim().isEmpty || _generating) return;
    setState(() {
      _generating = true;
      _error = null;
    });
    try {
      final generated = await widget.service.generateImage(_prompt.text.trim());
      final file = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'linkup_ai_${DateTime.now().microsecondsSinceEpoch}.${generated.fileExtension}',
      );
      await file.writeAsBytes(generated.bytes, flush: true);
      if (!mounted) return;
      setState(() {
        _imageBytes = generated.bytes;
        _imageFile = file;
      });
    } catch (error) {
      if (mounted) {
        final message = error.toString();
        setState(() {
          _error = message.contains('CLOUDFLARE_ACCOUNT_ID')
              ? 'Add CLOUDFLARE_ACCOUNT_ID and CLOUDFLARE_API_TOKEN to .env to enable image generation.'
              : message;
        });
      }
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF212121),
    appBar: AppBar(
      backgroundColor: const Color(0xFF212121),
      foregroundColor: Colors.white,
      title: Text(
        'Create an image',
        style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
      ),
    ),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Describe your image',
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 5),
              const Text(
                'Describe an image, then post it as a status.',
                style: TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _prompt,
                minLines: 2,
                maxLines: 5,
                textCapitalization: TextCapitalization.sentences,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  hintText: 'A bright, cinematic scene...',
                  hintStyle: const TextStyle(color: Colors.white38),
                  filled: true,
                  fillColor: const Color(0xFF303030),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _generating ? null : _generate,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF7C5CFC),
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(48),
                ),
                icon: _generating
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.auto_awesome),
                label: Text(_generating ? 'Creating...' : 'Generate image'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(color: Colors.orangeAccent),
                ),
              ],
              if (_imageBytes != null && _imageFile != null) ...[
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Image.memory(
                    _imageBytes!,
                    width: double.infinity,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () {
                    final file = _imageFile;
                    if (file == null) return;
                    Navigator.of(context).pop<File>(file);
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF2563EB),
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(48),
                  ),
                  icon: const Icon(Icons.add_to_photos_outlined),
                  label: const Text('Post image as status'),
                ),
              ],
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    ),
  );
}

class _ChatEntry {
  const _ChatEntry({required this.role, required this.text});

  final String role;
  final String text;

  Map<String, String> toJson() => {'role': role, 'text': text};

  static _ChatEntry? fromJson(Map<String, dynamic> json) {
    final role = json['role'];
    final text = json['text'];
    if ((role != 'user' && role != 'assistant') || text is! String) {
      return null;
    }
    return _ChatEntry(role: role as String, text: text);
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({
    required this.text,
    required this.isUser,
    this.canCopy = true,
  });

  final String text;
  final bool isUser;
  final bool canCopy;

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
          constraints: const BoxConstraints(maxWidth: 340),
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
