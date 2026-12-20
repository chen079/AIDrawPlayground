import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state/services_provider.dart';
import 'ui/screens/home_screen.dart';
import 'ui/theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 调优图片内存缓存：配合缩略图按需降采样解码（memCacheWidth），可常驻数百张高清小图，快速滑动零掉帧
  final imgCache = PaintingBinding.instance.imageCache;
  imgCache.maximumSize = 500;
  imgCache.maximumSizeBytes = 180 << 20; // 180 MB
  runApp(const ProviderScope(child: AiDrawPlaygroundApp()));
}

class AiDrawPlaygroundApp extends ConsumerWidget {
  const AiDrawPlaygroundApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final Locale? locale = switch (settings.language) {
      'zh' => const Locale('zh', 'CN'),
      'en' => const Locale('en', 'US'),
      _ => null,
    };
    return MaterialApp(
      title: 'AI Draw Playground',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: settings.themeMode,
      locale: locale,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      home: const HomeScreen(),
    );
  }
}
