import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:vibely/controller/authentication_controller.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loading;
  late final Timer _navigationTimer;

  @override
  void initState() {
    super.initState();
    _loading = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1050),
    )..repeat();
    _navigationTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) AuthenticationController.instanceAuth.checkUserLoggedIn();
    });
  }

  @override
  void dispose() {
    _navigationTimer.cancel();
    _loading.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF102A43),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF1B365D), Color(0xFF102A43), Color(0xFF071426)],
            ),
          ),
          child: SizedBox.expand(
            child: SafeArea(
              child: Align(
                alignment: const Alignment(0, -0.14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Container(
                          width: 78,
                          height: 78,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(26),
                            color: const Color(0xFF795CFB),
                          ),
                          child: const Icon(
                            Icons.play_arrow_rounded,
                            size: 51,
                            color: Colors.white,
                          ),
                        ),
                        const Positioned(
                          top: -8,
                          right: -7,
                          child: SizedBox.square(
                            dimension: 22,
                            child: CustomPaint(painter: _Signal()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 31),
                    const Text(
                      'LinkUp',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 40,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    const Text(
                      'Create • Watch • Earn',
                      style: TextStyle(
                        color: Color(0xFFE0D6FF),
                        fontSize: 14,
                        letterSpacing: 1,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Semantics(
                      label: 'Loading LinkUp',
                      child: AnimatedBuilder(
                        animation: _loading,
                        builder: (context, _) {
                          final active = (_loading.value * 3).floor();
                          return Row(
                            mainAxisSize: MainAxisSize.min,
                            children: List.generate(3, (index) {
                              return AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                width: index == active ? 19 : 7,
                                height: 7,
                                margin: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: index == active
                                      ? const Color(0xFFCBBBFF)
                                      : const Color(0xFF856CF5),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              );
                            }),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Signal extends CustomPainter {
  const _Signal();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFFFFD446)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 3;
    canvas.drawArc(
      const Rect.fromLTWH(-4, 8, 21, 21),
      -1.22,
      0.9,
      false,
      paint,
    );
    canvas.drawArc(
      const Rect.fromLTWH(1, 2, 20, 20),
      -1.16,
      0.76,
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(_Signal oldDelegate) => false;
}
