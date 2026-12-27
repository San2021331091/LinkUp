import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:vibely/authentication/supabase_auth.dart';

class VideoEditorDraft {
  VideoEditorDraft._(this.directory, this.settings);

  final Directory directory;
  final Map<String, dynamic> settings;

  File get video => asset('video')!;

  File? asset(String key) {
    final name = settings[key];
    if (name is! String ||
        !RegExp(r'^[a-z]+[0-9]*\.[a-zA-Z0-9]+$').hasMatch(name)) {
      return null;
    }
    return File('${directory.path}/$name');
  }

  static Future<Directory> _root() async {
    final documents = await getApplicationDocumentsDirectory();
    final userId = SupabaseAuth.currentUserId;
    if (userId.isEmpty) throw StateError('Sign in to save a draft.');
    return Directory('${documents.path}/video_editor_drafts/$userId');
  }

  static Future<VideoEditorDraft?> load() async {
    final root = await _root();
    final pointer = File('${root.path}/current');
    if (!await pointer.exists()) return null;
    final name = (await pointer.readAsString()).trim();
    if (!RegExp(r'^draft-[a-zA-Z0-9]+$').hasMatch(name)) return null;
    final directory = Directory('${root.path}/$name');
    final file = File('${directory.path}/settings.json');
    if (!await file.exists()) return null;
    final draft = VideoEditorDraft._(
      directory,
      Map<String, dynamic>.from(jsonDecode(await file.readAsString()) as Map),
    );
    final video = draft.asset('video');
    if (video == null || !await video.exists() || await video.length() == 0) {
      return null;
    }
    // An imported source may have disappeared since the draft was saved.
    // Leave the saved files untouched and let the timeline recover the rest.
    for (final key in draft.settings.keys.toList()) {
      if (!RegExp(r'^clip[0-9]+$').hasMatch(key)) continue;
      final clip = draft.asset(key);
      if (clip == null || !await clip.exists() || await clip.length() == 0) {
        draft.settings.remove(key);
      }
    }
    return draft;
  }

  static Future<void> save({
    required File video,
    required Map<String, dynamic> settings,
    List<File> additionalVideos = const [],
    File? music,
    File? overlay,
    File? background,
  }) async {
    final root = await _root();
    await root.create(recursive: true);
    final previous = await load();
    final directory = await root.createTemp('draft-');
    final saved = Map<String, dynamic>.of(settings);
    final sources = {
      'video': video,
      for (final (i, file) in additionalVideos.indexed) 'clip${i + 1}': file,
      'music': music,
      'overlay': overlay,
      'background': background,
    };
    final revision = directory.uri.pathSegments
        .where((part) => part.isNotEmpty)
        .last;
    final pointerTemp = File('${root.path}/$revision.pointer');
    try {
      for (final entry in sources.entries) {
        final source = entry.value;
        if (source == null) continue;
        final extension =
            RegExp(r'\.[a-zA-Z0-9]+$').firstMatch(source.path)?.group(0) ??
            switch (entry.key) {
              'music' => '.mp3',
              'overlay' => '.jpg',
              _ => '.mp4',
            };
        final name = '${entry.key}$extension';
        await source.copy('${directory.path}/$name');
        saved[entry.key] = name;
      }
      await File(
        '${directory.path}/settings.json',
      ).writeAsString(jsonEncode(saved));
      await pointerTemp.writeAsString(revision, flush: true);
      await pointerTemp.rename('${root.path}/current');
    } catch (_) {
      if (await pointerTemp.exists()) await pointerTemp.delete();
      if (await directory.exists()) await directory.delete(recursive: true);
      rethrow;
    }
    if (previous != null) {
      try {
        await previous.directory.delete(recursive: true);
      } on FileSystemException {
        // The new draft has already been saved.
      }
    }
  }
}
