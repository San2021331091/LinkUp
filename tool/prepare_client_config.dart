import 'dart:io';

/// Copies only public client settings from the root .env into
/// assets/.env (bundled with the app).
///
/// Server secrets must never be added here: OPENROUTER_API_KEY,
/// TAVILY_API_KEY, MAGICHOUR_API_KEY, CLOUDINARY_URL,
/// FIREBASE_SERVICE_ACCOUNT and SUPABASE_SERVICE_ROLE_KEY live on the
/// Cloudflare Worker (see api/README.md). If any of those were shipped
/// in an earlier APK, rotate them.
Future<void> main(List<String> arguments) async {
  final root = File.fromUri(Platform.script).parent.parent;
  final source = arguments.isEmpty
      ? File('${root.path}/.env')
      : File(arguments.single);
  final destination = File('${root.path}/assets/.env');
  final clientSetting = RegExp(
    r'^\s*(?:export\s+)?(?:SUPABASE_URL|SUPABASE_PROJECT_ID|SUPABASE_(?:ANON|PUBLISHABLE)_KEY|'
    r'LINKUP_API_URL|NETLIFY_URL|IMG_BB_API_KEY|AD(?:MOB|MOV)_[A-Z0-9_]+|UNITY_ADS_[A-Z0-9_]+|'
    r'JAMENDO_CLIENT_ID)\s*=',
  );
  final settings = (await source.readAsLines()).where(clientSetting.hasMatch);
  await destination.writeAsString('${settings.join('\n')}\n', flush: true);
}
