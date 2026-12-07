import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'vault.dart';

typedef VaultCredentials = (String, String, String);

class DeviceBinding {
  static const _marker = FlutterSecureStorage();
  static const _protected = FlutterSecureStorage(
    aOptions: AndroidOptions.biometric(
      storageNamespace: 'vault-biometric',
      enforceBiometrics: true,
      requireBiometricsPerOperation: true,
      resetOnError: false,
      biometricType: AndroidBiometricType.strongBiometricOnly,
      biometricPromptTitle: 'فتح الخزنة بالبصمة',
      biometricPromptNegativeButton: 'إلغاء',
    ),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.passcode,
      accessControlFlags: [AccessControlFlag.biometryCurrentSet],
    ),
  );

  // Keep bindings for different server configurations isolated.
  static const _api = vaultApi;
  static const _region = String.fromEnvironment('VAULT_REGION');
  static const _client = String.fromEnvironment('VAULT_CLIENT_ID');
  static const _key = 'vault-binding-v1|$_api|$_region|$_client';

  Future<bool> isLinked() => _marker.containsKey(key: 'linked-$_key');

  Future<void> save(VaultCredentials credentials) async {
    await _protected.write(
      key: _key,
      value: jsonEncode([credentials.$1, credentials.$2, credentials.$3]),
    );
    await _marker.write(key: 'linked-$_key', value: '1');
  }

  Future<VaultCredentials?> unlock() async {
    final stored = await _protected.read(key: _key);
    if (stored == null) return null;
    final fields = (jsonDecode(stored) as List).cast<String>();
    return (fields[0], fields[1], fields[2]);
  }
}
