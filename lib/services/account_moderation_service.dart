import 'package:vibely/authentication/supabase_auth.dart';

class AccountModerationService {
  static Future<void> ensureCurrentUserCanPost() async {
    final client = SupabaseAuth.maybeClient;
    final user = client?.auth.currentUser;
    if (client == null || user == null) {
      throw Exception('Sign in before posting.');
    }

    try {
      final profile = await client
          .from('users')
          .select('is_banned')
          .eq('uid', user.id)
          .maybeSingle();
      if (profile?['is_banned'] == true) {
        throw Exception(
          'This account is banned from posting videos and statuses.',
        );
      }
    } catch (error) {
      final message = error.toString();
      if (message.contains('is_banned') || message.contains('42703')) {
        throw Exception(
          'Account moderation is not installed yet. Apply the admin moderation SQL migration, then try again.',
        );
      }
      rethrow;
    }
  }
}
