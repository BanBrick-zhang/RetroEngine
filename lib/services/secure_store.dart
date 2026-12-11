import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 敏感凭据（密码、API Key）的加密存储。
///
/// Android 端使用 EncryptedSharedPreferences，主密钥由 Android Keystore 保护；
/// iOS 端使用 Keychain。即使备份文件或 root 后的存储文件被取走，
/// 没有 Keystore 里的密钥也无法解密内容。
///
/// 早期版本把密码明文写在普通 SharedPreferences 里，这里保留一次性迁移：
/// 读取时若加密存储为空，则把明文搬到加密存储并删除明文条目。
class SecureStore {
  SecureStore._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
  );

  /// 读取加密存储中的 [key]；为空时尝试从 [legacyPrefsKey] 迁移一次。
  ///
  /// 平台不支持或 Keystore 损坏时返回空串而不是抛异常，
  /// 让调用方按“未配置”处理，避免整个页面打不开。
  static Future<String> read(String key, {String? legacyPrefsKey}) async {
    try {
      final value = await _storage.read(key: key);
      if (value != null && value.isNotEmpty) return value;
    } catch (e) {
      debugPrint('[SecureStore] 读取 $key 失败：$e');
    }
    if (legacyPrefsKey == null) return '';
    final prefs = await SharedPreferences.getInstance();
    final legacy = prefs.getString(legacyPrefsKey);
    if (legacy == null || legacy.isEmpty) return '';
    // 迁移后立即清掉明文，避免继续留在可被备份的 SharedPreferences 里。
    await write(key, legacy, legacyPrefsKey: legacyPrefsKey);
    return legacy;
  }

  static Future<void> write(
    String key,
    String value, {
    String? legacyPrefsKey,
  }) async {
    if (value.isEmpty) {
      await delete(key, legacyPrefsKey: legacyPrefsKey);
      return;
    }
    await _storage.write(key: key, value: value);
    if (legacyPrefsKey != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(legacyPrefsKey);
    }
  }

  static Future<void> delete(String key, {String? legacyPrefsKey}) async {
    try {
      await _storage.delete(key: key);
    } catch (e) {
      debugPrint('[SecureStore] 删除 $key 失败：$e');
    }
    if (legacyPrefsKey != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(legacyPrefsKey);
    }
  }
}
