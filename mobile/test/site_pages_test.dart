// Landing nova, páginas separadas de FAQ e Quem somos, e alinhamento dos cabeçalhos em telas 16:9.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskstream_app/app.dart';
import 'package:taskstream_app/mock_repository.dart';
import 'package:taskstream_app/prefs.dart';

Future<void> boot(WidgetTester t, Size size) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState(MockRepository(), await Prefs.load(), const Features(sharing: true, presentation: true, realtime: true, integrations: true),
      publicBase: 'https://taskstream.com');
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(TaskStreamApp(state));
  await t.pumpAndSettle();
}

Future<void> nav(WidgetTester t, String route) async {
  Navigator.of(t.element(find.byType(Scaffold).first)).pushNamed(route);
  await t.pumpAndSettle();
}

bool focused(WidgetTester t, Key key) =>
    t.widget<EditableText>(find.descendant(of: find.byKey(key), matching: find.byType(EditableText))).focusNode.hasFocus;

void main() {
  setUpAll(() async {
    final l = FontLoader('Poppins');
    for (final f in ['Regular', 'Medium', 'SemiBold']) {
      l.addFont(rootBundle.load('assets/fonts/Poppins-$f.ttf'));
    }
    await l.load();
  });

  testWidgets('landing: criar e abrir no topo, seções de como funciona e recursos', (t) async {
    await boot(t, const Size(1440, 900));
    expect(find.byKey(const Key('create-title')), findsOneWidget);
    expect(find.byKey(const Key('open-link')), findsOneWidget);
    expect(find.byKey(const Key('board-preview')), findsOneWidget);
    expect(find.text('Do zero ao quadro compartilhado em três passos'), findsOneWidget);
    expect(find.text('Tudo o que um time pequeno precisa'), findsOneWidget);
    // sem quadros ainda: a seção "Seus quadros" não aparece
    expect(find.text('Seus quadros'), findsNothing);
    // o botão do fim da página volta ao topo com o campo focado
    await t.scrollUntilVisible(find.byKey(const Key('cta-create')), 300, scrollable: find.byType(Scrollable).first);
    await t.tap(find.byKey(const Key('cta-create')));
    await t.pumpAndSettle();
    expect(focused(t, const Key('create-title')), isTrue);
  });

  testWidgets('FAQ e Quem somos são páginas próprias, com rota e link ativo no menu', (t) async {
    await boot(t, const Size(1440, 900));
    await t.tap(find.byKey(const Key('nav-/faq')));
    await t.pumpAndSettle();
    expect(find.text('Perguntas frequentes'), findsOneWidget);
    expect(ModalRoute.of(t.element(find.text('Perguntas frequentes')))!.settings.name, '/faq');
    expect(find.byType(Dialog), findsNothing);
    // a primeira pergunta vem aberta; as outras abrem ao tocar
    expect(find.textContaining('O TaskStream não tem cadastro'), findsOneWidget);
    await t.ensureVisible(find.text('Existe atalho de teclado?'));
    await t.pumpAndSettle();
    await t.tap(find.text('Existe atalho de teclado?'));
    await t.pumpAndSettle();
    expect(find.textContaining('N cria uma task'), findsOneWidget);

    await t.ensureVisible(find.byKey(const Key('nav-/quem-somos')));
    await t.tap(find.byKey(const Key('nav-/quem-somos')));
    await t.pumpAndSettle();
    expect(find.text('Fazemos o Kanban que abre na hora'), findsOneWidget);
    expect(find.text('Lucas Mendes, freelancer'), findsOneWidget);
    expect(find.text('FATEC Osasco'), findsOneWidget);
    expect(find.text('Elias Carneiro'), findsOneWidget);
    expect(find.text('Orientador'), findsOneWidget);

    // "Criar novo Quadro" de outra página volta para a landing já focando o nome
    await t.tap(find.byKey(const Key('nav-create')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('create-title')), findsOneWidget);
    expect(focused(t, const Key('create-title')), isTrue);
  });

  testWidgets('abrir /faq e /quem-somos direto pela URL', (t) async {
    await boot(t, const Size(1280, 720));
    await nav(t, '/faq');
    expect(find.text('Perguntas frequentes'), findsOneWidget);
    await nav(t, '/quem-somos');
    expect(find.text('Fazemos o Kanban que abre na hora'), findsOneWidget);
  });

  for (final w in [320.0, 360.0, 412.0, 768.0]) {
    testWidgets('páginas do site sem overflow @${w.toInt()}', (t) async {
      await boot(t, Size(w, 800));
      expect(t.takeException(), isNull);
      for (final r in ['/faq', '/quem-somos']) {
        await nav(t, r);
        expect(t.takeException(), isNull, reason: r);
      }
      // menu compacto leva às páginas
      if (w < 760) {
        await t.tap(find.byKey(const Key('site-menu')));
        await t.pumpAndSettle();
        await t.tap(find.text('FAQ').last);
        await t.pumpAndSettle();
        expect(find.text('Perguntas frequentes'), findsOneWidget);
      }
    });
  }

  group('alinhamento do cabeçalho em 16:9', () {
    for (final size in [const Size(1280, 720), const Size(1920, 1080)]) {
      testWidgets('quadro ${size.width.toInt()}x${size.height.toInt()}', (t) async {
        await boot(t, size);
        await t.enterText(find.byKey(const Key('open-link')), MockRepository.demoToken);
        await t.tap(find.text('Abrir'));
        await t.pumpAndSettle();
        // esquerda: logo, "Kanban Online" e a primeira coluna na mesma linha vertical
        final logo = t.getTopLeft(find.text('TaskStream').first).dx - 36; // texto da marca = logo (28) + 8
        final label = t.getTopLeft(find.textContaining('Kanban Online')).dx;
        final col = t.getTopLeft(find.byKey(const Key('col-count-Backlog'))).dx - t.getSize(find.byKey(const Key('col-title-Backlog'))).width - 8 - 13;
        expect((logo - label).abs(), lessThan(1.5));
        expect((label - col).abs(), lessThan(1.5));
        // direita: o último ícone da barra termina na borda da busca (antes ficavam no meio da barra)
        final icon = t.getBottomRight(find.byIcon(Icons.settings)).dx;
        final search = t.getBottomRight(find.byKey(const Key('search'))).dx;
        expect((icon - search).abs(), lessThan(2.5));
        expect(icon, greaterThan(size.width - 40));
      });
    }

    testWidgets('site 1920x1080: logo e menu alinhados à coluna de conteúdo', (t) async {
      await boot(t, const Size(1920, 1080));
      final contentLeft = t.getTopLeft(find.byKey(const Key('open-link'))).dx; // campo encostado na coluna de conteúdo
      final logoLeft = t.getTopLeft(find.text('TaskStream').first).dx - 36;
      expect((logoLeft - contentLeft).abs(), lessThan(1.5));
      final ctaRight = t.getTopRight(find.byKey(const Key('nav-create'))).dx;
      final previewRight = t.getTopRight(find.byKey(const Key('board-preview'))).dx;
      expect((ctaRight - previewRight).abs(), lessThan(1.5));
    });
  });
}
