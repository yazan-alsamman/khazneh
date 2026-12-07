import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

const vaultApi = String.fromEnvironment(
  'VAULT_API',
  defaultValue: 'https://vault.yazanalsamman.com',
);

const verifierId = '00000000000000000000000000000000';
const verifierValue = 'vault-key-check-v1';
const itemTypes = {
  'password': 'كلمة مرور',
  'env': 'مفتاح ENV',
  'api': 'مفتاح API',
  'token': 'رمز وصول',
  'other': 'سر آخر',
};

class VaultError implements Exception {
  const VaultError(this.message);
  final String message;
}

class VaultItem {
  const VaultItem(this.id, this.name, this.type, this.account, this.box);

  factory VaultItem.fromJson(Map<String, dynamic> json) => VaultItem(
    json['id'] as String,
    json['name'] as String,
    json['type'] as String,
    json['account'] as String,
    json['box'] as String,
  );

  final String id;
  final String name;
  final String type;
  final String account;
  final String box;

  Map<String, String> toJson() => {
    'id': id,
    'name': name,
    'type': type,
    'account': account,
    'box': box,
  };

  List<int> get authenticatedData =>
      utf8.encode(jsonEncode([id, name, type, account]));
}

Future<List<int>> _deriveKey(List<String> input) async {
  final key =
      await Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: 600000,
        bits: 256,
      ).deriveKey(
        secretKey: SecretKey(utf8.encode(input[0])),
        nonce: utf8.encode('personal-vault-v1:${input[1]}'),
      );
  return key.extractBytes();
}

const _androidHttps = MethodChannel('com.personal.vault/https');

Future<http.Response> _sendAndroid(
  http.Request request, {
  required bool hasBody,
}) async {
  try {
    final response = await _androidHttps.invokeMapMethod<String, Object>(
      'send',
      {
        'method': request.method,
        'url': request.url.toString(),
        'headers': request.headers,
        if (hasBody) 'body': request.bodyBytes,
      },
    );
    final status = response?['status'];
    final body = response?['body'];
    if (status is! int || body is! Uint8List) {
      throw const FormatException('Invalid native HTTP response');
    }
    return http.Response.bytes(
      body,
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  } on PlatformException catch (error) {
    switch (error.code) {
      case 'timeout':
        throw TimeoutException('Android HTTPS timeout');
      case 'tls':
        throw const HandshakeException('Android TLS verification failed');
      case 'dns':
        throw const VaultError('تعذّر العثور على عنوان سيرفر الخزنة عبر DNS.');
      case 'network':
        throw http.ClientException('Android HTTPS connection failed');
      default:
        rethrow;
    }
  }
}

Future<http.Response> _vaultRequest(
  String operation,
  String method,
  Uri url, {
  required Map<String, String> headers,
  String? body,
}) async {
  final client = Platform.isAndroid ? null : http.Client();
  final abort = Completer<void>();
  final request = http.AbortableRequest(method, url, abortTrigger: abort.future)
    ..followRedirects = false
    ..headers.addAll(headers);
  if (body != null) request.body = body;

  // Include only the destination and status in debug logs.
  final destination = '${url.origin}${url.path}';
  if (kDebugMode) debugPrint('Khaznati → $method $destination');
  try {
    final pending = client == null
        ? _sendAndroid(request, hasBody: body != null)
        : client.send(request).then(http.Response.fromStream);
    final response = await pending.timeout(const Duration(seconds: 25));
    if (kDebugMode) {
      debugPrint('Khaznati ← $method $destination HTTP ${response.statusCode}');
    }
    return response;
  } on TimeoutException {
    abort.complete();
    if (kDebugMode) debugPrint('Khaznati timeout: $method $destination');
    throw VaultError('انتهت مهلة الاتصال بالسيرفر أثناء $operation.');
  } finally {
    client?.close();
  }
}

class VaultSession {
  VaultSession._(this._token, this._key);

  static const _api = vaultApi;
  static Uri _endpoint(String path) => Uri.parse(_api).replace(path: path);
  static const _region = String.fromEnvironment('VAULT_REGION');
  static const _clientId = String.fromEnvironment('VAULT_CLIENT_ID');
  static final _cipher = AesGcm.with256bits();
  final String _token;
  final SecretKey _key;

  static Future<VaultSession> signIn(
    String email,
    String password,
    String phrase,
  ) async {
    final host = Uri.tryParse(_api);
    if (host == null ||
        host.scheme != 'https' ||
        host.host.isEmpty ||
        host.userInfo.isNotEmpty ||
        (host.path.isNotEmpty && host.path != '/') ||
        host.hasQuery ||
        host.hasFragment ||
        _region.isEmpty != _clientId.isEmpty) {
      throw const VaultError('إعدادات عنوان السيرفر غير مكتملة في هذه النسخة.');
    }
    final (token, subject) = _clientId.isEmpty
        ? await _signInVps(email, password)
        : await _signInCognito(email, password);
    final bytes = await compute(_deriveKey, [phrase, subject]);
    final session = VaultSession._(token, SecretKey(bytes));
    await session._checkKey();
    return session;
  }

  static Future<(String, String)> _signInVps(
    String email,
    String password,
  ) async {
    final result = await _vaultRequest(
      'تسجيل الدخول',
      'POST',
      _endpoint('/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'password': password}),
    );
    if (result.statusCode == 429) {
      throw const VaultError('محاولات كثيرة. انتظر دقيقة ثم أعد المحاولة.');
    }
    if (result.statusCode == 503) {
      throw const VaultError('حساب الخزنة غير جاهز على السيرفر.');
    }
    if (result.statusCode != 200) {
      throw const VaultError('تعذّر تسجيل الدخول. تحقق من بيانات الحساب.');
    }
    final body = jsonDecode(result.body) as Map<String, dynamic>;
    return (body['token'] as String, body['subject'] as String);
  }

  static Future<(String, String)> _signInCognito(
    String email,
    String password,
  ) async {
    final result = await _vaultRequest(
      'تسجيل الدخول',
      'POST',
      Uri.https('cognito-idp.$_region.amazonaws.com'),
      headers: {
        'Content-Type': 'application/x-amz-json-1.1',
        'X-Amz-Target': 'AWSCognitoIdentityProviderService.InitiateAuth',
      },
      body: jsonEncode({
        'AuthFlow': 'USER_PASSWORD_AUTH',
        'ClientId': _clientId,
        'AuthParameters': {'USERNAME': email, 'PASSWORD': password},
      }),
    );
    if (result.statusCode != 200) {
      throw const VaultError('تعذّر تسجيل الدخول. تحقق من بيانات الحساب.');
    }
    final body = jsonDecode(result.body) as Map<String, dynamic>;
    final token = body['AuthenticationResult']?['IdToken'] as String?;
    if (token == null) {
      throw const VaultError('الحساب يحتاج إلى إكمال إعداده في Cognito.');
    }
    final payload = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))),
    ) as Map<String, dynamic>;
    return (token, payload['sub'] as String);
  }

  Future<void> _checkKey() async {
    final first = await _page(null);
    final verifier = first.items
        .where((item) => item.id == verifierId)
        .firstOrNull;
    if (verifier == null) {
      if (first.items.isNotEmpty) {
        throw const VaultError('تعذّر العثور على سجل التحقق من عبارة الخزنة.');
      }
      if (await _upload(
        await _seal(verifierId, 'Vault verifier', 'other', '', verifierValue),
      )) {
        return;
      }
      return _checkKey();
    }
    try {
      if (await reveal(verifier) == verifierValue) return;
    } on SecretBoxAuthenticationError {
      // Keep the same message for an invalid phrase or an invalid verifier.
    }
    throw const VaultError('عبارة الخزنة غير صحيحة أو تعذّر التحقق منها.');
  }

  Future<({List<VaultItem> items, String? after})> _page(String? after) async {
    final url = _endpoint('/items')
        .replace(queryParameters: after == null ? null : {'after': after});
    final response = await _vaultRequest(
      'قراءة الخزنة',
      'GET',
      url,
      headers: _headers,
    );
    _checkResponse(response);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (
      items: (body['items'] as List)
          .map((item) => VaultItem.fromJson(item as Map<String, dynamic>))
          .toList(),
      after: body['after'] as String?,
    );
  }

  Future<List<VaultItem>> list() async {
    final items = <VaultItem>[];
    String? after;
    do {
      final page = await _page(after);
      items.addAll(page.items.where((item) => item.id != verifierId));
      after = page.after;
    } while (after != null);
    return items
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  Future<VaultItem> prepare(
    String name,
    String type,
    String account,
    String value,
  ) {
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return _seal(id, name, type, account, value);
  }

  Future<void> save(VaultItem item) async {
    if (!await _upload(item)) {
      throw const VaultError('في عنصر محفوظ بالمعرّف نفسه.');
    }
  }

  Future<VaultItem> _seal(
    String id,
    String name,
    String type,
    String account,
    String value,
  ) async {
    final item = VaultItem(id, name, type, account, '');
    final box = await _cipher.encrypt(
      utf8.encode(value),
      secretKey: _key,
      aad: item.authenticatedData,
    );
    return VaultItem(
      id,
      name,
      type,
      account,
      base64Encode(box.concatenation()),
    );
  }

  Future<String> reveal(VaultItem item) async {
    final box = SecretBox.fromConcatenation(
      base64Decode(item.box),
      nonceLength: 12,
      macLength: 16,
    );
    final clear = await _cipher.decrypt(
      box,
      secretKey: _key,
      aad: item.authenticatedData,
    );
    return utf8.decode(clear);
  }

  Future<bool> _upload(VaultItem item) async {
    final response = await _vaultRequest(
      'الحفظ في الخزنة',
      'POST',
      _endpoint('/items'),
      headers: _headers,
      body: jsonEncode(item.toJson()),
    );
    if (response.statusCode == 409) return false;
    _checkResponse(response);
    return true;
  }

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $_token',
    'Content-Type': 'application/json',
  };

  void _checkResponse(http.Response response) {
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const VaultError('انتهت جلسة الخزنة. سجّل الدخول من جديد.');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const VaultError('تعذّر إكمال الطلب. جرّب مرة ثانية.');
    }
  }
}
