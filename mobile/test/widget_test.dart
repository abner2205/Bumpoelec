import 'package:bumpoelec_mobile/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Renderiza el esqueleto base de Bumpoelec', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const BumpoelecApp());

    expect(find.text('Bumpoelec'), findsOneWidget);
    expect(find.text('Bumpoelec — Base Móvil'), findsOneWidget);
  });
}
