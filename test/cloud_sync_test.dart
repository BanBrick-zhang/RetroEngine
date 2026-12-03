import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:retroengine/models/cloud_save.dart';
import 'package:retroengine/models/save_snapshot.dart';
import 'package:retroengine/services/cloud_sync_planner.dart';
import 'package:retroengine/services/snapshot_service.dart';
import 'package:retroengine/services/sync_control.dart';
import 'package:retroengine/services/sync_manifest.dart';
import 'package:retroengine/services/webdav_service.dart';

String _multistatus(List<String> entries) => '''<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
${entries.join('\n')}
</d:multistatus>''';

String _resp(String href, {bool dir = false, int size = 0, String etag = 'e1'}) =>
    '<d:response><d:href>$href</d:href><d:propstat><d:prop>'
    '<d:getlastmodified>Mon, 01 Dec 2025 10:00:00 GMT</d:getlastmodified>'
    '<d:getcontentlength>$size</d:getcontentlength>'
    '<d:getetag>"$etag"</d:getetag>'
    '${dir ? '<d:resourcetype><d:collection/></d:resourcetype>' : '<d:resourcetype/>'}'
    '</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>';

void main() {
  group('内容 hash 优先于时间戳', () {
    test('同 hash 但时间戳差很多时判定为无需同步', () {
      final decision = decideSyncAction(
        mode: SyncMode.bidirectional,
        hasLocal: true,
        hasRemote: true,
        localHash: 'abc',
        localSize: 10,
        localMs: 5_000_000,
        remoteSize: 10,
        remoteEtag: 'etag-1',
        remoteMs: 1_000,
        snapshot: const CloudFileSnapshot(
          localMs: 1,
          remoteMs: 2,
          size: 10,
          hash: 'abc',
          etag: 'etag-1',
        ),
        manifestHash: 'abc',
        manifestEtag: 'etag-1',
        localTruncated: false,
        remoteTruncated: false,
      );
      expect(decision.action, SyncAction.skip);
    });

    test('本地未变但云端 ETag 变化时下载', () {
      final decision = decideSyncAction(
        mode: SyncMode.bidirectional,
        hasLocal: true,
        hasRemote: true,
        localHash: 'abc',
        localSize: 10,
        localMs: 100,
        remoteSize: 10,
        remoteEtag: 'etag-2',
        remoteMs: 100,
        snapshot: const CloudFileSnapshot(
          localMs: 100,
          remoteMs: 100,
          size: 10,
          hash: 'abc',
          etag: 'etag-1',
        ),
        manifestHash: 'abc',
        manifestEtag: 'etag-1',
        localTruncated: false,
        remoteTruncated: false,
      );
      expect(decision.action, SyncAction.download);
    });

    test('两端都变化时判为冲突', () {
      final decision = decideSyncAction(
        mode: SyncMode.bidirectional,
        hasLocal: true,
        hasRemote: true,
        localHash: 'local-hash',
        localSize: 10,
        localMs: 200,
        remoteSize: 11,
        remoteEtag: 'etag-2',
        remoteMs: 200,
        snapshot: const CloudFileSnapshot(
          localMs: 100,
          remoteMs: 100,
          size: 10,
          hash: 'base-hash',
          etag: 'etag-1',
        ),
        manifestHash: 'base-hash',
        manifestEtag: 'etag-1',
        localTruncated: false,
        remoteTruncated: false,
      );
      expect(decision.action, SyncAction.conflict);
      expect(decision.localChanged, isTrue);
      expect(decision.remoteChanged, isTrue);
    });

    test('只有云端存在时下载，模式为仅上传则跳过', () {
      final download = decideSyncAction(
        mode: SyncMode.bidirectional,
        hasLocal: false,
        hasRemote: true,
        localHash: null,
        localSize: 0,
        localMs: 0,
        remoteSize: 10,
        remoteEtag: 'e1',
        remoteMs: 1,
        snapshot: null,
        manifestHash: null,
        manifestEtag: null,
        localTruncated: false,
        remoteTruncated: false,
      );
      expect(download.action, SyncAction.download);

      final skip = decideSyncAction(
        mode: SyncMode.upload,
        hasLocal: false,
        hasRemote: true,
        localHash: null,
        localSize: 0,
        localMs: 0,
        remoteSize: 10,
        remoteEtag: 'e1',
        remoteMs: 1,
        snapshot: null,
        manifestHash: null,
        manifestEtag: null,
        localTruncated: false,
        remoteTruncated: false,
      );
      expect(skip.action, SyncAction.skip);
    });

    test('没有 hash / ETag 时退回时间戳比较', () {
      final decision = decideSyncAction(
        mode: SyncMode.bidirectional,
        hasLocal: true,
        hasRemote: true,
        localHash: null,
        localSize: 10,
        localMs: 100_000,
        remoteSize: 10,
        remoteEtag: null,
        remoteMs: 900,
        snapshot: const CloudFileSnapshot(localMs: 1000, remoteMs: 1000, size: 10),
        manifestHash: null,
        manifestEtag: null,
        localTruncated: false,
        remoteTruncated: false,
      );
      expect(decision.action, SyncAction.upload);
    });
  });

  group('远端 manifest', () {
    test('编解码保留 hash / ETag / 版本', () {
      const manifest = RemoteManifest(version: 3, updatedAtMs: 99);
      final next = manifest.bump(
        <String, RemoteFileRecord>{
          'a/b.sav': const RemoteFileRecord(
            hash: 'h1',
            etag: 'e1',
            size: 12,
            remoteMs: 5,
            ver: 2,
          ),
        },
        nowMs: 100,
      );
      final decoded = RemoteManifest.decode(next.encode());
      expect(decoded, isNotNull);
      expect(decoded!.version, 4);
      expect(decoded.updatedAtMs, 100);
      final record = decoded['a/b.sav'];
      expect(record!.hash, 'h1');
      expect(record.etag, 'e1');
      expect(record.size, 12);
      expect(record.ver, 2);
    });

    test('损坏或未知版本的清单按无基线处理', () {
      expect(RemoteManifest.decode('not json'), isNull);
      expect(RemoteManifest.decode('{"schema":99,"files":{}}'), isNull);
      expect(RemoteManifest.decode(''), isNull);
    });

    test('manifest 自身与冲突备份不参与同步', () {
      expect(RemoteManifest.isReserved('.retrosync-manifest.json'), isTrue);
      expect(RemoteManifest.isReserved('dir/.retrosync-manifest.json'), isTrue);
      expect(RemoteManifest.isReserved('game.sav.conflict-20250101-101010'),
          isTrue);
      expect(RemoteManifest.isReserved('game.sav'), isFalse);
      expect(RemoteManifest.isReserved('dir/game.srm'), isFalse);
    });
  });

  group('同步状态与冲突模型', () {
    test('busy 与 running 可区分', () {
      const busy = CloudSyncStatus(state: CloudSyncState.busy, message: '稍候');
      const running = CloudSyncStatus(state: CloudSyncState.running);
      expect(busy.busy, isTrue);
      expect(busy.running, isFalse);
      expect(running.running, isTrue);
      expect(running.busy, isFalse);
      expect(CloudSyncState.busy.label, '正在同步中');
    });

    test('截断标记可被界面读取', () {
      const status = CloudSyncStatus(truncated: 2);
      expect(status.hasTruncation, isTrue);
    });

    test('冲突记录保留双方 hash', () {
      final conflict = SaveConflict(
        id: 'f|a.sav',
        folderId: 'f',
        folderLabel: '卡片',
        relative: 'a.sav',
        localMs: 1,
        remoteMs: 2,
        localSize: 3,
        remoteSize: 4,
        detectedAtMs: 5,
        localHash: 'lh',
        remoteHash: 'rh',
      );
      final decoded = SaveConflict.fromJson(conflict.toJson());
      expect(decoded, isNotNull);
      expect(decoded!.localHash, 'lh');
      expect(decoded.remoteHash, 'rh');
      final resolved = conflict.resolve(ConflictResolution.local);
      expect(resolved.localHash, 'lh');
      expect(resolved.remoteHash, 'rh');
    });

    test('旧版快照 JSON 仍可解析', () {
      final snapshot = CloudFileSnapshot.fromJson(<String, dynamic>{
        'l': 1,
        'r': 2,
        's': 3,
      });
      expect(snapshot.hash, isNull);
      expect(snapshot.etag, isNull);
      expect(snapshot.ver, 0);
    });
  });

  group('取消与重试', () {
    test('取消后 throwIfCancelled 抛异常', () {
      final token = CancellationToken();
      expect(token.isCancelled, isFalse);
      token.throwIfCancelled();
      token.cancel();
      expect(token.isCancelled, isTrue);
      expect(() => token.throwIfCancelled(),
          throwsA(isA<SyncCancelledException>()));
    });

    test('瞬时错误按指数退避重试后成功', () async {
      var attempts = 0;
      final delays = <Duration>[];
      final result = await retryWithBackoff(
        (_) async {
          attempts++;
          if (attempts < 3) throw const WebDavException('忙', retryable: true);
          return 'ok';
        },
        sleep: (delay) async => delays.add(delay),
      );
      expect(result, 'ok');
      expect(attempts, 3);
      expect(delays, <Duration>[
        const Duration(milliseconds: 400),
        const Duration(milliseconds: 800),
      ]);
    });

    test('不可重试的错误立即抛出', () async {
      var attempts = 0;
      await expectLater(
        retryWithBackoff<String>(
          (_) async {
            attempts++;
            throw const WebDavException('认证失败', status: 401);
          },
          sleep: (_) async {},
        ),
        throwsA(isA<WebDavException>()),
      );
      expect(attempts, 1);
    });
  });

  group('WebDAV 客户端', () {
    test('HTTP 明文地址给出警告，HTTPS 与回环地址不警告', () {
      expect(WebDavService.insecureWarning('http://dav.example.com/dav'),
          isNotNull);
      expect(WebDavService.insecureWarning('https://dav.example.com/dav'),
          isNull);
      expect(WebDavService.insecureWarning('http://127.0.0.1:8080/dav'), isNull);
      expect(WebDavService.insecureWarning(''), isNull);
    });

    test('上传带 If-Match 并返回 ETag', () async {
      late Map<String, String> seenHeaders;
      final client = WebDavService(
        baseUrl: 'https://dav.example.com/dav/',
        username: 'u',
        password: 'p',
        client: MockClient((request) async {
          seenHeaders = request.headers;
          expect(request.method, 'PUT');
          return http.Response('', 201, headers: {'etag': '"new-etag"'});
        }),
      );
      final dir = await Directory.systemTemp.createTemp('retrosync-upload');
      final file = File('${dir.path}/a.sav')..writeAsBytesSync([1, 2, 3]);
      final etag = await client.upload('games/a.sav', file, ifMatch: 'old-etag');
      expect(etag, 'new-etag');
      expect(seenHeaders['If-Match'], '"old-etag"');
      await dir.delete(recursive: true);
    });

    test('412 映射为 precondition 异常', () async {
      final client = WebDavService(
        baseUrl: 'https://dav.example.com/dav/',
        username: 'u',
        password: 'p',
        client: MockClient((_) async => http.Response('', 412)),
      );
      final dir = await Directory.systemTemp.createTemp('retrosync-412');
      final file = File('${dir.path}/a.sav')..writeAsBytesSync([1]);
      await expectLater(
        client.upload('a.sav', file, ifMatch: 'old'),
        throwsA(
          isA<WebDavException>()
              .having((e) => e.precondition, 'precondition', isTrue),
        ),
      );
      await dir.delete(recursive: true);
    });

    test('弱 ETag 不参与 If-Match，避免服务端永远判 412', () async {
      late Map<String, String> seenHeaders;
      final client = WebDavService(
        baseUrl: 'https://dav.example.com/dav/',
        username: 'u',
        password: 'p',
        client: MockClient((request) async {
          seenHeaders = request.headers;
          return http.Response('', 201);
        }),
      );
      final dir = await Directory.systemTemp.createTemp('retrosync-weak');
      final file = File('${dir.path}/a.sav')..writeAsBytesSync([1]);
      await client.upload('a.sav', file, ifMatch: 'W/"weak"');
      expect(seenHeaders.containsKey('If-Match'), isFalse);
      await dir.delete(recursive: true);
    });

    test('已带引号的强 ETag 原样回带', () async {
      late Map<String, String> seenHeaders;
      final client = WebDavService(
        baseUrl: 'https://dav.example.com/dav/',
        username: 'u',
        password: 'p',
        client: MockClient((request) async {
          seenHeaders = request.headers;
          return http.Response('', 201);
        }),
      );
      final dir = await Directory.systemTemp.createTemp('retrosync-quoted');
      final file = File('${dir.path}/a.sav')..writeAsBytesSync([1]);
      await client.upload('a.sav', file, ifMatch: '"abc"');
      expect(seenHeaders['If-Match'], '"abc"');
      await dir.delete(recursive: true);
    });

    test('下载保留原始 ETag，便于判断强弱', () async {
      final client = WebDavService(
        baseUrl: 'https://dav.example.com/dav/',
        username: 'u',
        password: 'p',
        client: MockClient(
          (_) async => http.Response.bytes(
            [1],
            200,
            headers: {'etag': 'W/"abc"', 'content-length': '1'},
          ),
        ),
      );
      final content = await client.download('a.sav');
      expect(content.etag, 'abc');
      expect(content.rawEtag, 'W/"abc"');
    });

    test('下载返回内容与 ETag', () async {
      final client = WebDavService(
        baseUrl: 'https://dav.example.com/dav/',
        username: 'u',
        password: 'p',
        client: MockClient((_) async => http.Response.bytes(
              [1, 2, 3, 4],
              200,
              headers: {'etag': '"abc"', 'content-length': '4'},
            )),
      );
      final content = await client.download('a.sav');
      expect(content.bytes, <int>[1, 2, 3, 4]);
      expect(content.etag, 'abc');
      expect(content.declaredLength, 4);
      expect(content.md5, crypto.md5.convert(<int>[1, 2, 3, 4]).toString());
    });

    test('Depth infinity 不支持时退回逐层并发扫描', () async {
      final calls = <String>[];
      final client = WebDavService(
        baseUrl: 'https://dav.example.com/dav/',
        username: 'u',
        password: 'p',
        client: MockClient((request) async {
          final depth = request.headers['Depth'];
          final path = Uri.decodeComponent(request.url.path);
          if (depth == '-1') {
            calls.add('infinity');
            return http.Response('', 403);
          }
          calls.add('$depth:$path');
          if (path.endsWith('/Root/sub/')) {
            return http.Response(
              _multistatus([_resp('/dav/Root/sub/b.sav', size: 5)]),
              207,
            );
          }
          return http.Response(
            _multistatus([
              _resp('/dav/Root/', dir: true),
              _resp('/dav/Root/a.sav', size: 3),
              _resp('/dav/Root/sub/', dir: true),
            ]),
            207,
          );
        }),
      );
      final scan = await client.listRecursive('Root');
      expect(calls.first, 'infinity');
      expect(scan.files.keys.toSet(), <String>{'a.sav', 'sub/b.sav'});
      expect(scan.files['a.sav']!.etag, 'e1');
      expect(scan.truncated, isFalse);
    });

    test('超过文件上限时标记截断', () async {
      final client = WebDavService(
        baseUrl: 'https://dav.example.com/dav/',
        username: 'u',
        password: 'p',
        client: MockClient((request) async {
          if (request.headers['Depth'] == '-1') {
            return http.Response(
              _multistatus([
                _resp('/dav/Root/a.sav', size: 1),
                _resp('/dav/Root/b.sav', size: 1),
              ]),
              207,
            );
          }
          return http.Response('', 403);
        }),
      );
      final scan = await client.listRecursive('Root', maxFiles: 1);
      expect(scan.truncated, isTrue);
      expect(scan.files.length, 1);
    });

    test('503 自动重试后成功', () async {
      var count = 0;
      final client = WebDavService(
        baseUrl: 'https://dav.example.com/dav/',
        username: 'u',
        password: 'p',
        client: MockClient((_) async {
          count++;
          if (count == 1) return http.Response('', 503);
          return http.Response(
            _multistatus([_resp('/dav/Root/a.sav', size: 1)]),
            207,
          );
        }),
      );
      final entries = await client.list('Root');
      expect(count, 2);
      expect(entries.single.name, 'a.sav');
    });
  });

  group('快照服务', () {
    test('复制时增量计算 MD5，结果与整读一致', () async {
      final dir = await Directory.systemTemp.createTemp('retrosync-hash');
      final source = File('${dir.path}/src.bin')
        ..writeAsBytesSync(List<int>.generate(70000, (i) => i % 251));
      final target = File('${dir.path}/dst.bin');
      final result = await SnapshotService.copyWithHash(source, target);
      expect(result, isNotNull);
      final (size, hash) = result!;
      expect(size, 70000);
      expect(await target.length(), 70000);
      expect(hash, crypto.md5.convert(source.readAsBytesSync()).toString());
      await dir.delete(recursive: true);
    });

    test('内容相同则快照指纹相同', () {
      final a = SnapshotService.signatureOf(<String, String>{
        'b.sav': 'h2',
        'a.sav': 'h1',
      });
      final b = SnapshotService.signatureOf(<String, String>{
        'a.sav': 'h1',
        'b.sav': 'h2',
      });
      final c = SnapshotService.signatureOf(<String, String>{
        'a.sav': 'h1',
        'b.sav': 'h3',
      });
      expect(a, b);
      expect(a, isNot(c));
    });
  });
}