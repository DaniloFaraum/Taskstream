// Rodada de melhorias de UX (Item 6): prazo nos cards, contagem e área vazia nas colunas, busca com retorno,
// atalhos de teclado, arrastar com mouse + indicador de destino, layout de celular e "remover dos recentes".
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskstream_app/app.dart';
import 'package:taskstream_app/mock_repository.dart';
import 'package:taskstream_app/prefs.dart';
import 'package:taskstream_app/theme.dart';

Future<AppState> boot(WidgetTester t, {Size size = const Size(1400, 900), Map<String, Object> prefs = const {}, bool open = true}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final state = AppState(MockRepository(), await Prefs.load(), const Features(sharing: true, presentation: true), publicBase: 'https://taskstream.com');
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(TaskStreamApp(state));
  await t.pumpAndSettle();
  if (open) {
    await t.enterText(find.byKey(const Key('open-link')), MockRepository.demoToken);
    await t.tap(find.text('Abrir'));
    await t.pumpAndSettle();
  }
  return state;
}

Finder inCard(String title, Finder f) => find.descendant(of: find.byKey(Key('card-$title')), matching: f);

void main() {
  setUpAll(() async {
    final l = FontLoader('Poppins');
    for (final f in ['Regular', 'Medium', 'SemiBold']) {
      l.addFont(rootBundle.load('assets/fonts/Poppins-$f.ttf'));
    }
    await l.load();
  });
  setUp(() => clock = () => DateTime(2026, 11, 16, 10));
  tearDown(() => clock = DateTime.now);

  group('prazo', () {
    test('dueStatus: atrasada, hoje, amanhã, 2 dias e sem aviso', () {
      DateTime d(int day) => DateTime.utc(2026, 11, day, 12);
      expect(dueStatus(d(15)), ('Atrasada 1 dia', true));
      expect(dueStatus(d(10)), ('Atrasada 6 dias', true));
      expect(dueStatus(d(16)), ('Vence hoje', false));
      expect(dueStatus(d(17)), ('Vence amanhã', false));
      expect(dueStatus(d(18)), ('Em 2 dias', false));
      expect(dueStatus(d(19)), isNull);
    });

    testWidgets('cards mostram o aviso, exceto na coluna Done', (t) async {
      await boot(t);
      expect(inCard('Definir paleta de cores', find.text('Atrasada 2 dias')), findsOneWidget);
      expect(inCard('Layout da página inicial', find.text('Em 2 dias')), findsOneWidget);
      expect(inCard('Fotografar produtos', find.byKey(const Key('due-flag'))), findsNothing);
      // 30/10 já passou, mas a task está concluída: sem alarme falso
      expect(inCard('Reunião de briefing', find.byKey(const Key('due-flag'))), findsNothing);
    });
  });

  testWidgets('cabeçalho da coluna mostra a contagem de tasks', (t) async {
    await boot(t);
    expect(find.descendant(of: find.byKey(const Key('col-count-Backlog')), matching: find.text('2')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('col-count-Done')), matching: find.text('1')), findsOneWidget);
  });

  testWidgets('coluna vazia vira atalho para criar task nela', (t) async {
    await boot(t);
    await t.tap(find.byKey(const Key('add-column')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('prompt-field')), 'Revisão');
    await t.tap(find.text('Confirmar'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('empty-Revisão')));
    await t.pumpAndSettle();
    expect(find.text('Adicionar Task'), findsOneWidget);
    // o título já está focado e Enter confirma
    await t.enterText(find.byKey(const Key('task-title')), 'Revisar textos');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(inCard('Revisar textos', find.text('Revisão')), findsOneWidget);
    expect(find.byKey(const Key('empty-Revisão')), findsNothing);
  });

  testWidgets('busca: contagem, nenhum resultado, limpar com X e com Esc', (t) async {
    await boot(t);
    await t.enterText(find.byKey(const Key('search')), 'produto');
    await t.pumpAndSettle();
    expect(find.textContaining('2 tasks encontradas'), findsOneWidget);
    expect(find.textContaining('arrastar fica pausado'), findsOneWidget);
    await t.enterText(find.byKey(const Key('search')), 'xyz');
    await t.pumpAndSettle();
    expect(find.text('Nenhuma task encontrada para "xyz".'), findsOneWidget);
    expect(find.text('Nada encontrado aqui'), findsNWidgets(4));
    await t.tap(find.byKey(const Key('search-clear')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('search-info')), findsNothing);
    expect(find.byKey(const Key('card-Reunião de briefing')), findsOneWidget);
    // Esc também limpa
    await t.enterText(find.byKey(const Key('search')), 'xyz');
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('search-info')), findsNothing);
  });

  testWidgets('atalhos: "/" foca a busca e "N" abre nova task com o título focado', (t) async {
    await boot(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.pumpAndSettle();
    expect(find.text('Adicionar Task'), findsOneWidget);
    final title = t.widget<EditableText>(find.descendant(of: find.byKey(const Key('task-title')), matching: find.byType(EditableText)));
    expect(title.focusNode.hasFocus, isTrue);
    await t.tap(find.text('Cancelar'));
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.slash);
    await t.pumpAndSettle();
    final search = t.widget<EditableText>(find.descendant(of: find.byKey(const Key('search')), matching: find.byType(EditableText)));
    expect(search.focusNode.hasFocus, isTrue);
    // digitando "n" na busca não abre diálogo
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.pumpAndSettle();
    expect(find.text('Adicionar Task'), findsNothing);
  });

  testWidgets('Ctrl+Enter salva a task a partir da descrição', (t) async {
    await boot(t);
    await t.tap(find.text('Nova Task'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('task-title')), 'Com atalho');
    await t.tap(find.byKey(const Key('task-desc')));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.text('Adicionar Task'), findsNothing);
    expect(find.byKey(const Key('card-Com atalho')), findsOneWidget);
  });

  testWidgets('mouse arrasta sem segurar e a linha mostra onde o card vai cair', (t) async {
    await boot(t);
    final from = t.getCenter(find.byKey(const Key('card-Fotografar produtos')));
    final to = t.getTopLeft(find.byKey(const Key('card-Reunião de briefing'))) + const Offset(60, 4);
    final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(30, 0)); // sem esperar: com mouse o arraste é imediato
    await t.pump();
    await g.moveTo(to);
    await t.pump();
    expect(find.byKey(const Key('drop-indicator')), findsOneWidget);
    await g.up();
    await t.pumpAndSettle();
    expect(find.byKey(const Key('drop-indicator')), findsNothing);
    expect(inCard('Fotografar produtos', find.text('Done')), findsOneWidget);
    // caiu ACIMA da Reunião de briefing (onde a linha estava)
    expect(t.getTopLeft(find.byKey(const Key('card-Fotografar produtos'))).dy, lessThan(t.getTopLeft(find.byKey(const Key('card-Reunião de briefing'))).dy));
  });

  testWidgets('celular: coluna ocupa quase a tela e busca + Nova Task ficam na mesma linha', (t) async {
    await boot(t, size: const Size(360, 740));
    final colW = t.getSize(find.ancestor(of: find.byKey(const Key('col-title-Backlog')), matching: find.byType(SizedBox)).last).width;
    expect(colW, greaterThan(280));
    final s = t.getCenter(find.byKey(const Key('search')));
    final n = t.getCenter(find.text('Nova Task'));
    expect((s.dy - n.dy).abs(), lessThan(4));
    expect(t.takeException(), isNull);
  });

  testWidgets('remover quadro dos recentes, com Desfazer', (t) async {
    final s = await boot(t, open: false, prefs: {
      'recents': '[{"t":"${MockRepository.demoToken}","n":"Quadro 1 - Teste","v":false}]',
      'favorites': [MockRepository.demoToken],
    });
    expect(find.text('Quadro 1 - Teste'), findsNWidgets(2)); // favoritos + recentes
    await t.tap(find.byKey(const Key('forget-Quadro 1 - Teste')).first);
    await t.pumpAndSettle();
    expect(find.text('Quadro 1 - Teste'), findsNothing);
    expect(s.prefs.favorites, isEmpty);
    await t.tap(find.text('Desfazer'));
    await t.pumpAndSettle();
    expect(find.text('Quadro 1 - Teste'), findsNWidgets(2));
    expect(s.prefs.favorites, {MockRepository.demoToken});
  });
}
