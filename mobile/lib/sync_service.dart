import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:flutter/services.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'models.dart';
import 'local_state_store.dart';

class SyncTestResult {
  final bool success;
  final String message;
  SyncTestResult(this.success, this.message);
}

typedef SyncSnapshot = ({String etag, String json});

abstract class SyncStorageProvider {
  bool get notModified;
  set cached(SyncSnapshot? value);
  SyncSnapshot? snapshot(String json);
  Future<SyncTestResult> testConnection();
  Future<String?> downloadDataJson();
  Future<bool> uploadDataJson(String json);
}

class SyncConflictException implements Exception {
  @override
  String toString() => '云端数据已变化，请重新合并后同步。';
}

mixin RevisionedStorage {
  String? _etag;
  SyncSnapshot? cached;
  bool notModified = false;
  SyncSnapshot? snapshot(String json) =>
      _etag == null ? null : (etag: _etag!, json: json);
  Map<String, String> get readHeaders => {
    if (cached != null) 'If-None-Match': cached!.etag,
  };

  String? readResult(http.Response response) {
    final previous = cached;
    notModified = response.statusCode == 304 && previous != null;
    if (notModified && previous != null) {
      _missing = false;
      _etag = previous.etag;
      return previous.json;
    }
    observeRevision(response.statusCode, response.headers);
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode} ${response.reasonPhrase}');
    }
    return utf8.decode(response.bodyBytes);
  }

  bool _missing = false;
  void observeRevision(int status, Map<String, String> headers) {
    _missing = status == 404;
    final tag = headers['etag'];
    _etag = tag != null && tag.startsWith('"') && tag.endsWith('"') ? tag : null;
  }
  Map<String, String> get conditionalHeaders => {
    if (_missing) 'If-None-Match': '*',
    if (!_missing && _etag != null) 'If-Match': _etag!,
  };
  bool writeResult(int status, Map<String, String> headers) {
    if (status == 412) throw SyncConflictException();
    if (status < 200 || status >= 300) return false;
    observeRevision(status, headers);
    return true;
  }
}

class WebDavSyncProvider with RevisionedStorage implements SyncStorageProvider {
  final String url;
  final String username;
  final String password;
  final String remotePath;
  bool _parentsChecked = false;
  late final String _baseUrl;
  late final String _cleanRemotePath;
  late final Map<String, String> _headers;

  WebDavSyncProvider({
    required this.url,
    required this.username,
    required this.password,
    required this.remotePath,
    SyncChannel channel = SyncChannel.standard,
  }) {
    _baseUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    var path = remotePath.trim();
    if (path.isEmpty) path = '/papertodo/data.json';
    if (!path.startsWith('/')) path = '/$path';
    if (channel == SyncChannel.knowledge) path += '.knowledge.json';
    _cleanRemotePath = path;

    _headers = {
      'User-Agent': 'PaperTodo-Android/0.0.3',
    };
    if (username.isNotEmpty) {
      final auth = base64Encode(utf8.encode('$username:$password'));
      _headers['Authorization'] = 'Basic $auth';
    }
  }

  Uri _getUri(String path) {
    final cleanPath = path.replaceFirst(RegExp(r'^/+'), '');
    return Uri.parse('$_baseUrl/$cleanPath');
  }

  @override
  Future<SyncTestResult> testConnection() async {
    if (_baseUrl.isEmpty) {
      return SyncTestResult(false, '服务器地址不能为空');
    }
    try {
      final uri = _getUri(_cleanRemotePath);
      final resp = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 15));
      if (resp.statusCode == 200) {
        return SyncTestResult(true, '连接成功，找到云端数据文件');
      } else if (resp.statusCode == 404 ||
          (resp.statusCode == 409 && await _directoryRequest('PROPFIND', '/') == 207 &&
              _cleanRemotePath.lastIndexOf('/') > 0 &&
              await _directoryRequest('PROPFIND', _cleanRemotePath.substring(0, _cleanRemotePath.lastIndexOf('/') + 1)) == 404)) {
        return SyncTestResult(true, '连接成功（云端文件尚未创建，同步时将自动创建）');
      } else if (resp.statusCode == 401 || resp.statusCode == 403) {
        return SyncTestResult(false, '认证失败，请检查账号和密码');
      }
      return SyncTestResult(false, 'HTTP ${resp.statusCode}: ${resp.reasonPhrase}');
    } catch (e) {
      return SyncTestResult(false, '连接错误: $e');
    }
  }

  @override
  Future<String?> downloadDataJson() async {
    final uri = _getUri(_cleanRemotePath);
    var response = await http.get(uri, headers: {..._headers, ...readHeaders})
        .timeout(const Duration(seconds: 20));
    if (response.statusCode == 409) {
      await _ensureParentDirs();
      response = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 20));
    }
    return readResult(response);
  }

  @override
  Future<bool> uploadDataJson(String json) async {
    final uri = _getUri(_cleanRemotePath);
    if (_missing) await _ensureParentDirs();
    final resp = await http.put(
      uri,
      headers: {
        ..._headers,
        ...conditionalHeaders,
        'Content-Type': 'application/json; charset=utf-8',
      },
      body: utf8.encode(json),
    ).timeout(const Duration(seconds: 25));

    if (resp.statusCode == 409) {
      _parentsChecked = false;
      await _ensureParentDirs();
      final retry = await http.put(
        uri,
        headers: {
          ..._headers,
          ...conditionalHeaders,
          'Content-Type': 'application/json; charset=utf-8',
        },
        body: utf8.encode(json),
      ).timeout(const Duration(seconds: 25));
      return writeResult(retry.statusCode, retry.headers);
    }

    return writeResult(resp.statusCode, resp.headers);
  }

  Future<void> _ensureParentDirs() async {
    if (_parentsChecked) return;
    final parts = _cleanRemotePath.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.length <= 1) return;
    parts.removeLast(); // drop file name

    String current = '';
    for (final seg in parts) {
      current += '/$seg';
      final status = await _directoryRequest('PROPFIND', '$current/');
      if (status >= 200 && status < 300) continue;
      if (status != 404) throw HttpException('PROPFIND HTTP $status');
      final created = await _directoryRequest('MKCOL', current);
      if (created != 405 && (created < 200 || created >= 300)) {
        throw HttpException('MKCOL HTTP $created');
      }
    }
    _parentsChecked = true;
  }

  Future<int> _directoryRequest(String method, String path) async {
    final req = http.Request(method, _getUri(path))..headers.addAll(_headers);
    if (method == 'PROPFIND') req.headers['Depth'] = '0';
    final response = await req.send().timeout(const Duration(seconds: 20));
    await response.stream.drain<void>();
    return response.statusCode;
  }
}

class S3SyncProvider with RevisionedStorage implements SyncStorageProvider {
  final String endpoint;
  final String bucket;
  final String accessKey;
  final String secretKey;
  final String region;
  static const String objectKey = 'papertodo/data.json';
  final SyncChannel channel;

  S3SyncProvider({
    required this.endpoint,
    required this.bucket,
    required this.accessKey,
    required this.secretKey,
    required this.region,
    this.channel = SyncChannel.standard,
  });

  Uri _getObjectUri() {
    final cleanEndpoint = endpoint.trim().replaceAll(RegExp(r'/+$'), '');
    final key = channel == SyncChannel.knowledge ? '$objectKey.knowledge.json' : objectKey;
    return Uri.parse('$cleanEndpoint/$bucket/$key');
  }

  @override
  Future<SyncTestResult> testConnection() async {
    if (endpoint.isEmpty || bucket.isEmpty) {
      return SyncTestResult(false, 'S3 配置不完整（请填写 Endpoint 和 Bucket）');
    }
    try {
      final uri = _getObjectUri();
      final req = http.Request('HEAD', uri);
      _signRequest(req, uri, 'HEAD', []);
      final streamed = await req.send().timeout(const Duration(seconds: 15));
      if (streamed.statusCode == 200) {
        return SyncTestResult(true, '连接成功，找到云端数据文件');
      } else if (streamed.statusCode == 404) {
        return SyncTestResult(true, '连接成功（云端文件尚未创建，同步时将自动生成）');
      } else if (streamed.statusCode == 401 || streamed.statusCode == 403) {
        return SyncTestResult(false, '认证失败，请检查 AccessKey/SecretKey');
      }
      return SyncTestResult(false, 'HTTP ${streamed.statusCode}');
    } catch (e) {
      return SyncTestResult(false, '连接错误: $e');
    }
  }

  @override
  Future<String?> downloadDataJson() async {
    final uri = _getObjectUri();
    final req = http.Request('GET', uri)..headers.addAll(readHeaders);
    _signRequest(req, uri, 'GET', []);
    final streamed = await req.send().timeout(const Duration(seconds: 20));
    return readResult(await http.Response.fromStream(streamed));
  }

  @override
  Future<bool> uploadDataJson(String json) async {
    final uri = _getObjectUri();
    final bytes = utf8.encode(json);
    final req = http.Request('PUT', uri)
      ..headers['Content-Type'] = 'application/json'
      ..bodyBytes = bytes;

    req.headers.addAll(conditionalHeaders);
    _signRequest(req, uri, 'PUT', bytes);
    final streamed = await req.send().timeout(const Duration(seconds: 25));
    await streamed.stream.drain<void>();
    return writeResult(streamed.statusCode, streamed.headers);
  }

  void _signRequest(http.Request req, Uri uri, String method, List<int> payload) {
    final now = DateTime.now().toUtc();
    final amzDate = '${now.year.toString().padLeft(4, '0')}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}T'
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}'
        '${now.second.toString().padLeft(2, '0')}Z';
    final dateStamp = amzDate.substring(0, 8);

    req.headers['x-amz-date'] = amzDate;
    final payloadHash = sha256.convert(payload).toString();
    req.headers['x-amz-content-sha256'] = payloadHash;

    final host = uri.host + (uri.hasPort && uri.port != 80 && uri.port != 443 ? ':${uri.port}' : '');
    req.headers['Host'] = host;

    final canonicalUri = uri.path;
    final canonicalHeaders = 'host:$host\nx-amz-content-sha256:$payloadHash\nx-amz-date:$amzDate\n';
    const signedHeaders = 'host;x-amz-content-sha256;x-amz-date';

    final canonicalRequest = '$method\n$canonicalUri\n\n$canonicalHeaders\n$signedHeaders\n$payloadHash';
    final canonicalRequestHash = sha256.convert(utf8.encode(canonicalRequest)).toString();

    final cleanRegion = region.isEmpty ? 'us-east-1' : region;
    final credentialScope = '$dateStamp/$cleanRegion/s3/aws4_request';
    final stringToSign = 'AWS4-HMAC-SHA256\n$amzDate\n$credentialScope\n$canonicalRequestHash';

    final kSecret = utf8.encode('AWS4$secretKey');
    final kDate = Hmac(sha256, kSecret).convert(utf8.encode(dateStamp)).bytes;
    final kRegion = Hmac(sha256, kDate).convert(utf8.encode(cleanRegion)).bytes;
    final kService = Hmac(sha256, kRegion).convert(utf8.encode('s3')).bytes;
    final kSigning = Hmac(sha256, kService).convert(utf8.encode('aws4_request')).bytes;

    final signature = Hmac(sha256, kSigning).convert(utf8.encode(stringToSign)).toString();
    final authHeader = 'AWS4-HMAC-SHA256 Credential=$accessKey/$credentialScope, SignedHeaders=$signedHeaders, Signature=$signature';

    req.headers['Authorization'] = authHeader;
  }
}

class CustomHttpSyncProvider with RevisionedStorage implements SyncStorageProvider {
  final String serverUrl;
  final String token;
  final SyncChannel channel;
  String get _syncPath => channel == SyncChannel.knowledge ? '/api/v1/sync/knowledge' : '/api/v1/sync';

  CustomHttpSyncProvider({required this.serverUrl, required this.token, this.channel = SyncChannel.standard});

  Uri _getUri(String path) {
    final clean = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$clean/${path.replaceFirst(RegExp(r'^/+'), '')}');
  }

  Map<String, String> get _headers => {
        'User-Agent': 'PaperTodo-Android/0.0.3',
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  Future<bool> supportsKnowledge() async {
    final ping = await http.get(_getUri('/api/v1/ping'), headers: _headers).timeout(const Duration(seconds: 10));
    if ({404, 405, 501}.contains(ping.statusCode)) return false;
    if (ping.statusCode != 200) throw HttpException('HTTP ${ping.statusCode}');
    try {
      final body = jsonDecode(utf8.decode(ping.bodyBytes));
      return body is Map && body['app'] == 'PaperTodo.SyncServer' &&
          body['capabilities'] is List && (body['capabilities'] as List).contains('knowledge');
    } on FormatException {
      return false;
    }
  }

  @override
  Future<SyncTestResult> testConnection() async {
    if (serverUrl.isEmpty) {
      return SyncTestResult(false, '服务器地址不能为空');
    }
    try {
      // Older servers expose /ping publicly; it cannot verify the Token.
      final resp = await http.get(_getUri(_syncPath), headers: _headers).timeout(const Duration(seconds: 15));
      if (resp.statusCode == 200) {
        SyncJson.parse(utf8.decode(resp.bodyBytes), channel: channel);
        return SyncTestResult(true, '连接成功，已验证数据读取权限');
      }
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        return SyncTestResult(false, '认证失败（HTTP ${resp.statusCode}），请核对服务地址及访问密钥 Token。');
      }
      if (resp.statusCode == 404) {
        final ping = await http.get(_getUri('/api/v1/ping'), headers: _headers).timeout(const Duration(seconds: 10));
        final body = ping.statusCode == 200 ? jsonDecode(utf8.decode(ping.bodyBytes)) : null;
        if (body is Map && body['app'] == 'PaperTodo.SyncServer') {
          return SyncTestResult(true, '连接成功，云端数据文件尚未创建，首次同步时将验证写入权限');
        }
        return SyncTestResult(false, '数据接口不存在，请核对完整服务地址及应用路径。');
      }
      return SyncTestResult(false, 'HTTP ${resp.statusCode}');
    } on FormatException {
      return SyncTestResult(false, '服务器未返回有效的 PaperTodo 数据，请核对完整服务地址及应用路径。');
    } catch (e) {
      return SyncTestResult(false, '连接错误: $e');
    }
  }

  @override
  Future<String?> downloadDataJson() async {
    final resp = await http.get(_getUri(_syncPath), headers: {..._headers, ...readHeaders})
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw HttpException('认证失败（HTTP ${resp.statusCode}），请核对服务地址及访问密钥 Token。');
    }
    return readResult(resp);
  }

  @override
  Future<bool> uploadDataJson(String json) async {
    final resp = await http.post(
      _getUri(_syncPath),
      headers: {
        ..._headers,
        ...conditionalHeaders,
        'Content-Type': 'application/json; charset=utf-8',
      },
      body: utf8.encode(json),
    ).timeout(const Duration(seconds: 20));
    return writeResult(resp.statusCode, resp.headers);
  }
}

class SyncManager {
  static final _snapshots = Expando<Map<SyncChannel, ({String key, SyncSnapshot data})>>();
  static final Map<String, LocalStateStore> _stores = {};
  static final Expando<SyncChangeTracker> _trackers = Expando();
  static Future<SyncTestResult>? _inFlight;

  static SyncChangeTracker _tracker(AppState state) =>
      _trackers[state] ??= (SyncChangeTracker()..capture(state));

  static SyncStorageProvider createProvider(AppState state, {SyncChannel channel = SyncChannel.standard}) {
    switch (state.syncProvider) {
      case 's3':
        return S3SyncProvider(endpoint: state.syncS3Endpoint, bucket: state.syncS3Bucket,
          accessKey: state.syncS3AccessKey, secretKey: state.syncS3SecretKey, region: state.syncS3Region, channel: channel);
      case 'custom':
        return CustomHttpSyncProvider(serverUrl: state.syncCustomServerUrl, token: state.syncCustomToken, channel: channel);
      default:
        return WebDavSyncProvider(url: state.syncWebDavUrl, username: state.syncWebDavUsername,
          password: state.syncWebDavPassword, remotePath: state.syncWebDavRemotePath, channel: channel);
    }
  }

  static Future<File> getLocalDataFile() async {
    final path = Platform.isAndroid
        ? await const MethodChannel('com.papertodo.mobile/companion').invokeMethod<String>('applicationDocumentsPath')
        : await PathProviderPlatform.instance.getApplicationDocumentsPath();
    if (path == null || path.isEmpty) {
      throw LocalStateLoadException('无法定位本地数据目录。');
    }
    return File('$path/data.json');
  }

  static Future<LocalStateStore> _store() async {
    final file = await getLocalDataFile();
    return _stores.putIfAbsent(file.path, () => LocalStateStore(file));
  }

  static Future<AppState> loadLocalState() async {
    final state = await (await _store()).load();
    _trackers[state] = SyncChangeTracker()..capture(state);
    return state;
  }

  static Future<void> saveLocalState(AppState state) async {
    _tracker(state).update(state);
    await (await _store()).save(state);
  }

  static Future<AppState> restoreLocalState(String contents) async {
    final state = await (await _store()).restore(contents);
    _trackers[state] = SyncChangeTracker()..capture(state);
    return state;
  }

  static Future<void> refreshLocalState(AppState state) async {
    _tracker(state).update(state);
    final disk = await (await _store()).load();
    SyncJson.apply(state, DataMergeEngine.merge(state, disk).mergedState);
    _tracker(state).capture(state);
  }

  static Future<SyncTestResult> sync(AppState state) {
    final running = _inFlight;
    if (running != null) return running;
    final operation = _sync(state);
    _inFlight = operation;
    return operation.whenComplete(() {
      if (identical(_inFlight, operation)) _inFlight = null;
    });
  }

  static String _configuration(AppState state) => jsonEncode([
    state.syncEnabled, state.syncProvider,
    state.syncWebDavUrl, state.syncWebDavUsername, state.syncWebDavPassword, state.syncWebDavRemotePath,
    state.syncS3Endpoint, state.syncS3Bucket, state.syncS3AccessKey, state.syncS3SecretKey, state.syncS3Region,
    state.syncCustomServerUrl, state.syncCustomToken,
  ]);

  static bool _hasKnowledge(AppState state) => state.papers.any((p) => p.type == 'knowledge') ||
      state.syncTombstones.any(SyncJson.isKnowledgeDeletion);

  static void _checkConfiguration(AppState state, String configuration) {
    if (!state.syncEnabled || configuration != _configuration(state)) {
      throw const _SyncConfigurationChanged();
    }
  }

  static Future<SyncTestResult> _sync(AppState state) async {
    if (!state.syncEnabled) return SyncTestResult(false, '未开启同步');
    final configuration = _configuration(state);
    try {
      await saveLocalState(state);
      final standard = await _syncChannel(state, configuration, SyncChannel.standard);
      final knowledge = await _syncChannel(state, configuration, SyncChannel.knowledge);
      final unavailableMessage = knowledge.unavailable && _hasKnowledge(state);
      final success = standard.error == null && knowledge.error == null && !unavailableMessage;
      if (standard.error == null || knowledge.error == null && !knowledge.unavailable) {
        state.lastSyncTimeUtc = DateTime.now().millisecondsSinceEpoch;
      }
      state.lastSyncStatus = switch ((standard.error, knowledge.error, knowledge.unavailable)) {
        (null, null, false) => '同步成功',
        (null, null, true) => unavailableMessage ? '常规内容已同步。此服务器不支持知识同步，知识纸片保存在本机。' : '同步成功',
        (null, final error?, _) => '常规内容已同步，知识同步失败（$error）。',
        (final error?, null, false) => '知识纸片已同步，常规内容同步失败（$error）。',
        (final error?, null, true) => unavailableMessage
            ? '常规内容同步失败（$error）。此服务器不支持知识同步，知识纸片保存在本机。'
            : '同步失败：$error',
        (final first?, final second?, _) => '同步失败：常规内容（$first），知识纸片（$second）。',
      };
      await saveLocalState(state);
      return SyncTestResult(success, state.lastSyncStatus);
    } on _SyncConfigurationChanged {
      return SyncTestResult(false, '同步配置已更改，请重试。');
    } catch (error) {
      state.lastSyncStatus = '同步失败: $error';
      try { await saveLocalState(state); } catch (_) { /* Keep a failed load read-only. */ }
      return SyncTestResult(false, state.lastSyncStatus);
    }
  }

  static Future<({String? error, bool unavailable})> _syncChannel(
      AppState state, String configuration, SyncChannel channel) async {
    _checkConfiguration(state, configuration);
    final snapshots = _snapshots[state] ??= {};
    try {
      final provider = createProvider(state, channel: channel);
      if (channel == SyncChannel.knowledge && provider is CustomHttpSyncProvider &&
          !await provider.supportsKnowledge()) {
        _checkConfiguration(state, configuration);
        snapshots.remove(channel);
        return (error: null, unavailable: true);
      }
      final key = sha256.convert(utf8.encode(configuration)).toString();
      final previous = snapshots[channel];
      provider.cached = previous?.key == key ? previous?.data : null;
      for (var attempt = 0; ; attempt++) {
        try {
          final remote = await _syncOnce(state, configuration, channel, provider);
          final snapshot = remote == null ? null : provider.snapshot(remote);
          if (snapshot == null) {
            snapshots.remove(channel);
          } else {
            snapshots[channel] = (key: key, data: snapshot);
          }
          return (error: null, unavailable: false);
        } on SyncConflictException {
          if (attempt >= 2) rethrow;
          provider.cached = null;
        }
      }
    } on _SyncConfigurationChanged {
      rethrow;
    } catch (error) {
      _checkConfiguration(state, configuration);
      snapshots.remove(channel);
      return (error: error.toString(), unavailable: false);
    }
  }

  static Future<String?> _syncOnce(AppState state, String configuration, SyncChannel channel,
      SyncStorageProvider provider) async {
    var remoteJson = await provider.downloadDataJson();
    _checkConfiguration(state, configuration);
    await refreshLocalState(state);
    _checkConfiguration(state, configuration);
    if (remoteJson == null && channel == SyncChannel.knowledge && !_hasKnowledge(state)) return null;
    var needUpload = remoteJson == null;
    final alreadyCurrent = remoteJson != null && provider.notModified &&
        jsonEncode(SyncJson.document(state, channel: channel)) == remoteJson;
    if (remoteJson != null && !alreadyCurrent) {
      final remote = SyncJson.parse(remoteJson, channel: channel);
      final merged = DataMergeEngine.merge(state, remote, channel: channel);
      if (merged.hasChangesToLocal) {
        SyncJson.apply(state, merged.mergedState);
        _tracker(state).capture(state);
        await saveLocalState(state);
      }
      final remoteKeys = (jsonDecode(remoteJson) as Map).keys;
      needUpload = merged.hasChangesToRemote ||
          remoteKeys.any((key) => !{'schemaVersion', 'papers', 'syncTombstones'}.contains(key));
    }
    if (needUpload) {
      await saveLocalState(state);
      _checkConfiguration(state, configuration);
      remoteJson = jsonEncode(SyncJson.document(state, channel: channel));
      if (!await provider.uploadDataJson(remoteJson)) {
        throw const HttpException('云端拒绝写入，本地更改已保留，等待下次同步。');
      }
    }
    _checkConfiguration(state, configuration);
    return remoteJson;
  }
}

class _SyncConfigurationChanged implements Exception {
  const _SyncConfigurationChanged();
}
