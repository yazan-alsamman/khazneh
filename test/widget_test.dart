import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/main.dart';

void main() {
  testWidgets('sign-in requires credentials and hides both passwords', (
    tester,
  ) async {
    await tester.pumpWidget(const VaultApp());
    await tester.pumpAndSettle();

    final fields = tester.widgetList<EditableText>(find.byType(EditableText));
    expect(fields.map((field) => field.obscureText), [false, true, true]);
    await tester.tap(find.text('فتح الخزنة'));
    await tester.pumpAndSettle();
    expect(find.text('أدخل بريدك.'), findsOneWidget);
  });
}
