// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:hybrid_ai_chat/main.dart';

void main() {
  testWidgets('Hybrid AI renders smoke test', (WidgetTester tester) async {
    // Build our app and trigger a frame.
    await tester.pumpWidget(const HybridAiApp());

    // Verify that our counter starts at 0.
    expect(find.text('Hybrid AI'), findsOneWidget);
    expect(find.text('Message AI...'), findsOneWidget);

    // Verify the attachment menu is available.
    expect(find.byIcon(Icons.attach_file_rounded), findsOneWidget);

    await tester.tap(find.text('Attach'));
    await tester.pumpAndSettle();

    expect(find.text('Attach file / PDF'), findsOneWidget);
    expect(find.byIcon(Icons.image_rounded), findsOneWidget);
  });
}
