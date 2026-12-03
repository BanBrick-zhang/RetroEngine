import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;

import 'sync_control.dart';

/// WebDAV 返回的条目。
class WebDavEntry {
  final String name;

  /// 相对于 PROPFIND 请求目录的路径，使用 `/` 分隔。
  final String relativePath;

  final bool isDirectory;
  final DateTime? modified;
  final int size;

  /// 服务端 ETag（已去掉引号）；不支持 ETag 的服务为 null。
  final String? etag;

  int? get modifiedMs => modified?.millisecondsSinceEpoch;

  const WebDavEntry({
    required this.name,
    required this.relativePath,
    required this.isDirectory,
    this.modified,
    this.size = 0,
    this.etag,
  });

  WebDavEntry copyWith({DateTime? modified, int? size, String? etag}) =>
      WebDavEntry(
        name: name,
        relativePath: relativePath,
        isDirectory: isDirectory,
        modified: modified ?? this.modified,
        size: size ?? this.size,
        etag: etag ?? this.etag,
      );

  @override
  String toString() =>
      'WebDavEntry($relativePath, dir=$isDirectory, size=$size, mtime=$modified, etag=$etag)';
}

/// 下载结果：内容 + 服务端声明的元信息，供调用方做完整性校验。
class WebDavContent {
  final Uint8List bytes;

  /// 响应头 ETag（已去掉引号）。
  final String? etag;

  /// 服务端原始 ETag，保留 `W/` 前缀与引号。
  ///
  /// 条件写必须原样回带：弱 ETag（`W/"x"`）在 RFC 7232 里不能用于
  /// `If-Match` 的强比较，若把 `W/` 去掉再回传，服务端永远判不相等，
  /// 每次上传都返回 412。
  final String? rawEtag;

  /// 响应头声明的内容长度；未知时为 0。
  final int declaredLength;

  const WebDavContent({
    required this.bytes,
    this.etag,
    this.rawEtag,
    this.declaredLength = 0,
  });

  /// 内容 MD5（小写十六进制）。
  String get md5 => crypto.md5.convert(bytes).toString();
}

/// 递归扫描结果。
class WebDavScan {
  final Map<String, WebDavEntry> files;

  /// 是否因为文件数上限被截断（服务端还有更多文件未列出）。
  final bool truncated;

  const WebDavScan({
    this.files = const <String, WebDavEntry>{},
    this.truncated = false,
  });
}

/// WebDAV 操作异常，[message] 可直接展示给用户。
class WebDavException implements Exception, RetryableError {
  final String message;

  /// 是否为瞬时错误（超时 / 网络中断 / 5xx / 限流），可安全重试。
  @override
  final bool retryable;

  /// 是否由条件请求（If-Match / If-None-Match）失败导致，调用方应重取远端状态。
  final bool precondition;

  /// 关联的 HTTP 状态码（如果有）。
  final int? status;

  const WebDavException(
    this.message, {
    this.retryable = false,
    this.precondition = false,
    this.status,
  });

  @override
  String toString() => message;
}

/// 轻量 WebDAV 客户端：只实现云存档同步需要的 PROPFIND / MKCOL / GET / PUT /
/// DELETE / MOVE，兼容坚果云、Nextcloud 等常见服务。
class WebDavService {
  final String baseUrl;
  final String username;
  final String password;

  /// 云同步根目录，例如 `RetroEngine`，可为空表示直接使用 WebDAV 根路径。
  final String remoteRoot;

  final http.Client _client;

  /// 服务端是否支持 `Depth: infinity`：null 表示尚未探测。
  bool? _supportsInfinity;

  /// 单个目录最多并发多少个 PROPFIND。
  static const int maxConcurrentListings = 6;

  /// 单个文件的请求超时时间。
  static const Duration requestTimeout = Duration(seconds: 90);

  WebDavService({
    required String baseUrl,
    required this.username,
    required this.password,
    String remoteRoot = 'RetroEngine',
    http.Client? client,
  })  : baseUrl = _normalizeBaseUrl(baseUrl),
        remoteRoot = _normalizeRemoteRoot(remoteRoot),
        _client = client ?? http.Client();

  static String _normalizeBaseUrl(String value) {
    var url = value.trim();
    if (url.isEmpty) return url;
    if (!url.startsWith(RegExp(r'https?://', caseSensitive: false))) {
      url = 'https://$url';
    }
    return url.endsWith('/') ? url : '$url/';
  }

  /// 明文 HTTP 地址的告警文案；HTTPS 或空地址返回 null。
  ///
  /// 云存档里可能包含账号信息与完整存档，明文传输在公共网络上可被直接读取，
  /// 因此只要用户填了 `http://` 就持续提示（本机回环地址除外）。
  static String? insecureWarning(String value) {
    final url = value.trim().toLowerCase();
    if (url.isEmpty || !url.startsWith('http://')) return null;
    final host = Uri.tryParse(url)?.host ?? '';
    if (host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '10.0.2.2') {
      return null;
    }
    return '当前地址使用明文 HTTP，账号与存档内容可能被网络中的其他人读取，'
        '建议改用 https:// 地址';
  }

  /// 当前配置是否使用加密传输。
  bool get isSecure => baseUrl.toLowerCase().startsWith('https://');

  static String _normalizeRemoteRoot(String value) {
    return value
        .trim()
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .join('/');
  }

  Uri get baseUri => Uri.parse(baseUrl);

  Map<String, String> get _headers {
    final token = base64Encode(utf8.encode('$username:$password'));
    return <String, String>{
      'Authorization': 'Basic $token',
      'User-Agent': 'RetroEngine-CloudSave/1.1',
      'Accept': '*/*',
    };
  }

  /// 把相对路径（已解码）拼接到 WebDAV 根地址。
  Uri uriFor(String relativePath, {bool collection = false}) {
    final segments = <String>[
      ...baseUri.pathSegments.where((s) => s.isNotEmpty),
      ...relativePath.split('/').where((s) => s.isNotEmpty),
    ];
    var path = '/${segments.join('/')}';
    if (collection && !path.endsWith('/')) path = '$path/';
    return baseUri.replace(path: path, query: null, fragment: null);
  }

  /// 完整的云存档目录：`remoteRoot/remoteName`。
  String folderPath(String remoteName) {
    final root = remoteRoot;
    final name = _normalizeRemoteRoot(remoteName);
    if (root.isEmpty) return name;
    if (name.isEmpty) return root;
    return '$root/$name';
  }

  Future<bool> testConnection() async {
    final uri = uriFor(remoteRoot, collection: true);
    try {
      final response = await _send(
        () => http.Request('PROPFIND', uri)
          ..headers.addAll(_headers)
          ..headers['Depth'] = '0'
          ..headers['Content-Type'] = 'application/xml; charset=utf-8',
        timeout: const Duration(seconds: 20),
      );
      final status = response.statusCode;
      // 207/200/405 表示根路径可访问；404/403 说明认证通过但目录尚未创建或受限。
      if (status == 207 ||
          status == 200 ||
          status == 405 ||
          status == 404 ||
          status == 403) {
        return true;
      }
      throw _statusError(status);
    } on WebDavException {
      rethrow;
    } on TimeoutException {
      throw const WebDavException('连接超时，请检查服务器地址与网络');
    } on SocketException catch (e) {
      throw WebDavException('无法连接服务器：${e.message}');
    } on http.ClientException catch (e) {
      throw WebDavException('连接失败：${e.message}');
    }
  }

  /// 列出目录下的直接子项。[path] 为相对 WebDAV 根目录的路径。
  Future<List<WebDavEntry>> list(
    String path, {
    int depth = 1,
    CancellationToken? token,
  }) async {
    final uri = uriFor(path, collection: true);
    final body = utf8.encode('<?xml version="1.0" encoding="utf-8"?>'
        '<d:propfind xmlns:d="DAV:"><d:prop>'
        '<d:displayname/><d:getlastmodified/><d:getcontentlength/>'
        '<d:getetag/><d:resourcetype/></d:prop></d:propfind>');
    http.Response response;
    try {
      response = await _send(
        () => http.Request('PROPFIND', uri)
          ..headers.addAll(_headers)
          ..headers['Depth'] = '$depth'
          ..headers['Content-Type'] = 'application/xml; charset=utf-8'
          ..bodyBytes = body,
        timeout: const Duration(seconds: 30),
        token: token,
      );
    } on WebDavException {
      rethrow;
    } on TimeoutException {
      throw const WebDavException('获取云端目录超时', retryable: true);
    } on SocketException catch (e) {
      throw WebDavException('连接云端失败：${e.message}', retryable: true);
    }

    if (response.statusCode == 404) {
      throw const WebDavException('云端路径不存在（404）', status: 404);
    }
    if (response.statusCode != 207 && response.statusCode != 200) {
      throw _statusError(response.statusCode);
    }
    return _parseMultiStatus(response.bodyBytes, path);
  }

  /// 递归列出一个目录下的全部文件。
  ///
  /// 先尝试一次 `Depth: infinity`（一次请求拿全树）；服务端不支持时退回
  /// 逐层并发扫描（每层最多 [maxConcurrentListings] 个请求同时在跑）。
  Future<WebDavScan> listRecursive(
    String base, {
    int maxFiles = 2000,
    CancellationToken? token,
  }) async {
    if (_supportsInfinity != false) {
      try {
        final entries = await list(base, depth: -1, token: token);
        _supportsInfinity = true;
        final files = <String, WebDavEntry>{};
        for (final entry in entries) {
          if (entry.isDirectory) continue;
          files[entry.relativePath] = entry;
          if (files.length >= maxFiles) {
            return WebDavScan(files: files, truncated: true);
          }
        }
        return WebDavScan(files: files);
      } on WebDavException catch (e) {
        // 403/400/501 等都是「不支持无限深度」的常见表现，退回逐层扫描。
        if (e.status == 401 || e.status == 404) rethrow;
        _supportsInfinity = false;
      }
    }
    return _scanByDepth(base, maxFiles: maxFiles, token: token);
  }

  Future<WebDavScan> _scanByDepth(
    String base, {
    required int maxFiles,
    CancellationToken? token,
  }) async {
    final files = <String, WebDavEntry>{};
    var truncated = false;
    var level = <String>[''];
    var depth = 0;
    while (level.isNotEmpty && depth <= 12) {
      final next = <String>[];
      for (var i = 0; i < level.length; i += maxConcurrentListings) {
        token?.throwIfCancelled();
        final batch = level.skip(i).take(maxConcurrentListings).toList();
        final results = await Future.wait(
          batch.map((prefix) async {
            final path = prefix.isEmpty ? base : '$base/$prefix';
            final entries = await list(path, token: token);
            return MapEntry(prefix, entries);
          }),
        );
        for (final result in results) {
          final prefix = result.key;
          for (final entry in result.value) {
            final relative =
                prefix.isEmpty ? entry.name : '$prefix/${entry.name}';
            if (entry.isDirectory) {
              next.add(relative);
            } else {
              files[relative] = entry;
              if (files.length >= maxFiles) {
                return WebDavScan(files: files, truncated: true);
              }
            }
          }
        }
      }
      level = next;
      depth++;
    }
    if (level.isNotEmpty) truncated = true;
    return WebDavScan(files: files, truncated: truncated);
  }

  /// 读取单个远端文件的元信息；不存在时返回 null。
  Future<WebDavEntry?> stat(String path, {CancellationToken? token}) async {
    final parent = path.contains('/')
        ? path.substring(0, path.lastIndexOf('/'))
        : '';
    final name = path.split('/').last;
    try {
      final entries = await list(parent, token: token);
      for (final entry in entries) {
        if (entry.name == name) return entry;
      }
      return null;
    } on WebDavException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// 逐级创建目录，已存在的层级忽略。
  Future<void> ensureDirectory(String path, {CancellationToken? token}) async {
    final parts = path.split('/').where((s) => s.isNotEmpty).toList();
    var current = '';
    for (final part in parts) {
      token?.throwIfCancelled();
      current = current.isEmpty ? part : '$current/$part';
      final uri = uriFor(current, collection: true);
      try {
        final response = await _send(
          () => http.Request('MKCOL', uri)
            ..headers.addAll(_headers)
            ..headers['Content-Length'] = '0',
          timeout: const Duration(seconds: 20),
          token: token,
        );
        final status = response.statusCode;
        // 201 创建成功；405 已存在；301/302 部分服务会重定向；403 可能已存在但无权限。
        if (status == 201 || status == 200 || status == 405 || status == 301) {
          continue;
        }
        if (status == 401) throw _statusError(status);
        if (status == 409) {
          throw const WebDavException('云端父目录不存在或没有写入权限（409）');
        }
        throw _statusError(status);
      } on WebDavException {
        rethrow;
      } on TimeoutException {
        throw const WebDavException('创建云端目录超时', retryable: true);
      } on SocketException catch (e) {
        throw WebDavException('连接云端失败：${e.message}', retryable: true);
      }
    }
  }

  /// 上传本地文件，返回服务端 ETag（不支持时返回 null）。
  ///
  /// [ifMatch] 为预期的云端 ETag：云端被其他设备改成别的版本时服务端会返回
  /// 412（部分服务用 409），这里统一抛 [WebDavException.precondition]，
  /// 由调用方重新读取远端再决定是「同一内容无需同步」还是「真冲突」。
  /// [ifNoneMatch] 为 true 时表示「仅当云端不存在才写入」（If-None-Match: *）。
  Future<String?> upload(
    String path,
    File file, {
    String? ifMatch,
    bool ifNoneMatch = false,
    CancellationToken? token,
  }) async {
    final uri = uriFor(path);
    try {
      final length = await file.length();
      // 边读边发：PSP 记忆卡、多光盘 srm 等大存档不再整份读进内存。
      final request = http.StreamedRequest('PUT', uri)
        ..headers.addAll(<String, String>{
          ..._headers,
          'Content-Type': 'application/octet-stream',
        })
        ..contentLength = length;
      // 只有强 ETag 才能用于 If-Match：弱 ETag（W/"…"）在强比较下永远不相等，
      // 回带只会让服务端每次都回 412。拿不到强 ETag 时退化为无条件写入。
      final match = _strongEntityTag(ifMatch);
      if (ifNoneMatch) {
        request.headers['If-None-Match'] = '*';
      } else if (match != null) {
        request.headers['If-Match'] = match;
      }
      final pipe = _pipeFileToSink(file, request.sink, token);
      final response = await _client
          .send(request)
          .timeout(requestTimeout)
          .then(http.Response.fromStream);
      // 等灌流结束再判断结果，避免未捕获异常泄漏到 zone。
      try {
        await pipe;
      } catch (_) {}
      final status = response.statusCode;
      if (status == 409 || status == 412) {
        throw WebDavException(
          '云端文件已被其他设备修改（$status）',
          precondition: true,
          status: status,
        );
      }
      if (status != 200 && status != 201 && status != 204) {
        throw _statusError(status);
      }
      return _cleanEtag(response.headers['etag']);
    } on WebDavException {
      rethrow;
    } on FileSystemException catch (e) {
      throw WebDavException('读取本地文件失败：${e.message}');
    } on TimeoutException {
      throw const WebDavException('上传超时，请检查网络', retryable: true);
    } on SocketException catch (e) {
      throw WebDavException('上传失败：${e.message}', retryable: true);
    } catch (e) {
      if (e is SyncCancelledException) rethrow;
      throw WebDavException('上传失败：$e', retryable: isTransientError(e));
    }
  }

  /// 按块把本地文件灌入请求 sink，读取失败时把错误交给请求方处理。
  static Future<void> _pipeFileToSink(
    File file,
    StreamSink<List<int>> sink,
    CancellationToken? token,
  ) async {
    void fail(Object error, [StackTrace? stack]) {
      try {
        sink.addError(error, stack);
      } catch (_) {
        // sink 已被客户端关闭，无需再上报。
      }
    }

    try {
      await for (final chunk in file.openRead()) {
        if (token?.isCancelled ?? false) {
          fail(const SyncCancelledException());
          break;
        }
        sink.add(chunk);
      }
    } catch (e, stack) {
      fail(e, stack);
    } finally {
      try {
        await sink.close();
      } catch (_) {}
    }
  }

  /// 下载文件内容。返回的 [WebDavContent] 带有 ETag 与声明长度，
  /// 调用方据此做大小 / 哈希校验后再落盘。
  Future<WebDavContent> download(
    String path, {
    CancellationToken? token,
    String? ifNoneMatch,
  }) async {
    final uri = uriFor(path);
    final builder = BytesBuilder(copy: false);
    var received = 0;
    var expectedTotal = 0;
    String? etag;
    String? rawEtag;
    Object? lastError;

    for (var attempt = 0; attempt < 3; attempt++) {
      token?.throwIfCancelled();
      try {
        final headers = <String, String>{..._headers};
        if (ifNoneMatch != null && ifNoneMatch.isNotEmpty) {
          headers['If-None-Match'] = _quoteEtag(ifNoneMatch);
        }
        // 断点续传：上一次已经收到的字节不再重复下载。
        if (received > 0) headers['Range'] = 'bytes=$received-';

        final streamed = await _client
            .send(http.Request('GET', uri)..headers.addAll(headers))
            .timeout(requestTimeout);
        token?.throwIfCancelled();
        final status = streamed.statusCode;
        if (status == 404) {
          await streamed.stream.drain<void>();
          throw const WebDavException('云端文件不存在（404）', status: 404);
        }
        if (status != 200 && status != 206) {
          await streamed.stream.drain<void>();
          throw _statusError(status);
        }

        if (status == 206) {
          // 服务端必须从我们指定的偏移继续；否则丢弃已有缓冲重新来。
          final total = _totalFromContentRange(streamed.headers['content-range']);
          final start = _startFromContentRange(streamed.headers['content-range']);
          if (start != received || total == null) {
            builder.clear();
            received = 0;
          }
          expectedTotal = total ?? expectedTotal;
        } else {
          // 服务端忽略了 Range，返回的是完整内容，之前的缓冲全部作废。
          if (received > 0) {
            builder.clear();
            received = 0;
          }
          expectedTotal =
              int.tryParse(streamed.headers['content-length'] ?? '') ?? 0;
        }
        final headerEtag = streamed.headers['etag']?.trim();
        if (headerEtag != null && headerEtag.isNotEmpty) {
          rawEtag ??= headerEtag;
          etag ??= _cleanEtag(headerEtag);
        }

        await for (final chunk in streamed.stream) {
          token?.throwIfCancelled();
          builder.add(chunk);
          received += chunk.length;
        }

        if (expectedTotal > 0 && received != expectedTotal) {
          throw WebDavException(
            '下载不完整（$received/$expectedTotal 字节）',
            retryable: true,
          );
        }
        return WebDavContent(
          bytes: builder.takeBytes(),
          etag: etag,
          rawEtag: rawEtag,
          declaredLength: expectedTotal > 0 ? expectedTotal : received,
        );
      } on SyncCancelledException {
        rethrow;
      } catch (error) {
        lastError = error;
        final retryable = (error is WebDavException && error.retryable) ||
            error is TimeoutException ||
            error is SocketException;
        if (!retryable || attempt == 2) {
          if (error is WebDavException) rethrow;
          if (error is TimeoutException) {
            throw const WebDavException('下载超时，请检查网络', retryable: true);
          }
          if (error is SocketException) {
            throw WebDavException('下载失败：${error.message}', retryable: true);
          }
          throw WebDavException('下载失败：$error', retryable: true);
        }
        await Future<void>.delayed(Duration(milliseconds: 300 * (1 << attempt)));
      }
    }
    throw WebDavException('下载失败：$lastError', retryable: true);
  }

  static int? _totalFromContentRange(String? value) {
    if (value == null) return null;
    final slash = value.lastIndexOf('/');
    if (slash < 0) return null;
    return int.tryParse(value.substring(slash + 1).trim());
  }

  static int? _startFromContentRange(String? value) {
    if (value == null || !value.startsWith('bytes')) return null;
    final match = RegExp(r'bytes\s+(\d+)-').firstMatch(value);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  Future<void> delete(String path, {CancellationToken? token}) async {
    final uri = uriFor(path);
    try {
      final response = await _send(
        () => http.Request('DELETE', uri)..headers.addAll(_headers),
        timeout: const Duration(seconds: 30),
        token: token,
      );
      final status = response.statusCode;
      if (status == 200 || status == 204 || status == 404) return;
      throw _statusError(status);
    } on WebDavException {
      rethrow;
    } on TimeoutException {
      throw const WebDavException('删除云端文件超时', retryable: true);
    } on SocketException catch (e) {
      throw WebDavException('删除失败：${e.message}', retryable: true);
    }
  }

  /// 重命名/移动云端文件，用于冲突时保留云端副本。
  Future<void> move(
    String from,
    String to, {
    CancellationToken? token,
  }) async {
    final source = uriFor(from);
    final destination = uriFor(to);
    try {
      final response = await _client
          .send(http.Request('MOVE', source)
            ..headers.addAll(_headers)
            ..headers['Destination'] = destination.toString()
            ..headers['Overwrite'] = 'F')
          .timeout(const Duration(seconds: 30));
      await response.stream.drain<void>();
      final status = response.statusCode;
      if (status == 201 || status == 204 || status == 200) return;
      throw _statusError(status);
    } on TimeoutException {
      throw const WebDavException('移动云端文件超时', retryable: true);
    } on SocketException catch (e) {
      throw WebDavException('移动云端文件失败：${e.message}', retryable: true);
    }
  }

  void close() => _client.close();

  /// 发送请求：对可重试的失败（超时 / 网络 / 5xx / 429）做指数退避重试。
  Future<http.Response> _send(
    http.Request Function() build, {
    required Duration timeout,
    CancellationToken? token,
    int attempts = 3,
  }) {
    return retryWithBackoff(
      (_) async {
        final response =
            await _client.send(build()).timeout(timeout).then(
                  http.Response.fromStream,
                );
        final status = response.statusCode;
        if (status == 408 || status == 425 || status == 429 || status >= 500) {
          throw WebDavException(
            'WebDAV 服务暂时不可用（HTTP $status）',
            retryable: true,
            status: status,
          );
        }
        return response;
      },
      attempts: attempts,
      token: token,
      shouldRetry: (error) =>
          (error is WebDavException && error.retryable) ||
          error is TimeoutException ||
          error is SocketException ||
          error is http.ClientException,
    );
  }

  static String? _cleanEtag(String? raw) {
    if (raw == null) return null;
    var value = raw.trim();
    if (value.isEmpty) return null;
    if (value.startsWith('W/')) value = value.substring(2);
    value = value.replaceAll('"', '');
    return value.isEmpty ? null : value;
  }

  static String _quoteEtag(String etag) {
    final value = _cleanEtag(etag) ?? etag;
    return '"$value"';
  }

  /// 规整成可直接放进 `If-Match` 的强实体标签。
  ///
  /// 已经带引号的原样使用；裸值补引号；弱 ETag（`W/` 前缀）返回 null，
  /// 由调用方降级为无条件写入。
  static String? _strongEntityTag(String? etag) {
    if (etag == null) return null;
    final value = etag.trim();
    if (value.isEmpty) return null;
    if (value.toUpperCase().startsWith('W/')) return null;
    if (value.length > 1 && value.startsWith('"') && value.endsWith('"')) {
      return value;
    }
    final clean = _cleanEtag(value);
    return clean == null ? null : '"$clean"';
  }

  List<WebDavEntry> _parseMultiStatus(Uint8List bytes, String requestPath) {
    final xml = utf8.decode(bytes, allowMalformed: true);
    final blocks = RegExp(
      r'<(?:\w+:)?response\b[^>]*>([\s\S]*?)</(?:\w+:)?response>',
      caseSensitive: false,
    ).allMatches(xml);

    final request = requestPath.replaceAll(RegExp(r'^/+|/+$'), '');
    final entries = <WebDavEntry>[];

    for (final block in blocks) {
      final body = block.group(1) ?? '';
      // 跳过 404 的占位 entry。
      final statusText = _firstTag(body, 'status');
      if (statusText != null && statusText.contains('404')) continue;

      final hrefRaw = _firstTag(body, 'href');
      if (hrefRaw == null || hrefRaw.isEmpty) continue;

      Uri href;
      try {
        href = Uri.parse(hrefRaw);
      } catch (_) {
        continue;
      }
      String decodedPath;
      try {
        decodedPath = Uri.decodeComponent(href.path);
      } catch (_) {
        decodedPath = href.path;
      }
      final isDirectory = body.toLowerCase().contains(':collection') ||
          decodedPath.endsWith('/');
      decodedPath = decodedPath.replaceAll(RegExp(r'/+$'), '');

      // href 可能是服务器完整路径（例如 Nextcloud 的 /remote.php/dav/...），
      // 因此按路径段匹配请求目录，取其后的部分作为相对路径。
      final hrefSegments = decodedPath
          .split('/')
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      final requestSegments =
          request.split('/').where((s) => s.isNotEmpty).toList(growable: false);
      final matchIndex = _findSegments(hrefSegments, requestSegments);

      String relative;
      if (matchIndex >= 0) {
        final rest =
            hrefSegments.sublist(matchIndex + requestSegments.length);
        // 目录自身也出现在 Multi-Status 中，跳过。
        if (rest.isEmpty) continue;
        relative = rest.join('/');
      } else if (hrefSegments.isNotEmpty) {
        // 兼容反向代理等 href 前缀完全不同的情况，退化为取文件名。
        relative = hrefSegments.last;
      } else {
        continue;
      }
      if (relative.isEmpty) continue;

      final name = relative.split('/').last;

      final modified = _parseHttpDate(_firstTag(body, 'getlastmodified'));
      final size = int.tryParse(_firstTag(body, 'getcontentlength') ?? '') ?? 0;
      final etag = _cleanEtag(_firstTag(body, 'getetag'));

      entries.add(WebDavEntry(
        name: name,
        relativePath: relative,
        isDirectory: isDirectory,
        modified: modified,
        size: size,
        etag: etag,
      ));
    }
    return entries;
  }

  /// 在 [haystack] 中查找连续出现的路径段序列 [needle]，返回起始下标。
  static int _findSegments(List<String> haystack, List<String> needle) {
    if (needle.isEmpty || needle.length > haystack.length) return -1;
    for (var i = 0; i <= haystack.length - needle.length; i++) {
      var matched = true;
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          matched = false;
          break;
        }
      }
      if (matched) return i;
    }
    return -1;
  }

  static String? _firstTag(String xml, String localName) {
    final match = RegExp(
      '<(?:\\w+:)?$localName\\b[^>]*>([\\s\\S]*?)</(?:\\w+:)?$localName>',
      caseSensitive: false,
    ).firstMatch(xml);
    return match?.group(1)?.trim();
  }

  static DateTime? _parseHttpDate(String? value) {
    if (value == null || value.isEmpty) return null;
    try {
      return HttpDate.parse(value);
    } catch (_) {
      try {
        return DateTime.parse(value);
      } catch (_) {
        return null;
      }
    }
  }

  WebDavException _statusError(int status) {
    switch (status) {
      case 401:
        return WebDavException(
          'WebDAV 认证失败，请检查账号与密码（401）',
          status: status,
        );
      case 403:
        return WebDavException(
          'WebDAV 拒绝访问，可能触发了服务商限流（403）',
          status: status,
        );
      case 404:
        return WebDavException('云端路径不存在（404）', status: status);
      case 409:
        return WebDavException(
          '云端目录冲突或父目录不存在（409）',
          status: status,
        );
      case 412:
        return WebDavException(
          '云端文件已被其他设备修改（412）',
          precondition: true,
          status: status,
        );
      case 423:
        return WebDavException('云端文件被锁定（423）', status: status);
      case 507:
        return WebDavException('云端空间不足（507）', status: status);
      case 408:
      case 425:
      case 429:
        return WebDavException(
          'WebDAV 服务繁忙，请稍后重试（HTTP $status）',
          retryable: true,
          status: status,
        );
      default:
        final retryable = status >= 500;
        return WebDavException(
          'WebDAV 请求失败（HTTP $status）',
          retryable: retryable,
          status: status,
        );
    }
  }
}