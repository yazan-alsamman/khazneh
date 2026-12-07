import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault/vault.dart';

void main() {
  test('login timeout identifies which request timed out', () async {
    final mock = MockClient((request) async => throw TimeoutException('test'));
    await http.runWithClient(
      () => expectLater(
        VaultSession.signIn('test@example.invalid', 'synthetic', 'test phrase'),
        throwsA(
          isA<VaultError>().having(
            (error) => error.message,
            'message',
            contains('أثناء تسجيل الدخول'),
          ),
        ),
      ),
      () => mock,
    );
  });

  test(
    'round trips a multiline secret and refuses tampering and a wrong phrase',
    () async {
      final records = <String, Map<String, dynamic>>{};
      final mock = MockClient((request) async {
        if (request.url.path == '/login') {
          expect(request.method, 'POST');
          return http.Response(
            jsonEncode({'token': 'temporary-token', 'subject': 'test-user'}),
            200,
          );
        }
        expect(request.headers['Authorization'], 'Bearer temporary-token');
        if (request.method == 'POST') {
          final item = jsonDecode(request.body) as Map<String, dynamic>;
          records[item['id'] as String] = item;
          return http.Response('{}', 201);
        }
        return http.Response(
          jsonEncode({'items': records.values.toList(), 'after': null}),
          200,
        );
      });

      await http.runWithClient(() async {
        const phrase = 'a separate test passphrase';
        const value = 'KEY=example\nTOKEN=second-line';
        final session = await VaultSession.signIn(
          'test@example.com',
          'example',
          phrase,
        );
        expect(await session.list(), isEmpty);
        final newItem = await session.prepare('Development', 'env', '', value);
        await session.save(newItem);
        expect(jsonEncode(records), isNot(contains('TOKEN=second-line')));
        final [item] = await session.list();
        expect(await session.reveal(item), value);
        final altered = VaultItem(
          item.id,
          'Different name',
          item.type,
          item.account,
          item.box,
        );
        await expectLater(
          session.reveal(altered),
          throwsA(isA<SecretBoxAuthenticationError>()),
        );
        await expectLater(
          VaultSession.signIn(
            'test@example.com',
            'example',
            'the wrong test passphrase',
          ),
          throwsA(isA<VaultError>()),
        );
      }, () => mock);
    },
  );
}
