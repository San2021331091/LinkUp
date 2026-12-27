import 'package:flutter/material.dart';

class PrivacyPolicyScreen extends StatelessWidget {
  const PrivacyPolicyScreen({super.key});

  @override
  Widget build(BuildContext context) => const _LegalDocumentScreen(
    title: 'Privacy policy',
    subtitle: 'A clear overview of information used by LinkUp.',
    icon: Icons.shield_outlined,
    sections: [
      _LegalSection(
        title: 'Information you provide',
        body:
            'When you create an account or use LinkUp, you may provide account details such as your name, email address, profile image, and social links. Content you choose to upload or share can include videos, captions, comments, status updates, and messages to support.',
      ),
      _LegalSection(
        title: 'Information from app use',
        body:
            'LinkUp processes information needed to run features you use, such as likes, follows, comments, saved videos, creator activity, and notification preferences. If you enable push notifications, your device may provide a notification token.',
      ),
      _LegalSection(
        title: 'How information is used',
        body:
            'Information is used to provide and maintain your account, show profiles and content, support social features, respond to requests, protect the service, and operate creator features. The information involved depends on which features you choose to use.',
      ),
      _LegalSection(
        title: 'What is visible to others',
        body:
            'Profile details and content you publish may be visible to other users. Your likes, comments, follows, and other interactions may also be shown as part of LinkUp features. Please avoid posting information you want to keep private.',
      ),
      _LegalSection(
        title: 'Service providers',
        body:
            'LinkUp uses third-party services to support features such as account authentication, hosting, notifications, media, and advertising. Information needed for those features may be handled by the relevant provider under its own privacy terms.',
      ),
      _LegalSection(
        title: 'Your choices and requests',
        body:
            'You can review and update some profile information in the app, manage notification permissions in your device settings, and choose what you publish. For questions or requests about your account information, contact us through Help & Support in LinkUp.',
      ),
      _LegalSection(
        title: 'Retention and changes',
        body:
            'Information is kept for as long as needed to provide LinkUp and meet operational or legal requirements. This policy may be updated as the app changes; the latest version will be available in the app.',
      ),
    ],
  );
}

class TermsOfServiceScreen extends StatelessWidget {
  const TermsOfServiceScreen({super.key});

  @override
  Widget build(BuildContext context) => const _LegalDocumentScreen(
    title: 'Terms of service',
    subtitle: 'The basics for using LinkUp and sharing content.',
    icon: Icons.description_outlined,
    sections: [
      _LegalSection(
        title: 'Using LinkUp',
        body:
            'By creating an account or using LinkUp, you agree to use the app responsibly and follow these terms and applicable laws. If you do not agree, do not use the service.',
      ),
      _LegalSection(
        title: 'Your account',
        body:
            'Keep your sign-in details secure and make sure the information you provide is accurate. You are responsible for activity carried out through your account. Contact LinkUp support if you believe your account has been accessed without permission.',
      ),
      _LegalSection(
        title: 'Your content',
        body:
            'You keep the rights you hold in content you create. When you post or upload content, you give LinkUp permission to store, process, and display it as needed to operate the app and the features you choose to use. Make sure you have the rights and permissions needed to share it.',
      ),
      _LegalSection(
        title: 'Community and safety',
        body:
            'Do not use LinkUp to break the law, infringe someone else’s rights, impersonate others, distribute harmful software, harass people, or post content that violates applicable rules. Do not attempt to disrupt or gain unauthorized access to the service.',
      ),
      _LegalSection(
        title: 'Public sharing and moderation',
        body:
            'Content and profile information you publish may be seen by other users and can be copied or shared outside LinkUp. We may review, restrict, or remove content or accounts when needed to protect users, comply with law, or enforce these terms.',
      ),
      _LegalSection(
        title: 'Third-party services and creator features',
        body:
            'Some app features rely on third-party services and are subject to their terms and availability. Creator rewards, advertising, and wallet features may have additional requirements; using LinkUp does not guarantee earnings or rewards.',
      ),
      _LegalSection(
        title: 'Availability and updates',
        body:
            'We may change, pause, or discontinue parts of LinkUp as the service develops. We may also update these terms. Continued use after an update means you accept the revised terms.',
      ),
      _LegalSection(
        title: 'Questions',
        body:
            'For help with these terms or your account, contact us through the Help & Support section in the app.',
      ),
    ],
  );
}

class _LegalSection {
  const _LegalSection({required this.title, required this.body});

  final String title;
  final String body;
}

class _LegalDocumentScreen extends StatelessWidget {
  const _LegalDocumentScreen({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.sections,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final List<_LegalSection> sections;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF081226),
      appBar: AppBar(
        title: Text(title),
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
      ),
      body: Stack(
        children: [
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color(0xFF0B1530),
                    Color(0xFF111A3A),
                    Color(0xFF211547),
                  ],
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final horizontalPadding = constraints.maxWidth < 480
                    ? 16.0
                    : 28.0;
                return SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    12,
                    horizontalPadding,
                    32,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 820),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _DocumentHeader(
                            title: title,
                            subtitle: subtitle,
                            icon: icon,
                          ),
                          const SizedBox(height: 18),
                          for (var index = 0; index < sections.length; index++)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: _DocumentSection(
                                number: index + 1,
                                section: sections[index],
                              ),
                            ),
                          const SizedBox(height: 4),
                          Text(
                            'Need help? Open Help & Support from your profile.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.62),
                              fontSize: 13,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _DocumentHeader extends StatelessWidget {
  const _DocumentHeader({
    required this.title,
    required this.subtitle,
    required this.icon,
  });

  final String title;
  final String subtitle;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: const Color(0xFF121D3A).withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF3B82F6).withValues(alpha: 0.12),
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            height: 58,
            width: 58,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
              ),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Icon(icon, color: Colors.white, size: 29),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.68),
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DocumentSection extends StatelessWidget {
  const _DocumentSection({required this.number, required this.section});

  final int number;
  final _LegalSection section;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFF101A32).withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.075)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 30,
            width: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xFF3B82F6).withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$number',
              style: const TextStyle(
                color: Color(0xFF93C5FD),
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  section.title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  section.body,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.73),
                    fontSize: 13,
                    height: 1.65,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
