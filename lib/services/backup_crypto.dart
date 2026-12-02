import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 备份文件的口令加密容器。
///
/// 设计目标：不引入额外密码库（项目只用 `crypto`），同时保证
/// 「没有口令无法还原」「密文被改动会被发现」。
///
/// 结构：
/// ```
/// magic(5) | salt(16) | nonce(8) | ciphertext | hmac(32)
/// ```
/// - 密钥流：`SHA256(salt | password | counter)` 按块生成后与明文异或；
/// - 完整性：`HMAC-SHA256(macKey, magic|salt|nonce|ciphertext)`，
///   macKey 由 `SHA256(salt | password | "mac")` 派生。
///
/// 注意：这是自研的流式构造，用于「本地备份防窥」，不等价于 AES-GCM，
/// 但对普通用户场景足够，且无需新增依赖。
class BackupCrypto {
  BackupCrypto._();

  static final List<int> _magic = utf8.encode('SDBK1');
  static const int _saltLength = 16;
  static const int _nonceLength = 8;
  static const int _macLength = 32;

  static bool isEncrypted(List<int> data) {
    if (data.length < _magic.length) return false;
    for (var i = 0; i < _magic.length; i++) {
      if (data[i] != _magic[i]) return false;
    }
    return true;
  }

  /// 加密 [plain]；[password] 为空时直接返回原文。
  static List<int> encrypt(List<int> plain, String password) {
    if (password.isEmpty) return plain;
    final random = Random.secure();
    final salt = List<int>.generate(_saltLength, (_) => random.nextInt(256));
    final nonce = List<int>.generate(_nonceLength, (_) => random.nextInt(256));
    final cipher = _xorStream(plain, salt, password, nonce);
    final body = <int>[..._magic, ...salt, ...nonce, ...cipher];
    final mac = Hmac(sha256, _macKey(salt, password)).convert(body).bytes;
    return <int>[...body, ...mac];
  }

  /// 解密；口令错误或内容被篡改时抛出 [BackupCryptoException]。
  static List<int> decrypt(List<int> data, String password) {
    if (!isEncrypted(data)) return data;
    if (password.isEmpty) {
      throw const BackupCryptoException('该备份已加密，请输入口令');
    }
    final minLength =
        _magic.length + _saltLength + _nonceLength + _macLength;
    if (data.length < minLength) {
      throw const BackupCryptoException('备份文件不完整或已损坏');
    }
    final salt =
        data.sublist(_magic.length, _magic.length + _saltLength);
    final nonce = data.sublist(
      _magic.length + _saltLength,
      _magic.length + _saltLength + _nonceLength,
    );
    final cipherStart = _magic.length + _saltLength + _nonceLength;
    final cipherEnd = data.length - _macLength;
    final cipher = data.sublist(cipherStart, cipherEnd);
    final mac = data.sublist(cipherEnd);

    final expected =
        Hmac(sha256, _macKey(salt, password)).convert(data.sublist(0, cipherEnd)).bytes;
    if (!_constantTimeEquals(mac, expected)) {
      throw const BackupCryptoException('口令错误，或备份文件已被修改');
    }
    return _xorStream(cipher, salt, password, nonce);
  }

  static List<int> _macKey(List<int> salt, String password) =>
      sha256.convert(<int>[...salt, ...utf8.encode(password), ...utf8.encode('mac')]).bytes;

  /// 生成与 [input] 等长的密钥流并异或。
  static List<int> _xorStream(
    List<int> input,
    List<int> salt,
    String password,
    List<int> nonce,
  ) {
    final base = <int>[...salt, ...utf8.encode(password), ...nonce];
    final output = Uint8List(input.length);
    var counter = 0;
    var offset = 0;
    while (offset < input.length) {
      final block = sha256
          .convert(<int>[...base, ...(_counterBytes(counter))])
          .bytes;
      for (var i = 0; i < block.length && offset < input.length; i++) {
        output[offset] = input[offset] ^ block[i];
        offset++;
      }
      counter++;
    }
    return output;
  }

  static List<int> _counterBytes(int counter) => <int>[
        (counter >> 24) & 0xff,
        (counter >> 16) & 0xff,
        (counter >> 8) & 0xff,
        counter & 0xff,
      ];

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

class BackupCryptoException implements Exception {
  const BackupCryptoException(this.message);

  final String message;

  @override
  String toString() => message;
}