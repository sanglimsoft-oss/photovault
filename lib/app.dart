import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sanglimsoft_design/sanglimsoft_design.dart';

import 'core/app_info.dart';
import 'core/tr.dart';
import 'data/session.dart';
import 'features/home/home_page.dart';
import 'features/lock/lock_page.dart';
import 'features/lock/setup_page.dart';

class App extends ConsumerStatefulWidget {
  const App({super.key, this.locale});

  /// Forces a language; the system language is used when null.
  final Locale? locale;

  @override
  ConsumerState<App> createState() => _AppState();
}

class _AppState extends ConsumerState<App> with WidgetsBindingObserver {
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      ref.read(sessionProvider.notifier).lock();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionProvider.select((s) => s.stage), (_, stage) {
      // Nothing from the open vault may stay on top of the lock screen.
      if (stage != Stage.open) {
        _navigator.currentState?.popUntil((route) => route.isFirst);
      }
    });
    return MaterialApp(
      builder: (context, child) => GestureDetector(
        // 빈 곳을 누르면 키보드를 닫는다.
        onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
        child: child,
      ),
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigator,
      onGenerateTitle: (c) => c.tr(AppInfo.nameEn, AppInfo.nameKo),
      locale: widget.locale,
      supportedLocales: const [Locale('en'), Locale('ko')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: sanglimTheme(Brightness.light),
      darkTheme: sanglimTheme(Brightness.dark),
      home: const _Gate(),
    );
  }
}

class _Gate extends ConsumerWidget {
  const _Gate();

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      switch (ref.watch(sessionProvider.select((s) => s.stage))) {
        Stage.loading => const Scaffold(
          body: Center(child: CircularProgressIndicator()),
        ),
        Stage.setup => const SetupPage(),
        Stage.locked => const LockPage(),
        Stage.open => const HomePage(),
        Stage.damaged => Scaffold(
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Text(
                  context.tr(
                    'The key to this vault cannot be read. Your encrypted '
                        'files have not been changed or removed. Do not '
                        'uninstall the app if you have no backup.',
                    '금고의 열쇠를 읽지 못했습니다. 암호화된 파일은 바꾸거나 지우지 '
                        '않았습니다. 백업이 없다면 앱을 삭제하지 마세요.',
                  ),
                ),
              ),
            ),
          ),
        ),
      };
}
