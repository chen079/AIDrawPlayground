import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/cloud_sync_config.dart';
import 'cloud_sync_service.dart';

class LanPeerInfo {
  final String hostName;
  final String platform;
  final int taskCount;
  final int libraryCount;
  final int assetCount;

  const LanPeerInfo({
    required this.hostName,
    required this.platform,
    required this.taskCount,
    required this.libraryCount,
    required this.assetCount,
  });
}

class LanPairingEndpoint {
  final String host;
  final int port;
  final String pin;

  const LanPairingEndpoint({
    required this.host,
    required this.port,
    required this.pin,
  });
}

/// 局域网高速双向同步服务（纯 Dart HttpServer + 复用 CloudSyncService 增量合并引擎）：
/// - 零公网流量、零第三方云盘依赖；
/// - 一端开启服务生成 6 位配对码与连接口令，另一端输入/粘贴即可走本地 Wi-Fi 高速双向合并画廊与资产库。
class LanSyncService {
  static const int defaultPort = 47921;
  static const String pairingScheme = 'aidraw-lan://';

  final CloudSyncService cloudSyncService;

  HttpServer? _server;
  String? _pin;
  CloudSyncConfig _serverOptions = const CloudSyncConfig();
  Map<String, String> _lastSyncIdToSourceId = const {};
  Set<String> _lastAvailableImages = const {};
  void Function(CloudSyncSummary summary)? _onHostSynced;
  void Function(String message)? _onHostLog;

  LanSyncService({required this.cloudSyncService});

  bool get isServerRunning => _server != null;
  int? get listeningPort => _server?.port;
  String? get activePin => _pin;

  static String encodePairingCode({
    required String host,
    required int port,
    required String pin,
  }) {
    return '$pairingScheme$host:$port?pin=$pin';
  }

  /// 解析用户粘贴的局域网配对串，例如 `aidraw-lan://192.168.1.8:47921?pin=123456`
  static LanPairingEndpoint? parsePairingCode(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      final normalized = trimmed.contains('://') ? trimmed : '$pairingScheme$trimmed';
      final uri = Uri.parse(normalized);
      if (uri.host.isEmpty) return null;
      final port = uri.hasPort ? uri.port : defaultPort;
      final pin = (uri.queryParameters['pin'] ?? '').trim();
      return LanPairingEndpoint(host: uri.host, port: port, pin: pin);
    } catch (_) {
      return null;
    }
  }

  /// 枚举本机可用的局域网 IPv4 地址（优先 192.168.* / 10.* / 172.16-31.*）
  static Future<List<String>> listLocalLanIps() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final ips = <String>[];
      for (final iface in interfaces) {
        final nameLower = iface.name.toLowerCase();
        // 过滤明显虚拟/容器网卡名，但保留常见 WLAN / Ethernet / en / eth / wlan
        if (nameLower.contains('vethernet') ||
            nameLower.contains('wsl') ||
            nameLower.contains('docker') ||
            nameLower.contains('vmware')) {
          continue;
        }
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('127.') || ip.startsWith('169.254.')) continue;
          if (!ips.contains(ip)) ips.add(ip);
        }
      }
      ips.sort((a, b) => _ipPriority(a).compareTo(_ipPriority(b)));
      return ips;
    } catch (_) {
      return const [];
    }
  }

  static int _ipPriority(String ip) {
    if (ip.startsWith('192.168.')) return 0;
    if (ip.startsWith('10.')) return 1;
    if (ip.startsWith('172.')) return 2;
    return 3;
  }

  static String _generatePin() {
    final rng = Random.secure();
    return (100000 + rng.nextInt(900000)).toString();
  }

  /// 更新运行中主机端的同步范围选项（画廊 / 资产库 / 配置）
  void updateServerOptions(CloudSyncConfig options) {
    _serverOptions = options;
  }

  /// 启动局域网同步主机服务
  Future<({int port, String pin, List<String> ips})> startServer({
    int preferredPort = defaultPort,
    required CloudSyncConfig syncOptions,
    void Function(CloudSyncSummary summary)? onHostSynced,
    void Function(String message)? onHostLog,
  }) async {
    await stopServer();
    _serverOptions = syncOptions;
    _onHostSynced = onHostSynced;
    _onHostLog = onHostLog;

    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.anyIPv4, preferredPort);
    } catch (_) {
      server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    _server = server;
    _pin = _generatePin();

    server.listen(_handleRequest);
    final ips = await listLocalLanIps();
    _onHostLog?.call('局域网同步服务已启动，端口 ${server.port}');
    return (port: server.port, pin: _pin!, ips: ips);
  }

  Future<void> stopServer() async {
    final s = _server;
    _server = null;
    _pin = null;
    _lastSyncIdToSourceId = const {};
    _lastAvailableImages = const {};
    if (s != null) {
      try {
        await s.close(force: true);
      } catch (_) {}
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      final pinHeader = (req.headers.value('x-sync-pin') ?? '').trim();
      if (_pin == null || pinHeader != _pin) {
        req.response.statusCode = HttpStatus.unauthorized;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'error': '配对码错误或服务已重启'}));
        await req.response.close();
        return;
      }

      final path = req.uri.path;
      final method = req.method.toUpperCase();

      if (method == 'GET' && path == '/ping') {
        final tasks = await cloudSyncService.db.loadTasks();
        final snap = await cloudSyncService.exportLocalSyncSnapshot(
          includeSettings: false,
        );
        final libs = (snap.manifest['assetLibraries'] as List?)?.length ?? 0;
        final assets = (snap.manifest['assetItems'] as List?)?.length ?? 0;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({
            'ok': true,
            'hostName': Platform.localHostname,
            'platform': Platform.operatingSystem,
            'taskCount': tasks.length,
            'libraryCount': libs,
            'assetCount': assets,
          }),
        );
        await req.response.close();
        return;
      }

      if (method == 'GET' && path == '/manifest') {
        _onHostLog?.call('对端正在拉取本机画廊与资产库索引…');
        final snap = await cloudSyncService.exportLocalSyncSnapshot(
          includeSettings: _serverOptions.syncConfigs,
        );
        _lastSyncIdToSourceId = snap.syncIdToSourceId;
        _lastAvailableImages = snap.availableImageIds;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.add(utf8.encode(jsonEncode(snap.manifest)));
        await req.response.close();
        return;
      }

      if (method == 'GET' && path == '/images') {
        if (_lastAvailableImages.isEmpty) {
          final snap = await cloudSyncService.exportLocalSyncSnapshot(
            includeSettings: false,
          );
          _lastSyncIdToSourceId = snap.syncIdToSourceId;
          _lastAvailableImages = snap.availableImageIds;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'images': _lastAvailableImages.toList()}));
        await req.response.close();
        return;
      }

      if (path.startsWith('/images/')) {
        final rawId = Uri.decodeComponent(path.substring('/images/'.length));
        if (rawId.isEmpty || rawId.contains('/') || rawId.contains('\\')) {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }

        if (method == 'GET') {
          var sourceId = _lastSyncIdToSourceId[rawId] ?? rawId;
          var bytes = await cloudSyncService.imageStore.readBytes(sourceId);
          if (bytes == null || bytes.isEmpty) {
            // 若主机端在服务运行期间新增了本地图片或直连文件，刷新一次快照再查找
            final snap = await cloudSyncService.exportLocalSyncSnapshot(
              includeSettings: false,
            );
            _lastSyncIdToSourceId = snap.syncIdToSourceId;
            _lastAvailableImages = snap.availableImageIds;
            sourceId = _lastSyncIdToSourceId[rawId] ?? rawId;
            bytes = await cloudSyncService.imageStore.readBytes(sourceId);
          }
          if (bytes == null || bytes.isEmpty) {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.binary;
          req.response.headers.contentLength = bytes.length;
          req.response.add(bytes);
          await req.response.close();
          return;
        }

        if (method == 'PUT') {
          final builder = BytesBuilder(copy: false);
          await for (final chunk in req) {
            builder.add(chunk);
          }
          final bytes = builder.takeBytes();
          await cloudSyncService.imageStore.saveRawWithId(rawId, bytes);
          _lastSyncIdToSourceId = {..._lastSyncIdToSourceId, rawId: rawId};
          _lastAvailableImages = {..._lastAvailableImages, rawId};
          req.response.statusCode = HttpStatus.ok;
          req.response.write('OK');
          await req.response.close();
          return;
        }
      }

      if (method == 'PUT' && path == '/manifest') {
        _onHostLog?.call('正在合并对端推送的增量数据到本机…');
        final builder = BytesBuilder(copy: false);
        await for (final chunk in req) {
          builder.add(chunk);
        }
        final decoded = jsonDecode(utf8.decode(builder.takeBytes()));
        if (decoded is! Map) {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }
        final modeHeader = (req.headers.value('x-sync-asset-mode') ?? '').trim();
        final effectiveOptions = modeHeader.isNotEmpty
            ? _serverOptions.copyWith(
                assetSyncMode: AssetSyncMode.fromString(modeHeader),
              )
            : _serverOptions;
        final summary = await cloudSyncService.applyIncomingMergedManifest(
          Map<String, dynamic>.from(decoded),
          options: effectiveOptions,
        );
        _onHostLog?.call(
          '双向同步完成：画廊 ${summary.mergedTasks} 任务 · 资产库 ${summary.mergedAssetLibraries} 库',
        );
        _onHostSynced?.call(summary);
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'ok': true}));
        await req.response.close();
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    } catch (e) {
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        req.response.write('$e');
        await req.response.close();
      } catch (_) {}
    }
  }

  /// 客户端探测局域网主机并校验配对码
  Future<LanPeerInfo> pingHost({
    required String host,
    required int port,
    required String pin,
  }) async {
    final dio = _clientDio(host: host, port: port, pin: pin);
    final resp = await dio.get<Map<String, dynamic>>('/ping');
    if (resp.statusCode == 401) {
      throw Exception('配对码错误，请核对另一台设备上的 6 位配对码');
    }
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300 || resp.data == null) {
      throw Exception('无法连接局域网设备 (HTTP ${resp.statusCode})');
    }
    final d = resp.data!;
    return LanPeerInfo(
      hostName: '${d['hostName'] ?? host}',
      platform: '${d['platform'] ?? 'unknown'}',
      taskCount: (d['taskCount'] as num?)?.toInt() ?? 0,
      libraryCount: (d['libraryCount'] as num?)?.toInt() ?? 0,
      assetCount: (d['assetCount'] as num?)?.toInt() ?? 0,
    );
  }

  /// 客户端发起局域网双向增量同步（复用与云同步完全一致的合并引擎，同步后双端数据完全一致）
  Future<CloudSyncSummary> syncWithHost({
    required String host,
    required int port,
    required String pin,
    required CloudSyncConfig config,
    void Function(CloudSyncProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    onProgress?.call(const CloudSyncProgress('正在握手并校验局域网配对码…'));
    await pingHost(host: host, port: port, pin: pin);

    final dio = _clientDio(
      host: host,
      port: port,
      pin: pin,
      extraHeaders: {'x-sync-asset-mode': config.assetSyncMode.name},
    );
    final transport = _LanRemoteTransport(dio: dio);
    return cloudSyncService.syncWithTransport(
      transport,
      config.copyWith(concurrency: config.concurrency < 6 ? 6 : config.concurrency),
      onProgress: onProgress,
      cancelToken: cancelToken,
      updateLastSyncAt: false,
    );
  }

  Dio _clientDio({
    required String host,
    required int port,
    required String pin,
    Map<String, String> extraHeaders = const {},
  }) {
    final cleanHost = host.trim();
    return Dio(
      BaseOptions(
        baseUrl: 'http://$cleanHost:$port',
        connectTimeout: const Duration(seconds: 10),
        sendTimeout: const Duration(seconds: 180),
        receiveTimeout: const Duration(seconds: 180),
        headers: {
          'x-sync-pin': pin.trim(),
          ...extraHeaders,
        },
        validateStatus: (_) => true,
      ),
    );
  }
}

class _LanRemoteTransport implements SyncRemoteTransport {
  final Dio dio;

  _LanRemoteTransport({required this.dio});

  @override
  Future<void> ensureBaseDir() async {}

  String _endpointFor(String relativeKey) {
    if (relativeKey == 'manifest.json') return '/manifest';
    if (relativeKey.startsWith('images/')) {
      final id = relativeKey.substring('images/'.length);
      return '/images/${Uri.encodeComponent(id)}';
    }
    return '/$relativeKey';
  }

  @override
  Future<Uint8List?> getBytes(String relativeKey, {CancelToken? cancelToken}) async {
    final resp = await dio.get<List<int>>(
      _endpointFor(relativeKey),
      cancelToken: cancelToken,
      options: Options(responseType: ResponseType.bytes),
    );
    if (resp.statusCode == 404) return null;
    if (resp.statusCode == 401) {
      throw Exception('局域网配对码失效或错误');
    }
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('局域网读取失败 (HTTP ${resp.statusCode})');
    }
    return Uint8List.fromList(resp.data ?? const []);
  }

  @override
  Future<void> putBytes(
    String relativeKey,
    Uint8List bytes, {
    required String contentType,
    CancelToken? cancelToken,
  }) async {
    final resp = await dio.put(
      _endpointFor(relativeKey),
      data: Stream.fromIterable([bytes]),
      cancelToken: cancelToken,
      options: Options(
        headers: {
          'Content-Type': contentType,
          'Content-Length': '${bytes.length}',
        },
      ),
    );
    if (resp.statusCode == 401) {
      throw Exception('局域网配对码失效或错误');
    }
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw Exception('局域网写入失败 (HTTP ${resp.statusCode})');
    }
  }

  @override
  Future<void> deleteObject(String relativeKey) async {}

  @override
  Future<Set<String>> listImageNames({CancelToken? cancelToken}) async {
    final resp = await dio.get<Map<String, dynamic>>(
      '/images',
      cancelToken: cancelToken,
    );
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300 || resp.data == null) {
      return {};
    }
    final list = resp.data!['images'];
    if (list is List) {
      return list.map((e) => '$e').where((e) => e.isNotEmpty).toSet();
    }
    return {};
  }
}
