import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'agent_controller.dart';
import 'reference_assets_controller.dart';
import 'services_provider.dart';
import 'tasks_controller.dart';

/// 根级生命周期同步刷新器：供局域网宿主后台同步完成后刷新全部 Riverpod Provider，
/// 彻底避免把 CloudSyncScreen 的短生命周期 Widget `ref` 泄漏到后台常驻 HTTP 服务中。
final syncProvidersRefreshProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    if (!ref.mounted) return;
    ref.read(imageHostServiceProvider).invalidateMemoryCache();
    await ref.read(imageStoreProvider).warmup();
    if (!ref.mounted) return;
    await ref.read(settingsProvider.notifier).load();
    if (!ref.mounted) return;
    await ref.read(tasksProvider.notifier).loadAndRecover();
    if (!ref.mounted) return;
    await ref.read(referenceAssetsProvider.notifier).load();
    if (!ref.mounted) return;
    await ref.read(agentProvider.notifier).load();
    if (!ref.mounted) return;
    await ref.read(tagAutocompleteServiceProvider).reloadUsageCounts();
  };
});
