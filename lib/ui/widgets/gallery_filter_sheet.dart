import 'package:flutter/material.dart';

import '../../models/task_models.dart';
import '../../state/tasks_controller.dart';

/// 多维画廊筛选底部弹窗：支持画幅方向、文生图/图生图、时间范围、模型与服务商组合筛选
class GalleryFilterSheet extends StatefulWidget {
  final GalleryFilter initialFilter;
  final List<TaskRecord> allTasks;

  const GalleryFilterSheet({
    super.key,
    required this.initialFilter,
    required this.allTasks,
  });

  static Future<GalleryFilter?> show(
    BuildContext context, {
    required GalleryFilter current,
    required List<TaskRecord> allTasks,
  }) {
    return showModalBottomSheet<GalleryFilter>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => GalleryFilterSheet(
        initialFilter: current,
        allTasks: allTasks,
      ),
    );
  }

  @override
  State<GalleryFilterSheet> createState() => _GalleryFilterSheetState();
}

class _GalleryFilterSheetState extends State<GalleryFilterSheet> {
  late GalleryFilter _draft;

  @override
  void initState() {
    super.initState();
    _draft = widget.initialFilter;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final models = <String>{
      for (final t in widget.allTasks)
        if (t.apiModel != null && t.apiModel!.trim().isNotEmpty)
          t.apiModel!.trim(),
    }.toList()
      ..sort();
    final providers = <String>{
      for (final t in widget.allTasks)
        if (t.apiProvider != null && t.apiProvider!.trim().isNotEmpty)
          t.apiProvider!.trim(),
    }.toList()
      ..sort();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.45,
      maxChildSize: 0.9,
      builder: (_, sc) => Column(
        children: [
          Center(
            child: Container(
              width: 38,
              height: 4,
              margin: const EdgeInsets.only(top: 10, bottom: 8),
              decoration: BoxDecoration(
                color:
                    theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text(
                  '画廊多维筛选',
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _draft.isActive
                      ? () => setState(() => _draft = const GalleryFilter())
                      : null,
                  child: const Text('重置'),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              controller: sc,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              children: [
                _FilterSectionTitle('画幅方向'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final opt in const [
                      ('all', '全部'),
                      ('portrait', '竖屏'),
                      ('landscape', '横屏'),
                      ('square', '方形'),
                    ])
                      ChoiceChip(
                        label: Text(opt.$2),
                        selected: _draft.orientation == opt.$1,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(
                          () => _draft = _draft.copyWith(orientation: opt.$1),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),

                _FilterSectionTitle('参考图类型'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final opt in const [
                      ('all', '全部'),
                      ('text2img', '仅文生图'),
                      ('img2img', '含参考图'),
                    ])
                      ChoiceChip(
                        label: Text(opt.$2),
                        selected: _draft.referenceFilter == opt.$1,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(
                          () =>
                              _draft = _draft.copyWith(referenceFilter: opt.$1),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),

                _FilterSectionTitle('创建时间'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final opt in const [
                      ('all', '全部时间'),
                      ('today', '今天'),
                      ('7d', '近 7 天'),
                      ('30d', '近 30 天'),
                    ])
                      ChoiceChip(
                        label: Text(opt.$2),
                        selected: _draft.dateRange == opt.$1,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(
                          () => _draft = _draft.copyWith(dateRange: opt.$1),
                        ),
                      ),
                  ],
                ),

                if (models.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _FilterSectionTitle('按模型筛选'),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: const Text('全部模型'),
                        selected: _draft.model == null,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(
                          () => _draft = _draft.copyWith(clearModel: true),
                        ),
                      ),
                      for (final m in models)
                        ChoiceChip(
                          label: Text(m, style: const TextStyle(fontSize: 12)),
                          selected: _draft.model == m,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setState(
                            () => _draft = _draft.copyWith(model: m),
                          ),
                        ),
                    ],
                  ),
                ],

                if (providers.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _FilterSectionTitle('按服务商筛选'),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: const Text('全部服务商'),
                        selected: _draft.provider == null,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(
                          () => _draft = _draft.copyWith(clearProvider: true),
                        ),
                      ),
                      for (final p in providers)
                        ChoiceChip(
                          label: Text(p, style: const TextStyle(fontSize: 12)),
                          selected: _draft.provider == p,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setState(
                            () => _draft = _draft.copyWith(provider: p),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).pop(_draft),
                  child: Text(
                    _draft.isActive
                        ? '应用筛选 (${_draft.activeCount} 项)'
                        : '应用筛选（全部）',
                    maxLines: 1,
                    softWrap: false,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterSectionTitle extends StatelessWidget {
  final String text;

  const _FilterSectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
    );
  }
}
