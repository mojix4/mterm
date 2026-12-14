import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'background.dart';
import 'l10n.dart';
import 'library_sync.dart';
import 'screens/files_screen.dart';
import 'screens/hosts_screen.dart';
import 'screens/lock_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/snippets_screen.dart';
import 'store.dart';
import 'themes.dart';

final navKey = GlobalKey<NavigatorState>();

/// Shown under Settings > About > licenses: server tools (Docker, Cron,
/// Domains & SSL, History, the newer security checks) reuse command flows and
/// checks from ZentraDeck.
const zentraDeckLicense = '''MTerm's server tools (Docker, Cron, Domains & SSL, History and parts of the security check) are re-implemented in Dart from ideas, shell command flows and checks in ZentraDeck (https://github.com/CyberRhythm/ZentraDeck).

MIT License

Copyright (c) 2026 Amir Hamrang (CyberRhythm)

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.''';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() => Stream.value(const LicenseEntryWithLineBreaks(['ZentraDeck'], zentraDeckLicense)));
  LicenseRegistry.addLicense(() async* {
    for (final (pkg, f) in const [
      ('Fira Code font', 'FiraCode-OFL.txt'),
      ('Source Code Pro font', 'SourceCodePro-OFL.md'),
      ('Ubuntu Mono font', 'UbuntuMono-UFL.txt'),
    ]) {
      try {
        yield LicenseEntryWithLineBreaks([pkg], await rootBundle.loadString('assets/fonts/licenses/$f'));
      } catch (_) {}
    }
  });
  await Store.i.init();
  LibrarySync.i.load();
  Background.i.start();
  runApp(const MTermApp());
}

ThemeMode themeModeOf(String v) => switch (v) {
      'dark' => ThemeMode.dark,
      'light' => ThemeMode.light,
      _ => ThemeMode.system,
    };

/// Rebuilds on every settings change (theme, language) and on device locale
/// changes, so both switch live without a restart.
class MTermApp extends StatefulWidget {
  const MTermApp({super.key});
  @override
  State<MTermApp> createState() => _MTermAppState();
}

class _MTermAppState extends State<MTermApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // weekly Ready-commands update (no-op when checked in the last 7 days)
    WidgetsBinding.instance.addPostFrameCallback((_) => LibrarySync.i.maybeCheck());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) LibrarySync.i.maybeCheck();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (Store.i.settings.language == 'system') setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Store.i,
      builder: (context, _) {
        final st = Store.i.settings;
        final lang = resolveLanguage(st.language, WidgetsBinding.instance.platformDispatcher.locales);
        final rtlFont = rtlLanguages.contains(lang);
        return MaterialApp(
          title: 'MTerm',
          debugShowCheckedModeBanner: false,
          navigatorKey: navKey,
          theme: appTheme(mode: Brightness.light, rtlFont: rtlFont),
          darkTheme: appTheme(mode: Brightness.dark, rtlFont: rtlFont),
          themeMode: themeModeOf(st.appTheme),
          locale: Locale(lang),
          supportedLocales: [for (final c in languageCodes) Locale(c)],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          builder: (context, child) {
            // Status/navigation bar icons follow the active light/dark mode.
            final light = Theme.of(context).brightness == Brightness.light;
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: (light ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light).copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: context.pal.surface,
                systemNavigationBarIconBrightness: light ? Brightness.dark : Brightness.light,
              ),
              child: LockGate(child: child ?? const SizedBox()),
            );
          },
          home: const HomeShell(),
        );
      },
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int tab = 0;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      body: IndexedStack(index: tab, children: const [HostsScreen(), FilesScreen(), SnippetsScreen(), SettingsScreen()]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: [
          NavigationDestination(
              icon: const Icon(Icons.dns_outlined), selectedIcon: const Icon(Icons.dns), label: s['navHosts']),
          NavigationDestination(
              icon: const Icon(Icons.folder_outlined), selectedIcon: const Icon(Icons.folder), label: s['navFiles']),
          NavigationDestination(
              icon: const Icon(Icons.bolt_outlined), selectedIcon: const Icon(Icons.bolt), label: s['navSnippets']),
          NavigationDestination(
              icon: const Icon(Icons.settings_outlined),
              selectedIcon: const Icon(Icons.settings),
              label: s['navSettings']),
        ],
      ),
    );
  }
}
