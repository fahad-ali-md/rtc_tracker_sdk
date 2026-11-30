import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_tracker_sdk_example/main.dart';

void main() {
  testWidgets('example opens without connecting or requesting permissions', (
    tester,
  ) async {
    await tester.pumpWidget(const ExampleApp());
    expect(find.text('RTC SDK example'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Join demo room'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
