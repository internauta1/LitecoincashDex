import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_ui_kit/komodo_ui_kit.dart';

void main() {
  testWidgets(
    'a failed wallet statistic displays its status without a number',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatisticCard(
              caption: const Text('All-time Profit'),
              valueText: 'Unavailable',
            ),
          ),
        ),
      );
      expect(find.text('Unavailable'), findsOneWidget);
    },
  );
}
