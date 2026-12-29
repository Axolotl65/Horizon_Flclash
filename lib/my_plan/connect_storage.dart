import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// One application-specific record. Never enumerate or clear other secrets.
abstract interface class ConnectStorage {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

final class PlatformConnectStorage implements ConnectStorage {
  const PlatformConnectStorage();

  static const _key = 'flclash.subscription.device.v1';
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      storageNamespace: 'flclash_subscription',
      resetOnError: false,
    ),
    // Standalone macOS builds do not have a Keychain Sharing entitlement.
    mOptions: MacOsOptions(
      accountName: 'FlClash Subscription',
      usesDataProtectionKeychain: false,
    ),
  );

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);

  @override
  Future<void> delete() => _storage.delete(key: _key);
}
