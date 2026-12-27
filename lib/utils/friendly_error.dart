import 'package:vibely/services/linkup_api_service.dart';

/// Turns any error into a clean message a normal app would show:
/// no exception class names, provider names, HTTP codes, or log
/// lines. Known cases (wrong password, no internet, rate limit)
/// get their own plain wording; everything else falls back to a
/// friendly retry message.
String friendlyError(
  Object error, {
  String fallback = 'Something went wrong. Please try again in a moment.',
}) {
  final lower = error.toString().toLowerCase();
  if (lower.contains('invalid login credentials') ||
      lower.contains('invalid email or password')) {
    return 'Wrong email or password. Please check and try again.';
  }
  if (lower.contains('email not confirmed')) {
    return 'Please confirm your email first, then sign in.';
  }
  if (lower.contains('already registered') ||
      lower.contains('already exists') ||
      lower.contains('user already')) {
    return 'An account with this email already exists. Try signing in.';
  }
  if (lower.contains('password should be') ||
      lower.contains('weak password') ||
      lower.contains('password is too short')) {
    return 'Please choose a stronger password.';
  }
  if (lower.contains('rate limit') || lower.contains('too many requests')) {
    return 'Too many attempts. Please wait a moment and try again.';
  }
  if (lower.contains('socket') ||
      lower.contains('connection') ||
      lower.contains('network') ||
      lower.contains('timed out') ||
      lower.contains('timeout') ||
      lower.contains('failed host lookup')) {
    return 'No internet connection. Check your connection and try again.';
  }
  final cleaned = LinkUpApiException.friendlyMessage(error);
  if (cleaned.startsWith('Something went wrong')) return fallback;
  return cleaned;
}
