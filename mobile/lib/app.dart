import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'prefs.dart';
import 'repository.dart';
import 'theme.dart';
import 'ui/about_page.dart';
import 'ui/board_page.dart';
import 'ui/faq_page.dart';
import 'ui/landing_page.dart';
import 'ui/not_found_page.dart';

/// Recursos habilitados por item do cronograma.
class Features {
  final bool sharing; // link somente leitura / Client View
  final bool presentation; // Modo Apresentação
  final bool realtime; // WebSocket
  final bool integrations; // Item 5: importação do Trello, CLI e GitHub
  const Features({this.sharing = false, this.presentation = false, this.realtime = false, this.integrations = false});
}

class AppState extends ChangeNotifier {
  final BoardRepository repo;
  final Prefs prefs;
  final Features features;
  final String publicBase;
  ThemeMode mode;

  AppState(this.repo, this.prefs, this.features, {String? publicBase})
      : publicBase = publicBase ?? (kIsWeb ? Uri.base.origin : 'https://taskstream.com'),
        mode = prefs.dark ? ThemeMode.dark : ThemeMode.light;

  void toggleTheme() {
    mode = mode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    prefs.setDark(mode == ThemeMode.dark);
    notifyListeners();
  }

  String linkFor(String token) => '$publicBase/$token';
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);
  static AppState of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}

class TaskStreamApp extends StatelessWidget {
  final AppState state;
  const TaskStreamApp(this.state, {super.key});

  static final _tokenRx = RegExp(r'^/([A-Za-z0-9]{22})$');

  Route<dynamic> _route(RouteSettings s) {
    final name = s.name ?? '/';
    final m = _tokenRx.firstMatch(name);
    final Widget page = name == '/'
        ? const LandingPage()
        : name == '/faq'
            ? const FaqPage()
            : name == '/quem-somos'
                ? const AboutPage()
                : m != null
                    ? BoardPage(key: ValueKey(m.group(1)), token: m.group(1)!)
                    : const NotFoundPage();
    return PageRouteBuilder(settings: s, pageBuilder: (_, __, ___) => page, transitionDuration: Duration.zero, reverseTransitionDuration: Duration.zero);
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: ListenableBuilder(
        listenable: state,
        builder: (_, __) => MaterialApp(
          title: 'TaskStream',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: state.mode,
          onGenerateRoute: _route,
          onUnknownRoute: (s) => MaterialPageRoute(builder: (_) => const NotFoundPage()),
        ),
      ),
    );
  }
}
