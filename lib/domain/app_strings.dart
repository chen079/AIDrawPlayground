import 'dart:ui' as ui;
import 'package:flutter/material.dart';

/// 中英双语适配（支持 跟随系统 / 简体中文 / English）
class AppStrings {
  final bool isEn;

  const AppStrings(this.isEn);

  bool get isEnglish => isEn;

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

  // 主导航与通用动作
  String get gallery => isEn ? 'Gallery' : '画廊';
  String get agent => 'Agent';
  String get settings => isEn ? 'Settings' : '设置';
  String get save => isEn ? 'Save' : '保存';
  String get cancel => isEn ? 'Cancel' : '取消';
  String get delete => isEn ? 'Delete' : '删除';
  String get confirm => isEn ? 'Confirm' : '确认';
  String get close => isEn ? 'Close' : '关闭';
  String get search => isEn ? 'Search' : '搜索';
  String get closeSearch => isEn ? 'Close Search' : '关闭搜索';
  String get searchHint =>
      isEn ? 'Search prompts, models or profiles…' : '搜索提示词、模型或配置…';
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
  String get copy => isEn ? 'Copy' : '复制';

  // 设置分组标题
  String get presetsImportTitle =>
      isEn ? 'One-Tap Preset Providers' : '一键导入预置服务商';
  String get androidKeepAliveSection =>
      isEn ? 'Android Keep-Alive & Notifications' : 'Android 原生后台保活与通知';
  String get myProfilesSection => isEn ? 'API Profiles' : '我的 API 配置';
  String get customProvidersSection =>
      isEn ? 'Custom HTTP Providers' : '自定义 HTTP 服务商（支持 modelOverrides）';
  String get imageHostTitle =>
      isEn ? 'Image Host Upload (Lsky Pro, etc.)' : '图床直链上传 (Lsky Pro 等)';
  String get cloudSync =>
      isEn ? 'Cloud Sync (S3 / WebDAV)' : '多设备云同步 (S3 / WebDAV)';
  String get preferencesSection =>
      isEn ? 'Preferences & Appearance' : '绘图偏好与外观';
  String get localDataSection =>
      isEn ? 'Local Storage & Data Management' : '本地存储与数据管理';
  String get aboutSection => isEn ? 'About & Credits' : '关于与致谢';
  String get checkUpdate => isEn ? 'Check for Updates' : '检查新版本';

  // 偏好项
  String get interfaceLanguage => isEn ? 'Language' : '界面语言';
  String get interfaceTheme => isEn ? 'Theme' : '界面主题';
  String get retryStrategy => isEn ? 'Retry Behavior' : '重试任务策略';
  String get refImageEditAction => isEn ? 'Reference Tap Action' : '参考图点击默认动作';
  String get clearAfterSubmit =>
      isEn ? 'Clear input after submit' : '提交后自动清空输入框';
  String get persistDraft =>
      isEn ? 'Restore draft on restart' : '重启应用保留未发送输入草稿';
  String get tempReuseProfile =>
      isEn ? 'Temporarily reuse task profile' : '仅临时复用任务 API 配置';
  String get alwaysShowRetry =>
      isEn ? 'Show retry on completed tasks' : '成功任务卡片也显示重试按钮';
  String get allowPromptRewrite =>
      isEn ? 'Allow prompt rewrite' : '允许模型改写提示词';
  String get geminiPromptHints =>
      isEn ? 'Add Gemini image prompt prefix' : 'Gemini 自动附加生图引导前缀';
  String get autoAddToCollection =>
      isEn ? 'Add new tasks to active folder' : '收藏夹页新建任务自动归类';
  String get batchPromptMode =>
      isEn ? 'Enable multi-prompt batch mode' : '启用多提示词批量提交';
  String get batchConcurrent =>
      isEn ? 'Run batch concurrently' : '批量任务并发执行';
  String get batchLimitConcurrency =>
      isEn ? 'Limit batch concurrency' : '限制批量最大并发数';
  String get autoCheckUpdate =>
      isEn ? 'Check updates on startup' : '启动时自动检查新版本';
  String get networkAutoRetry =>
      isEn ? 'Auto-retry on network error' : '网络错误自动重试';
  String get servicesGroup => isEn ? 'Models & Services' : '模型与服务';
  String get generalGroup => isEn ? 'General & Appearance' : '通用与后台';
  String get creationGroup => isEn ? 'Creation & Advanced' : '绘图与进阶';
  String get creationSettingsTitle =>
      isEn ? 'Creation, Input & Retry' : '绘图、输入与重试';
  String get tagAutocompleteTitle =>
      isEn ? 'Prompt Autocomplete (TagComplete)' : '提示词自动补全 (TagComplete)';
  String get agentSettingsTitle =>
      isEn ? 'Agent Collaboration' : 'Agent 对话创作';

  // 本地存储与清理
  String get localStorageUsage => isEn ? 'Storage Usage' : '本地存储占用';
  String get includeConfig => isEn ? 'Configurations' : '包含配置';
  String get includeTasks => isEn ? 'Tasks & Images' : '包含任务与图片';
  String get clearLocalData => isEn ? 'Clear Local Data' : '清空本机数据';
  String get settingsSaved => isEn ? 'Settings saved' : '设置已保存';
}
