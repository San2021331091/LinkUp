import 'package:get/get.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;
import 'package:vibely/models/user.dart';
import 'package:vibely/authentication/supabase_auth.dart';

class SearchControllerX extends GetxController {
  SupabaseClient? get _supabase => SupabaseAuth.maybeClient;

  RxList<User> users = <User>[].obs;
  RxBool isLoading = false.obs;

  /// search users
  Future<void> searchUsers(String query) async {
    final normalizedQuery = query.trim();
    if (normalizedQuery.isEmpty) {
      users.clear();
      return;
    }

    final supabase = _supabase;
    if (supabase == null) return;

    try {
      isLoading.value = true;

      final compactCode = normalizedQuery.replaceAll('-', '');
      final isReferralCode = RegExp(r'^\d{5}$').hasMatch(compactCode);
      if (isReferralCode) {
        final referralResponse = await supabase
            .from('users')
            .select()
            .eq('referral_code', compactCode)
            .limit(20);
        final referralResults = (referralResponse as List)
            .map((e) => User.fromMap(e))
            .toList();
        users.assignAll(referralResults);
        return;
      }

      final response = await supabase
          .from('users')
          .select()
          .ilike('name', '%$normalizedQuery%')
          .limit(20);

      final results = (response as List).map((e) => User.fromMap(e)).toList();

      users.assignAll(results);
    } catch (e) {
      debugPrint("Search error: $e");
    } finally {
      isLoading.value = false;
    }
  }
}
