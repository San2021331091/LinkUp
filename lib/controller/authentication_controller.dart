import 'dart:io';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:flutter/material.dart';
import 'package:vibely/models/user.dart';
import 'package:vibely/screens/home_screen.dart';
import 'package:vibely/screens/login_screen.dart';
import 'package:vibely/utils/friendly_error.dart';
import 'package:vibely/utils/img_upload.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show OAuthProvider;

class AuthenticationController extends GetxController {
  static AuthenticationController instanceAuth = Get.find();

  final Rx<File?> _pickedFile = Rx<File?>(null);
  File? get profileImage => _pickedFile.value;

  final RxBool isLoading = false.obs;
  final RxBool obscurePassword = true.obs;
  bool handlingPasswordSignIn = false;

  // ====================== IMAGE PICKERS ======================
  Future<void> chooseImageFromGallery() async {
    final pickedImageFile = await ImagePicker().pickImage(
      source: ImageSource.gallery,
    );

    if (pickedImageFile != null) {
      _pickedFile.value = File(pickedImageFile.path);
      Get.snackbar(
        "Profile Image",
        "You have successfully selected your profile image from gallery",
      );
    }
  }

  Future<void> checkUserLoggedIn() async {
    if (SupabaseAuth.maybeClient?.auth.currentUser == null) {
      Get.offAll(() => const LoginScreen());
      return;
    }
    await completeOAuthSignIn();
  }

  Future<void> captureImageWithCamera() async {
    final pickedImageFile = await ImagePicker().pickImage(
      source: ImageSource.camera,
    );

    if (pickedImageFile != null) {
      _pickedFile.value = File(pickedImageFile.path);
      Get.snackbar(
        "Profile Image",
        "You have successfully captured your profile image with the camera",
      );
    }
  }

  // ====================== TOGGLE PASSWORD VISIBILITY ======================
  void togglePasswordVisibility() {
    obscurePassword.value = !obscurePassword.value;
  }

  // ====================== LOGIN ======================
  Future<void> login({
    required String email,
    required String password,
    String? name,
    String? imageUrl,
  }) async {
    isLoading.value = true;
    handlingPasswordSignIn = true;
    try {
      final response = await SupabaseAuth.supabase.auth.signInWithPassword(
        email: email.trim(),
        password: password.trim(),
      );

      final user = response.user;
      if (user == null) throw Exception("Login failed");

      // Check if profile exists
      final existingUser = await SupabaseAuth.supabase
          .from('users')
          .select()
          .eq('uid', user.id)
          .maybeSingle();
      if (existingUser == null) {
        User userInfo = User(
          uid: user.id,
          name: name ?? "User_${user.id}",
          email: user.email,
          image: imageUrl,
        );
        await SupabaseAuth.supabase.from('users').insert(userInfo.toJson());
      }
      Get.snackbar(
        "Success",
        "Login successful",
        backgroundColor: Colors.green,
        colorText: Colors.white,
      );
      Get.offAll(() => const HomeScreen());
    } catch (e) {
      Get.snackbar(
        "Sign in failed",
        friendlyError(e),
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      handlingPasswordSignIn = false;
      isLoading.value = false;
    }
  }

  Future<void> signInWithProvider(OAuthProvider provider) async {
    isLoading.value = true;
    try {
      if (!await SupabaseAuth.signInWithProvider(provider)) {
        throw StateError('Could not open the sign-in browser.');
      }
    } catch (e) {
      Get.snackbar(
        'Sign in failed',
        friendlyError(e),
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      isLoading.value = false;
    }
  }

  Future<void>? _profileSetup;

  Future<void> completeOAuthSignIn() {
    return _profileSetup ??= _completeOAuthSignIn().whenComplete(() {
      _profileSetup = null;
    });
  }

  Future<void> _completeOAuthSignIn() async {
    final authUser = SupabaseAuth.supabase.auth.currentUser;
    if (authUser == null) return;

    try {
      final existingUser = await SupabaseAuth.supabase
          .from('users')
          .select('uid')
          .eq('uid', authUser.id)
          .maybeSingle();

      if (existingUser == null) {
        final metadata = authUser.userMetadata ?? const <String, dynamic>{};
        final email = authUser.email;
        final displayName =
            (metadata['full_name'] ??
                    metadata['name'] ??
                    email?.split('@').first ??
                    'LinkUp user')
                .toString()
                .trim();
        await SupabaseAuth.supabase
            .from('users')
            .upsert(
              {
                'uid': authUser.id,
                'name': displayName.isEmpty ? 'LinkUp user' : displayName,
                'email': email,
                'image': metadata['avatar_url'] is String
                    ? metadata['avatar_url']
                    : metadata['picture'] is String
                    ? metadata['picture']
                    : null,
                'followers_count': 0,
                'following': <String>[],
              },
              onConflict: 'uid',
              ignoreDuplicates: true,
            );
      }

      if (SupabaseAuth.currentUserId == authUser.id &&
          Get.currentRoute != '/ResetPasswordScreen' &&
          Get.currentRoute != '/HomeScreen') {
        Get.offAll(() => const HomeScreen());
      }
    } catch (e) {
      Get.offAll(() => const LoginScreen());
      Get.snackbar(
        'Profile setup failed',
        friendlyError(e),

        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    }
  }

  Future<void> sendPasswordReset(String email) async {
    isLoading.value = true;
    try {
      await SupabaseAuth.sendPasswordResetEmail(email);
      Get.snackbar(
        'Reset link sent',
        'Check your email for a link to reset your password.',
        backgroundColor: Colors.green,
        colorText: Colors.white,
      );
    } catch (e) {
      Get.snackbar(
        'Could not send reset link',
        friendlyError(e),
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      isLoading.value = false;
    }
  }

  // ====================== LOGOUT ======================
  Future<void> logout() async {
    try {
      await SupabaseAuth.signOut();
      Get.offAll(() => const LoginScreen());
      Get.snackbar("Logged out", "You have been logged out");
    } catch (e) {
      Get.snackbar('Logout failed', friendlyError(e));
    }
  }

  // ====================== REGISTER / SIGN UP ======================
  Future<void> register({
    required String name,
    required String email,
    required String password,
  }) async {
    isLoading.value = true;

    try {
      // Sign up user with Supabase
      final authResponse = await SupabaseAuth.signUp(
        email: email.trim(),
        password: password.trim(),
      );

      final supabaseUser = authResponse.user;
      if (supabaseUser == null) throw Exception("Sign up failed");

      // Upload profile image if selected
      String? imageUrl;
      if (profileImage != null) {
        imageUrl = await uploadImageToImgBB(profileImage!);
      }

      Get.snackbar(
        "Success",
        "You have successfully signed up.",
        backgroundColor: Colors.green,
        colorText: Colors.white,
      );

      // Navigate to LoginScreen with optional info
      Get.offAll(
        () => LoginScreen(name: name, email: email, imageUrl: imageUrl),
      );
    } catch (e) {
      Get.snackbar(
        'Sign up failed',
        friendlyError(e),
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      isLoading.value = false;
    }
  }
}
