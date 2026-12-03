import 'package:flutter/material.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'api_repository.dart';
import 'app.dart';
import 'prefs.dart';

/// Item 6 - Itens 2 a 5 + correções dos testes funcionais e de usabilidade (versão final).
/// Endereço da API: flutter run --dart-define=API_URL=http://localhost:8086
const apiUrl = String.fromEnvironment('API_URL', defaultValue: 'http://localhost:8086');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  usePathUrlStrategy();
  final prefs = await Prefs.load();
  final repo = ApiRepository(apiUrl, actorName: () => prefs.actorName);
  runApp(TaskStreamApp(AppState(repo, prefs, const Features(sharing: true, presentation: true, realtime: true, integrations: true))));
}
