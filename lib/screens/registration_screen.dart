import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/controller/authentication_controller.dart';
import 'package:vibely/screens/legal_information_screen.dart';
import 'package:vibely/screens/login_screen.dart';
import 'package:vibely/widgets/form_validate.dart';
import 'package:vibely/widgets/input_text_widget.dart';

class RegistrationScreen extends StatefulWidget {
  const RegistrationScreen({super.key});

  @override
  State<RegistrationScreen> createState() => _RegistrationScreenState();
}

class _RegistrationScreenState extends State<RegistrationScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();

  final TextEditingController nameTextEditingController =
      TextEditingController();
  final TextEditingController emailTextEditingController =
      TextEditingController();
  final TextEditingController passWordTextEditingController =
      TextEditingController();

  final FormValidate formValidate = FormValidate();

  final AuthenticationController authenticationController =
      AuthenticationController.instanceAuth;

  late AnimationController _animController;
  late Animation<double> _fadeAnim;
  late Animation<Offset> _slideAnim;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _fadeAnim = CurvedAnimation(parent: _animController, curve: Curves.easeOut);
    _slideAnim = Tween<Offset>(
      begin: const Offset(0, 0.08),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _animController, curve: Curves.easeOut));
    _animController.forward();
  }

  @override
  void dispose() {
    _animController.dispose();
    nameTextEditingController.dispose();
    emailTextEditingController.dispose();
    passWordTextEditingController.dispose();
    super.dispose();
  }

  void handleSignUp() {
    if (_formKey.currentState!.validate()) {
      authenticationController.register(
        name: nameTextEditingController.text.trim(),
        email: emailTextEditingController.text.trim(),
        password: passWordTextEditingController.text.trim(),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isTablet = size.width > 600;
    final horizontalPad = isTablet ? size.width * 0.15 : 24.0;

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPad),
            child: Form(
              key: _formKey,
              child: FadeTransition(
                opacity: _fadeAnim,
                child: SlideTransition(
                  position: _slideAnim,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(height: size.height * 0.055),

                      // ── Heading ──────────────────────────────────
                      Text(
                        "Create Account",
                        style: GoogleFonts.poppins(
                          fontSize: isTablet ? 32 : 26,
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        "Join LinkUp today",
                        style: GoogleFonts.poppins(
                          fontSize: isTablet ? 16 : 14,
                          color: Colors.white70,
                        ),
                      ),

                      const SizedBox(height: 12),
                      Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'By creating an account, you agree to our ',
                            style: GoogleFonts.poppins(
                              color: Colors.white60,
                              fontSize: 11,
                            ),
                          ),
                          TextButton(
                            onPressed: () =>
                                Get.to(() => const TermsOfServiceScreen()),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text(
                              'Terms',
                              style: TextStyle(
                                color: Color(0xFFBFDBFE),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            ' and ',
                            style: GoogleFonts.poppins(
                              color: Colors.white60,
                              fontSize: 11,
                            ),
                          ),
                          TextButton(
                            onPressed: () =>
                                Get.to(() => const PrivacyPolicyScreen()),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text(
                              'Privacy Policy',
                              style: TextStyle(
                                color: Color(0xFFBFDBFE),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 24),

                      // ── Avatar picker ──────────────────────────
                      Stack(
                        alignment: Alignment.bottomRight,
                        children: [
                          Obx(
                            () => Container(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: const Color(0xFF3B82F6),
                                  width: 3,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: const Color(
                                      0xFF3B82F6,
                                    ).withValues(alpha: 0.3),
                                    blurRadius: 20,
                                    spreadRadius: 2,
                                  ),
                                ],
                              ),
                              child: CircleAvatar(
                                radius: isTablet ? 70 : 54,
                                backgroundImage:
                                    authenticationController.profileImage !=
                                        null
                                    ? FileImage(
                                        authenticationController.profileImage!,
                                      )
                                    : const AssetImage(
                                            'assets/default_avatar.png',
                                          )
                                          as ImageProvider,
                              ),
                            ),
                          ),
                          GestureDetector(
                            onTap: () => _showImagePicker(context),
                            child: Container(
                              height: 36,
                              width: 36,
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  colors: [
                                    Color(0xFF3B82F6),
                                    Color(0xFF8B5CF6),
                                  ],
                                ),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 2,
                                ),
                              ),
                              child: const Icon(
                                Icons.camera_alt_rounded,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                          ),
                        ],
                      ),

                      SizedBox(height: size.height * 0.03),

                      // ── Glass card ───────────────────────────────
                      ClipRRect(
                        borderRadius: BorderRadius.circular(28),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                          child: Container(
                            padding: const EdgeInsets.all(24),
                            decoration: BoxDecoration(
                              color: const Color(
                                0xFF0F172A,
                              ).withValues(alpha: 0.22),
                              borderRadius: BorderRadius.circular(28),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.2),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Username
                                InputTextWidget(
                                  textEditingController:
                                      nameTextEditingController,
                                  labelString: "Username",
                                  icondata: Icons.person_outline,
                                  isObscure: false,
                                  validator: formValidate.validateName,
                                ),

                                const SizedBox(height: 16),

                                // Email
                                InputTextWidget(
                                  textEditingController:
                                      emailTextEditingController,
                                  labelString: "Email address",
                                  icondata: Icons.email_outlined,
                                  isObscure: false,
                                  validator: formValidate.validateEmail,
                                ),

                                const SizedBox(height: 16),

                                // Password
                                Obx(
                                  () => InputTextWidget(
                                    textEditingController:
                                        passWordTextEditingController,
                                    labelString: "Password",
                                    icondata: Icons.lock_outline,
                                    isObscure: authenticationController
                                        .obscurePassword
                                        .value,
                                    validator: formValidate.validatePassword,
                                    suffixIcon: IconButton(
                                      icon: Icon(
                                        authenticationController
                                                .obscurePassword
                                                .value
                                            ? Icons.visibility_off_outlined
                                            : Icons.visibility_outlined,
                                      ),
                                      onPressed: authenticationController
                                          .togglePasswordVisibility,
                                    ),
                                  ),
                                ),

                                const SizedBox(height: 28),

                                // Sign up button / loader
                                Obx(
                                  () => authenticationController.isLoading.value
                                      ? const Center(
                                          child: SizedBox(
                                            height: 52,
                                            width: 52,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 3,
                                              color: Color(0xFF60A5FA),
                                            ),
                                          ),
                                        )
                                      : _GradientButton(
                                          label: "Create Account",
                                          onTap: handleSignUp,
                                        ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 24),

                      // ── Login link ────────────────────────────────
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              "Already have an account?",
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.poppins(
                                color: Colors.white70,
                                fontSize: 14,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => Get.off(() => const LoginScreen()),
                            child: Text(
                              "Sign In",
                              style: GoogleFonts.poppins(
                                fontSize: 14,
                                color: const Color(0xFFE0E7FF),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),

                      SizedBox(height: size.height * 0.04),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showImagePicker(BuildContext ctx) {
    showModalBottomSheet(
      context: ctx,
      backgroundColor: const Color(0xFF1E293B),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: 4,
              width: 40,
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFF3B82F6),
                child: Icon(Icons.camera_alt, color: Colors.white, size: 20),
              ),
              title: Text(
                "Camera",
                style: GoogleFonts.poppins(color: Colors.white),
              ),
              onTap: () async {
                Navigator.pop(ctx);
                await authenticationController.captureImageWithCamera();
              },
            ),
            ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFF8B5CF6),
                child: Icon(Icons.photo_library, color: Colors.white, size: 20),
              ),
              title: Text(
                "Gallery",
                style: GoogleFonts.poppins(color: Colors.white),
              ),
              onTap: () async {
                Navigator.pop(ctx);
                await authenticationController.chooseImageFromGallery();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

// ── Shared gradient button ─────────────────────────────────────────────────
class _GradientButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _GradientButton({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 54,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF3B82F6).withValues(alpha: 0.4),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Center(
            child: Text(
              label,
              style: GoogleFonts.poppins(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
