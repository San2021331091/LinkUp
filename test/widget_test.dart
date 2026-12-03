import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibely/app.dart';

void main() {
  testWidgets('LinkUp opens on the branded splash', (tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.text('LinkUp'), findsOneWidget);
    expect(find.text('Create • Watch • Earn'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
