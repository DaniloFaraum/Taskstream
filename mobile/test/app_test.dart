import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskstream_app/app.dart';
import 'package:taskstream_app/mock_repository.dart';
import 'package:taskstream_app/prefs.dart';

Future<AppState> pumpApp(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await Prefs.load();
  final state = AppState(MockRepository(), prefs, const Features(sharing: true, presentation: true), publicBase: 'https://taskstream.com');
  t.view.physicalSize = const Size(1400, 1000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(TaskStreamApp(state));
  await t.pumpAndSettle();
  return state;
}

Future<void> openLink(WidgetTester t, String token) async {
  await t.enterText(find.byKey(const Key('open-link')), token);
  await t.tap(find.text('Abrir'));
  await t.pumpAndSettle();
}

Future<void> createBoard(WidgetTester t, String name) async {
  await t.enterText(find.byKey(const Key('create-title')), name);
  await t.tap(find.text('Criar'));
  await t.pumpAndSettle();
  // Item 6: o app mostra link e token de administração antes de abrir o quadro
  expect(find.text('Quadro criado!'), findsOneWidget);
  await t.tap(find.byKey(const Key('created-continue')));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final l = FontLoader('Poppins');
    for (final f in ['Regular', 'Medium', 'SemiBold']) {
      l.addFont(rootBundle.load('assets/fonts/Poppins-$f.ttf'));
    }
    await l.load();
  });

  testWidgets('landing mostra a navegação do design', (t) async {
    await pumpApp(t);
    for (final s in ['Início', 'Criar novo Quadro', 'Quem somos', 'FAQ']) {
      expect(find.text(s), findsWidgets);
    }
    expect(find.text('TaskStream'), findsWidgets);
  });

  testWidgets('criar quadro abre o board com as 4 colunas do design', (t) async {
    await pumpApp(t);
    await createBoard(t, 'Site da Padaria');
    expect(find.textContaining('Kanban Online:'), findsOneWidget);
    expect(find.text('Site da Padaria'), findsOneWidget);
    for (final c in ['Backlog', 'To do', 'In Progress', 'Done']) {
      expect(find.byKey(Key('col-title-$c')), findsOneWidget);
    }
    expect(find.text('Nova Task'), findsOneWidget);
  });

  testWidgets('título vazio não cria quadro', (t) async {
    await pumpApp(t);
    await t.tap(find.text('Criar'));
    await t.pumpAndSettle();
    expect(find.textContaining('Kanban Online:'), findsNothing);
    expect(find.text('Dê um nome ao quadro.'), findsOneWidget);
  });

  testWidgets('Nova Task adiciona card com status e data', (t) async {
    await pumpApp(t);
    await createBoard(t, 'Q');
    await t.tap(find.text('Nova Task'));
    await t.pumpAndSettle();
    expect(find.text('Adicionar Task'), findsOneWidget);
    await t.tap(find.text('Confirmar'));
    await t.pump();
    expect(find.text('Informe um título.'), findsOneWidget);
    await t.enterText(find.byKey(const Key('task-title')), 'Montar vitrine');
    await t.enterText(find.byKey(const Key('task-desc')), 'Fotos e preços');
    await t.tap(find.text('Confirmar'));
    await t.pumpAndSettle();
    expect(find.text('Montar vitrine'), findsOneWidget);
    expect(find.text('Fotos e preços'), findsOneWidget);
    expect(find.textContaining('Status:'), findsOneWidget);
  });

  testWidgets('busca filtra os cards do quadro de demonstração', (t) async {
    await pumpApp(t);
    await openLink(t, MockRepository.demoToken);
    expect(find.text('Fotografar produtos'), findsOneWidget);
    await t.enterText(find.byKey(const Key('search')), 'layout');
    await t.pumpAndSettle();
    expect(find.text('Layout da página inicial'), findsOneWidget);
    expect(find.text('Fotografar produtos'), findsNothing);
  });

  testWidgets('alternar tema muda para o escuro e persiste', (t) async {
    final s = await pumpApp(t);
    await openLink(t, MockRepository.demoToken);
    await t.tap(find.byIcon(Icons.wb_sunny_outlined));
    await t.pumpAndSettle();
    expect(s.mode, ThemeMode.dark);
    expect(s.prefs.dark, true);
    expect(find.byIcon(Icons.nightlight_round), findsOneWidget);
  });

  testWidgets('configurações explica o acesso sem cadastro (sem botão de login sem saída)', (t) async {
    await pumpApp(t);
    await openLink(t, MockRepository.demoToken);
    await t.tap(find.byIcon(Icons.settings));
    await t.pumpAndSettle();
    expect(find.text('Configurações'), findsOneWidget);
    expect(find.byKey(const Key('no-login-info')), findsOneWidget);
    expect(find.text('Fazer Login'), findsNothing);
  });

  testWidgets('criar quadro mostra link e token de administração para guardar', (t) async {
    await pumpApp(t);
    await t.enterText(find.byKey(const Key('create-title')), 'Guardar token');
    await t.tap(find.text('Criar'));
    await t.pumpAndSettle();
    final link = t.widget<SelectableText>(find.byKey(const Key('created-link'))).data!;
    final admin = t.widget<SelectableText>(find.byKey(const Key('created-admin'))).data!;
    expect(link, matches(RegExp(r'^https://taskstream\.com/[A-Za-z0-9]{22}$')));
    expect(admin, matches(RegExp(r'^[A-Za-z0-9]{22}$')));
    await t.tap(find.text('Copiar os dois'));
    await t.pump();
    expect(find.text('Link e token copiado.'), findsOneWidget);
    await t.tap(find.byKey(const Key('created-continue')));
    await t.pumpAndSettle();
    expect(find.textContaining('Kanban Online:'), findsOneWidget);
  });

  testWidgets('excluir task e remover coluna pedem confirmação', (t) async {
    await pumpApp(t);
    await openLink(t, MockRepository.demoToken);
    await t.tap(find.byKey(const Key('card-Definir paleta de cores')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('delete-task')));
    await t.pumpAndSettle();
    expect(find.text('Excluir task?'), findsOneWidget);
    await t.tap(find.text('Cancelar').last);
    await t.pumpAndSettle();
    expect(find.text('Editar Task'), findsOneWidget, reason: 'cancelar mantém a edição aberta');
    await t.tap(find.byKey(const Key('delete-task')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('confirm-yes')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('card-Definir paleta de cores')), findsNothing);
    // coluna com tasks: explica o que fazer em vez de confirmar e falhar no servidor (rodada de UX)
    await t.tap(find.byTooltip('Coluna').first);
    await t.pumpAndSettle();
    await t.tap(find.text('Remover coluna'));
    await t.pumpAndSettle();
    expect(find.textContaining('antes de remover a coluna'), findsOneWidget);
    expect(find.text('Remover coluna?'), findsNothing);
    expect(find.byKey(const Key('col-title-Backlog')), findsOneWidget);
    // coluna vazia: o menu pede confirmação
    await t.tap(find.byKey(const Key('add-column')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('prompt-field')), 'Vazia');
    await t.tap(find.text('Confirmar'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Coluna').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Remover coluna'));
    await t.pumpAndSettle();
    expect(find.text('Remover coluna?'), findsOneWidget);
    await t.tap(find.text('Cancelar').last);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('col-title-Vazia')), findsOneWidget);
    await t.tap(find.byTooltip('Coluna').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Remover coluna'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('confirm-yes')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('col-title-Vazia')), findsNothing);
  });

  testWidgets('datas aparecem no formato brasileiro dd/mm/aaaa', (t) async {
    await pumpApp(t);
    await openLink(t, MockRepository.demoToken);
    expect(find.text('14/11/2026'), findsOneWidget);
    expect(find.text('11/14/2026'), findsNothing);
  });

  testWidgets('link inválido leva à tela 404 e o botão volta ao início', (t) async {
    await pumpApp(t);
    await openLink(t, 'LinkQueNaoExiste000001');
    expect(find.byKey(const Key('not-found-title')), findsOneWidget);
    expect(find.text('Voltar para a Página Inicial'), findsOneWidget);
    await t.tap(find.text('Voltar para a Página Inicial'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('create-title')), findsOneWidget); // de volta à landing
  });

  testWidgets('link somente leitura mostra Client View sem edição', (t) async {
    await pumpApp(t);
    await openLink(t, MockRepository.demoViewerToken);
    expect(find.byKey(const Key('viewer-banner')), findsOneWidget);
    expect(find.text('Nova Task'), findsNothing);
    expect(find.byKey(const Key('add-column')), findsNothing);
    expect(find.byIcon(Icons.share_outlined), findsNothing);
    await t.tap(find.byKey(const Key('card-Fotografar produtos')));
    await t.pumpAndSettle();
    expect(find.text('Confirmar'), findsNothing);
    expect(find.text('Fechar'), findsOneWidget);
  });

  testWidgets('limite WIP bloqueia novo card', (t) async {
    await pumpApp(t);
    await createBoard(t, 'Wip');
    await t.tap(find.byKey(const Key('add-card-To do')).first);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('task-title')), 'A');
    await t.tap(find.text('Confirmar'));
    await t.pumpAndSettle();
    final menu = find.descendant(of: find.byType(Row), matching: find.byIcon(Icons.more_horiz));
    await t.tap(menu.at(1));
    await t.pumpAndSettle();
    await t.tap(find.text('Limite WIP'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('prompt-field')), '1');
    await t.tap(find.text('Confirmar'));
    await t.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);
    await t.tap(find.byKey(const Key('add-card-To do')).first);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('task-title')), 'B');
    await t.tap(find.text('Confirmar'));
    await t.pumpAndSettle();
    expect(find.textContaining('Limite WIP atingido'), findsOneWidget);
    expect(find.text('B'), findsNothing);
  });

  testWidgets('Modo Apresentação esconde controles e Esc sai', (t) async {
    await pumpApp(t);
    await openLink(t, MockRepository.demoToken);
    await t.tap(find.byIcon(Icons.slideshow_rounded));
    await t.pumpAndSettle();
    expect(find.text('Nova Task'), findsNothing);
    expect(find.byKey(const Key('search')), findsNothing);
    expect(find.byKey(const Key('exit-present')), findsOneWidget);
    expect(find.byIcon(Icons.add), findsNothing);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    expect(find.text('Quadro 1 - Teste'), findsOneWidget);
    await t.tap(find.byKey(const Key('exit-present')));
    await t.pumpAndSettle();
    expect(find.text('Nova Task'), findsOneWidget);
  });

  testWidgets('compartilhar gera link somente leitura e permite revogar', (t) async {
    await pumpApp(t);
    await createBoard(t, 'Compart');
    await t.tap(find.byIcon(Icons.share_outlined));
    await t.pumpAndSettle();
    expect(find.text('Compartilhar'), findsWidgets);
    expect(find.text('Nenhum link ainda.'), findsOneWidget);
    await t.enterText(find.byKey(const Key('link-label')), 'Cliente');
    await t.tap(find.text('Gerar link somente leitura'));
    await t.pumpAndSettle();
    expect(find.textContaining('exibido só agora'), findsOneWidget);
    expect(find.text('Cliente'), findsOneWidget);
    await t.tap(find.text('Revogar'));
    await t.pumpAndSettle();
    expect(find.text('revogado'), findsOneWidget);
  });

  testWidgets('arrastar e soltar move o card para outra coluna', (t) async {
    await pumpApp(t);
    await openLink(t, MockRepository.demoToken);
    final card = find.byKey(const Key('card-Fotografar produtos'));
    final target = t.getCenter(find.byKey(const Key('col-title-Done')));
    final g = await t.startGesture(t.getCenter(card));
    await t.pump(const Duration(milliseconds: 300));
    await g.moveTo(target + const Offset(0, 120));
    await t.pump(const Duration(milliseconds: 100));
    await g.up();
    await t.pumpAndSettle();
    // o chip de status do card agora diz Done
    final tile = find.byKey(const Key('card-Fotografar produtos'));
    expect(find.descendant(of: tile, matching: find.text('Done')), findsOneWidget);
  });

  testWidgets('quadros recentes e favoritos ficam no dispositivo', (t) async {
    final s = await pumpApp(t);
    await createBoard(t, 'Recente 1');
    await t.tap(find.byKey(const Key('back')));
    await t.pumpAndSettle();
    expect(find.text('Recente 1'), findsOneWidget);
    await t.tap(find.byIcon(Icons.star_border).first);
    await t.pumpAndSettle();
    expect(s.prefs.favorites.length, 1);
    expect(find.text('Favoritos'), findsOneWidget);
  });
}
