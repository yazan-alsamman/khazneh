import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/main.dart';
import 'package:vault/vault.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('sign-in requires credentials and hides both passwords', (
    tester,
  ) async {
    await tester.pumpWidget(const VaultApp());
    await tester.pumpAndSettle();

    final fields = tester.widgetList<EditableText>(find.byType(EditableText));
    expect(fields.map((field) => field.obscureText), [false, true, true]);
    await tester.tap(find.text('ربط هذا الجهاز'));
    await tester.pumpAndSettle();
    expect(find.text('أدخل بريدك.'), findsOneWidget);
  });
  testWidgets('linked device only shows a biometric unlock action', (
    tester,
  ) async {
    const api = vaultApi;
    const region = String.fromEnvironment('VAULT_REGION');
    const client = String.fromEnvironment('VAULT_CLIENT_ID');
    FlutterSecureStorage.setMockInitialValues({
      'linked-vault-binding-v1|$api|$region|$client': '1',
    });
    await tester.pumpWidget(const VaultApp());
    await tester.pumpAndSettle();

    expect(find.text('فتح الخزنة بالبصمة أو Face ID'), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
    expect(find.text('خزنتك فارغة. أضف أول سر.'), findsNothing);
  });
}
