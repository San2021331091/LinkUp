import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:vibely/services/notification_service.dart';

class SupabaseAuth {
  static late final SupabaseClient supabase;
  static bool _isInitialized = false;

  static SupabaseClient? get maybeClient => _isInitialized ? supabase : null;

  static String get currentUserId =>
      _isInitialized ? (supabase.auth.currentUser?.id ?? "") : "";

  static const String authRedirectUrl = 'linkup://auth-callback/';

  /// Initialize Supabase once at app start
  static Future<void> initialize() async {
    // Dotenv should be already loaded in main.dart
    final url = dotenv.env['SUPABASE_URL'];
    final key =
        dotenv.env['SUPABASE_PUBLISHABLE_KEY'] ??
        dotenv.env['SUPABASE_ANON_KEY'];

    if (url == null || key == null) {
      throw Exception("Supabase URL or client key is missing");
    }

    await Supabase.initialize(url: url, publishableKey: key);

    supabase = Supabase.instance.client;
    _isInitialized = true;
    debugPrint("Supabase initialized successfully!");
  }

  // ====================== AUTH METHODS ======================

  static Future<AuthResponse> signUp({
    required String email,
    required String password,
  }) async {
    return await supabase.auth.signUp(email: email, password: password);
  }

  static Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    return await supabase.auth.signInWithPassword(
      email: email,
      password: password,
    );
  }

  static Future<bool> signInWithProvider(OAuthProvider provider) async {
    return supabase.auth.signInWithOAuth(
      provider,
      redirectTo: authRedirectUrl,
      authScreenLaunchMode: LaunchMode.externalApplication,
    );
  }

  static Future<void> sendPasswordResetEmail(String email) async {
    await supabase.auth.resetPasswordForEmail(
      email.trim(),
      redirectTo: authRedirectUrl,
    );
  }

  static Future<void> signOut() async {
    try {
      await NotificationService.unregisterCurrentDeviceToken();
      await supabase.auth.signOut();
      debugPrint("User signed out successfully!");
    } catch (e) {
      debugPrint("Sign out failed: $e");
      rethrow;
    }
  }
}
