import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_dex/views/dex/gleec_market_view.dart';

void main() {
  testWidgets('8762 is the default and its form survives viewing 6133', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: DexNetworkSelector(
            komodo: TextField(),
            gleec: Text('6133 quotes'),
          ),
        ),
      ),
    );
    expect(find.text('6133 quotes'), findsNothing);
    await tester.enterText(find.byType(TextField), '12.5');
    await tester.tap(find.text('GLEEC 6133'));
    await tester.pump();
    expect(find.text('6133 quotes'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Komodo 8762'));
    await tester.pump();
    expect(find.text('12.5'), findsOneWidget);
    expect(find.text('6133 quotes'), findsNothing);
  });
}
