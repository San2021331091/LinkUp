import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/controller/authentication_controller.dart';

const _ink = Color(0xFF18275E);
const _paper = Color(0xFFFFFFFF);
const _blue = Color(0xFFB6DCFF);
const _playBlue = Color(0xFF4A83F2);
const _coral = Color(0xFFFF9AB0);
const _muted = Color(0xFFD0D9F2);

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entranceController;
  late final Animation<double> _markFade;
  late final Animation<double> _markScale;
  late final Animation<double> _contentFade;
  late final Animation<Offset> _contentSlide;
  late final Animation<double> _loadingProgress;
  Timer? _navigationTimer;

  @override
  void initState() {
    super.initState();
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );
    _markFade = CurvedAnimation(
      parent: _entranceController,
      curve: const Interval(0, 0.28, curve: Curves.easeOut),
    );
    _markScale = Tween<double>(begin: 0.94, end: 1).animate(
      CurvedAnimation(
        parent: _entranceController,
        curve: const Interval(0, 0.38, curve: Curves.easeOutCubic),
      ),
    );
    _contentFade = CurvedAnimation(
      parent: _entranceController,
      curve: const Interval(0.1, 0.38, curve: Curves.easeOut),
    );
    _contentSlide =
        Tween<Offset>(begin: const Offset(0, 0.035), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _entranceController,
            curve: const Interval(0.1, 0.38, curve: Curves.easeOutCubic),
          ),
        );
    _loadingProgress = CurvedAnimation(
      parent: _entranceController,
      curve: const Interval(0.2, 1, curve: Curves.easeInOut),
    );
    _entranceController.forward();

    _navigationTimer = Timer(const Duration(milliseconds: 2400), () {
      if (!mounted) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          AuthenticationController.instanceAuth.checkUserLoggedIn();
        }
      });
    });
  }

  @override
  void dispose() {
    _navigationTimer?.cancel();
    _entranceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF060D1D),
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF060D1D), Color(0xFF0A1830), Color(0xFF10264A)],
            stops: [0, 0.56, 1],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxHeight < 650;
              final markSize = compact ? 154.0 : 184.0;
              return Padding(
                padding: const EdgeInsets.fromLTRB(26, 18, 26, 22),
                child: Column(
                  children: [
                    const _Topline(),
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 430),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FadeTransition(
                                opacity: _markFade,
                                child: ScaleTransition(
                                  scale: _markScale,
                                  child: _LinkUpMark(size: markSize),
                                ),
                              ),
                              SizedBox(height: compact ? 18 : 25),
                              FadeTransition(
                                opacity: _contentFade,
                                child: SlideTransition(
                                  position: _contentSlide,
                                  child: Column(
                                    children: [
                                      RichText(
                                        textAlign: TextAlign.center,
                                        text: TextSpan(
                                          style: GoogleFonts.manrope(
                                            color: _paper,
                                            fontSize: compact ? 43 : 50,
                                            fontWeight: FontWeight.w800,
                                            height: 1,
                                            letterSpacing: -2.8,
                                          ),
                                          children: const [
                                            TextSpan(text: 'Link'),
                                            TextSpan(
                                              text: 'Up',
                                              style: TextStyle(color: _paper),
                                            ),
                                          ],
                                        ),
                                      ),
                                      SizedBox(height: compact ? 13 : 17),
                                      Text(
                                        'Short videos. Your people.',
                                        textAlign: TextAlign.center,
                                        style: GoogleFonts.manrope(
                                          color: _paper,
                                          fontSize: compact ? 17 : 19,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: -0.35,
                                        ),
                                      ),
                                      const SizedBox(height: 7),
                                      Text(
                                        'Watch together, share a moment, or go live.',
                                        textAlign: TextAlign.center,
                                        style: GoogleFonts.manrope(
                                          color: _muted,
                                          fontSize: compact ? 12 : 13,
                                          height: 1.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    _LoadingIndicator(progress: _loadingProgress),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Topline extends StatelessWidget {
  const _Topline();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: const BoxDecoration(
            color: _coral,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 9),
        Text(
          'SHORT VIDEO / LIVE',
          style: GoogleFonts.manrope(
            color: const Color(0xFFD7DEEA),
            fontSize: 9,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.55,
          ),
        ),
        const Spacer(),
        Text(
          'FOR YOUR CIRCLE',
          style: GoogleFonts.manrope(
            color: const Color(0xFFD2DCF3),
            fontSize: 9,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.8,
          ),
        ),
      ],
    );
  }
}

class _LinkUpMark extends StatelessWidget {
  const _LinkUpMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: const CustomPaint(painter: _LinkUpMarkPainter()),
    );
  }
}

class _LinkUpMarkPainter extends CustomPainter {
  const _LinkUpMarkPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 184, size.height / 184);

    _drawBubble(
      canvas,
      const Rect.fromLTWH(19, 32, 115, 91),
      color: _blue,
      tailOnLeft: true,
    );
    _drawBubble(
      canvas,
      const Rect.fromLTWH(71, 61, 96, 88),
      color: _coral,
      tailOnLeft: false,
    );

    canvas.drawCircle(const Offset(92, 91), 24, Paint()..color = _ink);
    canvas.drawCircle(const Offset(92, 91), 20, Paint()..color = _playBlue);
    final play = Path()
      ..moveTo(88, 81)
      ..quadraticBezierTo(86, 80, 86, 84)
      ..lineTo(86, 98)
      ..quadraticBezierTo(86, 102, 90, 100)
      ..lineTo(101, 93)
      ..quadraticBezierTo(104, 91, 101, 89)
      ..close();
    canvas.drawPath(play, Paint()..color = _paper);

    canvas.restore();
  }

  void _drawBubble(
    Canvas canvas,
    Rect rect, {
    required Color color,
    required bool tailOnLeft,
  }) {
    final corner = 22.0;
    final path = Path()
      ..moveTo(rect.left + corner, rect.top)
      ..lineTo(rect.right - corner, rect.top)
      ..quadraticBezierTo(rect.right, rect.top, rect.right, rect.top + corner)
      ..lineTo(rect.right, rect.bottom - corner)
      ..quadraticBezierTo(
        rect.right,
        rect.bottom,
        rect.right - corner,
        rect.bottom,
      );
    if (tailOnLeft) {
      path
        ..lineTo(rect.left + 51, rect.bottom)
        ..lineTo(rect.left + 27, rect.bottom + 17)
        ..lineTo(rect.left + 34, rect.bottom - 1);
    } else {
      path
        ..lineTo(rect.right - 48, rect.bottom)
        ..lineTo(rect.right - 25, rect.bottom + 17)
        ..lineTo(rect.right - 31, rect.bottom - 1);
    }
    path
      ..lineTo(rect.left + corner, rect.bottom)
      ..quadraticBezierTo(
        rect.left,
        rect.bottom,
        rect.left,
        rect.bottom - corner,
      )
      ..lineTo(rect.left, rect.top + corner)
      ..quadraticBezierTo(rect.left, rect.top, rect.left + corner, rect.top)
      ..close();

    canvas.drawPath(path, Paint()..color = const Color(0xFF111C2C));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 4
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke,
    );
    canvas.drawCircle(
      Offset(rect.left + 19, rect.top + 20),
      3.5,
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _LinkUpMarkPainter oldDelegate) => false;
}

class _LoadingIndicator extends StatelessWidget {
  const _LoadingIndicator({required this.progress});

  final Animation<double> progress;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Column(
        children: [
          SizedBox(
            width: 126,
            child: AnimatedBuilder(
              animation: progress,
              builder: (context, _) => LinearProgressIndicator(
                value: progress.value,
                minHeight: 2,
                borderRadius: BorderRadius.circular(2),
                color: _blue,
                backgroundColor: const Color(0x66FFFFFF),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'GETTING YOUR FEED READY',
            style: GoogleFonts.manrope(
              color: const Color(0xFFD2DCF3),
              fontSize: 8,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}
