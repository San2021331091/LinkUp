import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibely/screens/legal_information_screen.dart';

void main() {
  testWidgets('privacy and terms screens render on phone and wide layouts', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final size in [const Size(390, 844), const Size(1024, 768)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;

      await tester.pumpWidget(const MaterialApp(home: PrivacyPolicyScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Privacy policy'), findsWidgets);
      expect(find.text('Information you provide'), findsOneWidget);

      await tester.drag(find.byType(Scrollable).first, const Offset(0, -1600));
      await tester.pumpAndSettle();
      expect(find.text('Retention and changes'), findsOneWidget);

      await tester.pumpWidget(const MaterialApp(home: TermsOfServiceScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Terms of service'), findsWidgets);
      expect(find.text('Using LinkUp'), findsOneWidget);

      await tester.drag(find.byType(Scrollable).first, const Offset(0, -1600));
      await tester.pumpAndSettle();
      expect(find.text('Questions'), findsOneWidget);
    }
  });
}
