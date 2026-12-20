import 'package:dio/dio.dart';

class AppReleaseInfo {
  final String version;
  final String tagName;
  final String releaseNotes;
  final String htmlUrl;
  final String? apkDownloadUrl;

  const AppReleaseInfo({
    required this.version,
    required this.tagName,
    required this.releaseNotes,
    required this.htmlUrl,
    this.apkDownloadUrl,
  });
}

/// 应用内 GitHub Releases 新版本检查服务
class AppUpdateService {
  static const String currentVersion = '1.4.0';
  static const String repoOwner = 'chen079';
  static const String repoName = 'AIDrawPlayground';

  /// 语义化版本号比较：remote > current 时返回 true
  static bool isNewerVersion(String remote, String current) {
    List<int> parse(String v) {
      final clean = v.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first.split('-').first;
      return clean
          .split('.')
          .map((e) => int.tryParse(e) ?? 0)
          .toList();
    }

    final r = parse(remote);
    final c = parse(current);
    final len = r.length > c.length ? r.length : c.length;
    for (var i = 0; i < len; i++) {
      final rv = i < r.length ? r[i] : 0;
      final cv = i < c.length ? c[i] : 0;
      if (rv != cv) return rv > cv;
    }
    return false;
  }

  Future<AppReleaseInfo?> checkForUpdate({String current = currentVersion}) async {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 15),
        validateStatus: (_) => true,
      ),
    );
    final resp = await dio.get(
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest',
      options: Options(
        headers: const {'Accept': 'application/vnd.github+json'},
      ),
    );
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300 || resp.data is! Map) {
      return null;
    }
    final data = Map<String, dynamic>.from(resp.data as Map);
    final tag = (data['tag_name'] as String? ?? '').trim();
    if (tag.isEmpty || !isNewerVersion(tag, current)) {
      return null;
    }

    String? apkUrl;
    final assets = data['assets'];
    if (assets is List) {
      for (final a in assets) {
        if (a is Map) {
          final name = (a['name'] as String? ?? '').toLowerCase();
          final dl = a['browser_download_url'] as String?;
          if (name.endsWith('.apk') && dl != null && dl.isNotEmpty) {
            apkUrl = dl;
            break;
          }
        }
      }
    }

    return AppReleaseInfo(
      version: tag.replaceFirst(RegExp(r'^[vV]'), ''),
      tagName: tag,
      releaseNotes: (data['body'] as String? ?? '').trim(),
      htmlUrl: (data['html_url'] as String? ??
              'https://github.com/$repoOwner/$repoName/releases/tag/$tag')
          .trim(),
      apkDownloadUrl: apkUrl,
    );
  }
}
