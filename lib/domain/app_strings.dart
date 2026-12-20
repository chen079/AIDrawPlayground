import 'dart:ui' as ui;
import 'package:flutter/material.dart';

/// 轻量级中英双语适配（支持 跟随系统 / 简体中文 / English）
class AppStrings {
  final bool isEn;

  const AppStrings(this.isEn);

  static bool resolveIsEnglish(BuildContext context, String languageSetting) {
    if (languageSetting == 'en') return true;
    if (languageSetting == 'zh') return false;
    final locale = Localizations.maybeLocaleOf(context) ??
        ui.PlatformDispatcher.instance.locale;
    return !locale.languageCode.toLowerCase().startsWith('zh');
  }

  static AppStrings of(BuildContext context, String languageSetting) {
    return AppStrings(resolveIsEnglish(context, languageSetting));
  }

  String get gallery => isEn ? 'Gallery' : '画廊';
  String get agent => 'Agent';
  String get settings => isEn ? 'Settings' : '设置';
  String get save => isEn ? 'Save' : '保存';
  String get cancel => isEn ? 'Cancel' : '取消';
  String get delete => isEn ? 'Delete' : '删除';
  String get search => isEn ? 'Search' : '搜索';
  String get closeSearch => isEn ? 'Close Search' : '关闭搜索';
  String get searchHint => isEn ? 'Search prompts, models or profiles…' : '搜索提示词、模型或配置…';
  String get all => isEn ? 'All' : '全部';
  String get running => isEn ? 'Running' : '进行中';
  String get favorites => isEn ? 'Favorites' : '收藏';
  String get failed => isEn ? 'Failed' : '失败';
  String get collection => isEn ? 'Folder' : '收藏夹';
  String get unsaved => isEn ? 'Unsaved' : '未保存';
  String get exportBackup => isEn ? 'Export' : '导出备份';
  String get importBackup => isEn ? 'Import' : '导入备份';
  String get generate => isEn ? 'Generate' : '生成';
  String get edit => isEn ? 'Edit' : '编辑';
  String get cloudSync => isEn ? 'Cloud Sync (S3 / WebDAV)' : '多设备云同步 (S3 / WebDAV)';
  String get checkUpdate => isEn ? 'Check for Updates' : '检查新版本';
}
