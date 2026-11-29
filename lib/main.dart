import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api/lk_client.dart';
import 'api/store.dart';
import 'pages/home_page.dart';
import 'pages/login_page.dart';
import 'services/app_motion.dart';
import 'services/app_theme.dart';
import 'services/reader_volume_keys.dart';
import 'services/reader_audio_bootstrap.dart';
import 'widgets/common.dart';

final _rootScaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

void _showSessionExpiredNotice() {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final messenger = _rootScaffoldMessengerKey.currentState;
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        buildLkSnackBar(
          messenger.context,
          '登录状态已失效，已自动退出，请重新登录',
          tone: LkNoticeTone.error,
          duration: const Duration(seconds: 4),
        ),
        snackBarAnimationStyle: AppMotion.style(messenger.context),
      );
  });
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LKStore.load();
  LKClient.sessionExpiredHandler = LKStore.clear;
  LKClient.sessionExpiredRev.addListener(_showSessionExpiredNotice);
  PaintingBinding.instance.imageCache.maximumSizeBytes = 128 * 1024 * 1024;
  runApp(const LKApp());
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(ensureReaderAudioHandler().then<void>((_) {},
        onError: (Object _, StackTrace __) {
      debugPrint('Yomiru: media service unavailable; audio can be retried.');
    }));
    unawaited(LKClient.shared.warmErrorCodeHints());
    unawaited(LKClient.shared.trimResponseCache());
  });
}

class LKApp extends StatelessWidget {
  const LKApp({super.key});

  ThemeData _buildTheme(Brightness brightness) {
    final seedVal = LKStore.themeSeedColor.value;
    final seedColor = seedVal != null ? Color(seedVal) : null;
    return AppTheme.build(
      brightness,
      seedColor: seedColor,
      pureBlack: LKStore.pureBlackDark.value,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        LKStore.themeMode,
        LKStore.pureBlackDark,
        LKStore.themeSeedColor,
        LKStore.animationsEnabled
      ]),
      builder: (context, _) => MaterialApp(
        scaffoldMessengerKey: _rootScaffoldMessengerKey,
        title: 'Yomiru',
        debugShowCheckedModeBanner: false,
        navigatorObservers: [readerRouteObserver],
        themeAnimationDuration:
            AppMotion.disabled ? Duration.zero : kThemeAnimationDuration,
        theme: _buildTheme(Brightness.light),
        darkTheme: _buildTheme(Brightness.dark),
        themeMode: LKStore.themeMode.value,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              disableAnimations: AppMotion.disabled ||
                  MediaQuery.disableAnimationsOf(context)),
          child: _SystemUIBridge(child: child),
        ),
        home: const HomePage(),
        routes: {
          '/login': (_) => const LoginPage(),
        },
      ),
    );
  }
}

class _SystemUIBridge extends StatefulWidget {
  final Widget? child;
  const _SystemUIBridge({this.child});

  @override
  State<_SystemUIBridge> createState() => _SystemUIBridgeState();
}

class _SystemUIBridgeState extends State<_SystemUIBridge>
    with WidgetsBindingObserver {
  static const _phoneOrientations = <DeviceOrientation>[
    DeviceOrientation.portraitUp,
  ];
  static const _largeScreenOrientations = <DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];
  List<DeviceOrientation>? _appliedOrientations;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    LKStore.landscapeEnabled.addListener(_updateOrientations);
  }

  @override
  void didChangeMetrics() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateOrientations();
    });
  }

  void _updateOrientations() {
    final orientations = (LKStore.landscapeEnabled.value ||
            MediaQuery.sizeOf(context).shortestSide >= 600)
        ? _largeScreenOrientations
        : _phoneOrientations;
    if (identical(_appliedOrientations, orientations)) return;
    _appliedOrientations = orientations;
    SystemChrome.setPreferredOrientations(orientations);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    LKStore.landscapeEnabled.removeListener(_updateOrientations);
    SystemChrome.setPreferredOrientations(_phoneOrientations);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateOrientations();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor = Theme.of(context).colorScheme.surface;
    SystemChrome.setSystemUIOverlayStyle(isDark
        ? SystemUiOverlayStyle(
            statusBarColor: surfaceColor,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarColor: surfaceColor,
            systemNavigationBarIconBrightness: Brightness.light,
          )
        : SystemUiOverlayStyle(
            statusBarColor: surfaceColor,
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
            systemNavigationBarColor: surfaceColor,
            systemNavigationBarIconBrightness: Brightness.dark,
          ));
  }

  @override
  Widget build(BuildContext context) => widget.child ?? const SizedBox.shrink();
}
