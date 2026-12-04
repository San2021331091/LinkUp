import 'dart:io';

Future<void> main(List<String> arguments) async {
  final root = File.fromUri(Platform.script).parent.parent;
  final source = arguments.isEmpty
      ? File('${root.path}/.env')
      : File(arguments.single);
  final destination = File('${root.path}/assets/.env.client');
  final clientSetting = RegExp(
    r'^\s*(?:export\s+)?(?:SUPABASE_URL|SUPABASE_PROJECT_ID|SUPABASE_(?:ANON|PUBLISHABLE)_KEY|'
    r'NETLIFY_URL|LIVE_SIGNALING_URL|IMG_BB_API_KEY|AD(?:MOB|MOV)_[A-Z0-9_]+|UNITY_ADS_[A-Z0-9_]+|'
    r'CLOUDFLARE_ACCOUNT_ID|JAMENDO_CLIENT_ID|OPENROUTER_(?:API_KEY|MODEL)|TAVILY_API_KEY)\s*=',
  );
  final settings = (await source.readAsLines()).where(clientSetting.hasMatch);
  await destination.writeAsString('${settings.join('\n')}\n', flush: true);
}
