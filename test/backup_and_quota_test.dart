import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/library.dart';
import 'package:retroengine/models/scrape_options.dart';
import 'package:retroengine/services/backup_crypto.dart';
import 'package:retroengine/services/screenscraper_service.dart';

/// 备份加密容器与搜刮配额/「仅补齐缺失」的纯逻辑测试。
void main() {
  group('BackupCrypto', () {
    final plain = utf8.encode('savedeck 存档备份 payload' * 50);

    test('口令往返一致', () {
      final encrypted = BackupCrypto.encrypt(plain, 'p@ssw0rd');
      expect(BackupCrypto.isEncrypted(encrypted), isTrue);
      expect(encrypted, isNot(equals(plain)));
      expect(BackupCrypto.decrypt(encrypted, 'p@ssw0rd'), equals(plain));
    });

    test('空口令不加密，内容原样返回', () {
      final result = BackupCrypto.encrypt(plain, '');
      expect(BackupCrypto.isEncrypted(result), isFalse);
      expect(result, equals(plain));
      expect(BackupCrypto.decrypt(result, ''), equals(plain));
    });

    test('口令错误时报错而不是返回乱码', () {
      final encrypted = BackupCrypto.encrypt(plain, 'right');
      expect(
        () => BackupCrypto.decrypt(encrypted, 'wrong'),
        throwsA(isA<BackupCryptoException>()),
      );
    });

    test('加密备份未填口令时提示输入', () {
      final encrypted = BackupCrypto.encrypt(plain, 'right');
      expect(
        () => BackupCrypto.decrypt(encrypted, ''),
        throwsA(isA<BackupCryptoException>()),
      );
    });

    test('密文被篡改会被完整性校验发现', () {
      final encrypted = BackupCrypto.encrypt(plain, 'right');
      // 改动正文中的一个字节（跳过 magic/salt/nonce 头部）。
      final tampered = List<int>.from(encrypted);
      tampered[40] = tampered[40] ^ 0x01;
      expect(
        () => BackupCrypto.decrypt(tampered, 'right'),
        throwsA(isA<BackupCryptoException>()),
      );
    });

    test('同一明文两次加密得到不同密文（随机 salt）', () {
      final a = BackupCrypto.encrypt(plain, 'same');
      final b = BackupCrypto.encrypt(plain, 'same');
      expect(a, isNot(equals(b)));
      expect(BackupCrypto.decrypt(a, 'same'), equals(plain));
      expect(BackupCrypto.decrypt(b, 'same'), equals(plain));
    });
  });

  group('ScrapeQuota', () {
    test('解析 ssuser 字段', () {
      final quota = ScrapeQuota.fromJson(<String, dynamic>{
        'requeststoday': '42',
        'maxrequestsperday': '100',
        'maxrequestspermin': '6',
        'maxthreads': '1',
      });
      expect(quota, isNotNull);
      expect(quota!.requestsToday, 42);
      expect(quota.maxRequestsPerDay, 100);
      expect(quota.remaining, 58);
      expect(quota.dayRatio, closeTo(0.42, 0.001));
      expect(quota.exhausted, isFalse);
    });

    test('配额用尽时标记为 exhausted', () {
      final quota = ScrapeQuota.fromJson(<String, dynamic>{
        'requeststoday': '100',
        'maxrequestsperday': '100',
      });
      expect(quota!.exhausted, isTrue);
      expect(quota.remaining, 0);
    });

    test('字段全为空时返回 null（匿名请求常见）', () {
      expect(ScrapeQuota.fromJson(<String, dynamic>{}), isNull);
      expect(ScrapeQuota.fromJson(null), isNull);
    });
  });

  group('仅补齐缺失资源', () {
    const options = ScrapeOptions(fillMissingOnly: true);

    test('copyWith 保留字段集合并切换模式', () {
      final options = const ScrapeOptions().copyWith(fillMissingOnly: true);
      expect(options.fillMissingOnly, isTrue);
      expect(options.fields, const ScrapeOptions().fields);
    });

    test('完整游戏判定为无需搜刮', () {
      final game = GameEntry(
        name: '恶魔城',
        file: 'akumajou.bin',
        description: '简介',
        developer: 'Konami',
        releaseDate: '1997',
        cover: 'media/cover.webp',
        video: 'media/video.mp4',
      );
      expect(ScreenscraperService.needsScrape(game, options), isFalse);
    });

    test('缺少任一勾选字段就需要搜刮', () {
      final game = GameEntry(
        name: '恶魔城',
        file: 'akumajou.bin',
        description: '简介',
        developer: 'Konami',
        releaseDate: '1997',
        cover: 'media/cover.webp',
        video: 'media/video.mp4',
      );
      expect(
        ScreenscraperService.needsScrape(
          game,
          const ScrapeOptions(
            fields: <String>{'fanart'},
            fillMissingOnly: true,
          ),
        ),
        isTrue,
      );
    });
  });
}