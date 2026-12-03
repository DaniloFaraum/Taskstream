// Item 6 - testes de usabilidade automatizados: medem o número de interações das tarefas principais
// contra as metas do RNF01 (Entrega 1): "abrir um quadro recente leva um toque; criar card leva dois".
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskstream_app/app.dart';
import 'package:taskstream_app/mock_repository.dart';
import 'package:taskstream_app/models.dart';
import 'package:taskstream_app/prefs.dart';

/// Conta toques e digitações de uma tarefa.
class Steps {
  final WidgetTester t;
  int taps = 0;
  int typing = 0;
  Steps(this.t);
  Future<void> tap(Finder f) async {
    taps++;
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> type(Finder f, String text) async {
    typing++;
    await t.enterText(f, text);
    await t.pump();
  }
}

Future<void> boot(WidgetTester t, {Map<String, Object> prefs = const {}, double width = 412}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final state = AppState(MockRepository(), await Prefs.load(), const Features(sharing: true, presentation: true, realtime: true, integrations: true), publicBase: 'https://taskstream.com');
  t.view.physicalSize = Size(width, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(TaskStreamApp(state));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    final l = FontLoader('Poppins');
    for (final f in ['Regular', 'Medium', 'SemiBold']) {
      l.addFont(rootBundle.load('assets/fonts/Poppins-$f.ttf'));
    }
    await l.load();
  });

  testWidgets('RNF01: abrir um quadro recente = 1 toque', (t) async {
    await boot(t, prefs: {'recents': '[{"t":"${MockRepository.demoToken}","n":"Quadro 1 - Teste","v":false}]'});
    final s = Steps(t);
    await s.tap(find.text('Quadro 1 - Teste'));
    expect(find.textContaining('Kanban Online:'), findsOneWidget);
    expect(s.taps, 1);
  });

  testWidgets('RNF01: criar card = 2 toques (+ digitar o título)', (t) async {
    await boot(t);
    await t.enterText(find.byKey(const Key('open-link')), MockRepository.demoToken);
    await t.tap(find.text('Abrir'));
    await t.pumpAndSettle();
    final s = Steps(t);
    await s.tap(find.text('Nova Task'));
    await s.type(find.byKey(const Key('task-title')), 'Enviar orçamento');
    await s.tap(find.text('Confirmar'));
    expect(find.text('Enviar orçamento'), findsOneWidget);
    expect((s.taps, s.typing), (2, 1));
  });

  testWidgets('criar quadro e chegar ao board = 3 toques (inclui guardar o token)', (t) async {
    await boot(t);
    final s = Steps(t);
    await s.type(find.byKey(const Key('create-title')), 'Loja da Ana');
    await s.tap(find.text('Criar'));
    await s.tap(find.text('Copiar os dois'));
    await s.tap(find.byKey(const Key('created-continue')));
    expect(find.textContaining('Kanban Online:'), findsOneWidget);
    expect((s.taps, s.typing), (3, 1));
  });

  testWidgets('mover card sem arrastar (celular): 4 toques pelo campo Progress', (t) async {
    await boot(t);
    await t.enterText(find.byKey(const Key('open-link')), MockRepository.demoToken);
    await t.tap(find.text('Abrir'));
    await t.pumpAndSettle();
    final s = Steps(t);
    await s.tap(find.byKey(const Key('card-Definir paleta de cores')));
    await s.tap(find.byKey(const Key('task-progress')));
    await s.tap(find.text('Done').last);
    await s.tap(find.text('Confirmar'));
    expect(s.taps, 4);
    // o card agora está em Done
    final tile = find.byKey(const Key('card-Definir paleta de cores'));
    expect(find.descendant(of: tile, matching: find.text('Done')), findsOneWidget);
  });

  testWidgets('gerar link somente leitura para o cliente = 3 toques', (t) async {
    await boot(t, width: 1280, prefs: {'admin_${MockRepository.demoToken}': MockRepository.demoAdmin});
    await t.enterText(find.byKey(const Key('open-link')), MockRepository.demoToken);
    await t.tap(find.text('Abrir'));
    await t.pumpAndSettle();
    final s = Steps(t);
    await s.tap(find.byTooltip('Compartilhar'));
    await s.type(find.byKey(const Key('link-label')), 'Cliente');
    await s.tap(find.text('Gerar link somente leitura'));
    await s.tap(find.byTooltip('Copiar').last);
    expect(find.text('Novo link — exibido só agora'), findsOneWidget);
    expect(s.taps, 3);
  });

  testWidgets('erro de conexão oferece "Tentar novamente"', (t) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(_Offline(), await Prefs.load(), const Features(), publicBase: 'https://taskstream.com');
    await t.pumpWidget(TaskStreamApp(state));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('open-link')), MockRepository.demoToken);
    await t.tap(find.text('Abrir'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('load-error')), findsOneWidget);
    _Offline.online = true;
    await t.tap(find.byKey(const Key('retry')));
    await t.pumpAndSettle();
    expect(find.textContaining('Kanban Online:'), findsOneWidget);
    _Offline.online = false;
  });
}

class _Offline extends MockRepository {
  static bool online = false;
  @override
  Future<Session> openSession(String token) async {
    if (!online) throw StateError('sem rede');
    return super.openSession(token);
  }
}
