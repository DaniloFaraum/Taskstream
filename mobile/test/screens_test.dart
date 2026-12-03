// Capturas das telas do Item 5 (docs/telas/*.png). Atualizar: flutter test --update-goldens test/screens_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskstream_app/app.dart';
import 'package:taskstream_app/mock_repository.dart';
import 'package:taskstream_app/prefs.dart';
import 'package:taskstream_app/theme.dart';
import 'package:taskstream_app/ui/integrations_dialog.dart';
import 'support/integrations_mock.dart';

Future<void> pump(WidgetTester t, {required bool dark, required Size size}) async {
  SharedPreferences.setMockInitialValues({'dark': dark, 'admin_${MockRepository.demoToken}': MockRepository.demoAdmin});
  final state = AppState(IntegrationsMock(randomSeed: 6), await Prefs.load(), const Features(sharing: true, presentation: true, integrations: true), publicBase: 'https://taskstream.com');
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(TaskStreamApp(state));
  await t.pumpAndSettle();
  await t.enterText(find.byKey(const Key('open-link')), MockRepository.demoToken);
  await t.tap(find.text('Abrir'));
  await t.pumpAndSettle();
}

Future<void> openDialog(WidgetTester t) async {
  await t.tap(find.byTooltip('Integrações'));
  await t.pumpAndSettle();
}

void main() {
  // data fixa: os avisos de prazo ("Atrasada 2 dias", "Em 2 dias") saem iguais em toda execução
  setUp(() => clock = () => DateTime(2026, 11, 16, 10));
  tearDown(() => clock = DateTime.now);
  setUpAll(() async {
    final l = FontLoader('Poppins');
    for (final f in ['Regular', 'Medium', 'SemiBold']) {
      l.addFont(rootBundle.load('assets/fonts/Poppins-$f.ttf'));
    }
    await l.load();
    final root = Platform.environment['FLUTTER_ROOT'];
    if (root != null) {
      final f = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
      if (f.existsSync()) {
        final i = FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(f.readAsBytesSync().buffer)));
        await i.load();
      }
    }
  });

  for (final dark in [false, true]) {
    final m = dark ? 'escuro' : 'claro';
    testWidgets('integrações trello $m', (t) async {
      await pump(t, dark: dark, size: const Size(900, 760));
      pickTrelloFile = () async => (name: 'projeto-taskstream.json', bytes: utf8.encode('{"lists":[],"cards":[]}${' ' * 40000}'));
      await openDialog(t);
      await t.tap(find.byKey(const Key('pick-file')));
      await t.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/integracoes_trello_$m.png'));
    });
  }

  testWidgets('integrações trello via API', (t) async {
    await pump(t, dark: false, size: const Size(900, 760));
    await openDialog(t);
    await t.tap(find.text('API do Trello'));
    await t.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/integracoes_trello_api.png'));
  });

  testWidgets('integrações github', (t) async {
    await pump(t, dark: false, size: const Size(900, 760));
    await openDialog(t);
    await t.tap(find.byKey(const Key('tab-github')));
    await t.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/integracoes_github.png'));
  });

  testWidgets('importação em andamento e concluída', (t) async {
    await pump(t, dark: false, size: const Size(1100, 640));
    pickTrelloFile = () async => (name: 't.json', bytes: utf8.encode('{"lists":[],"cards":[]}'));
    await openDialog(t);
    await t.tap(find.byKey(const Key('pick-file')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('do-import')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/importacao_andamento.png'));
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/importacao_concluida.png'));
  });

  // ---- Item 6: telas finais e evidências das correções
  Future<void> app(WidgetTester t, Size size, {bool dark = false, String? open}) async {
    SharedPreferences.setMockInitialValues({'dark': dark, 'admin_${MockRepository.demoToken}': MockRepository.demoAdmin});
    final state = AppState(IntegrationsMock(randomSeed: 6), await Prefs.load(), const Features(sharing: true, presentation: true, integrations: true), publicBase: 'https://taskstream.com');
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(TaskStreamApp(state));
    await t.pumpAndSettle();
    if (open != null) {
      await t.enterText(find.byKey(const Key('open-link')), open);
      await t.tap(find.text('Abrir'));
      await t.pumpAndSettle();
    }
  }

  testWidgets('depois: board 360', (t) async {
    await app(t, const Size(360, 740), open: MockRepository.demoToken);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/testes/depois_board_360.png'));
    await t.tap(find.byKey(const Key('more-actions')));
    await t.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/testes/depois_menu_360.png'));
  });

  testWidgets('quadro criado', (t) async {
    await app(t, const Size(900, 700));
    await t.enterText(find.byKey(const Key('create-title')), 'Loja da Ana');
    await t.tap(find.text('Criar'));
    await t.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/quadro_criado.png'));
  });

  testWidgets('confirmar exclusão', (t) async {
    await app(t, const Size(900, 700), open: MockRepository.demoToken);
    await t.tap(find.byKey(const Key('card-Definir paleta de cores')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('delete-task')));
    await t.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/confirmar_exclusao.png'));
  });

  for (final dark in [false, true]) {
    final m = dark ? 'escuro' : 'claro';
    testWidgets('board final $m', (t) async {
      await app(t, const Size(1280, 720), dark: dark, open: MockRepository.demoToken);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/board_$m.png'));
    });
  }

  testWidgets('landing final', (t) async {
    await app(t, const Size(1280, 720));
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/landing.png'));
  });

  testWidgets('client view e apresentação', (t) async {
    await app(t, const Size(1280, 720), open: MockRepository.demoViewerToken);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/client_view.png'));
    await t.tap(find.byTooltip('Modo Apresentação'));
    await t.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/apresentacao.png'));
  });

  testWidgets('landing 16:9, FAQ e Quem somos', (t) async {
    await app(t, const Size(1920, 1080));
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/landing_1920.png'));
    for (final (r, f) in [('/faq', 'faq'), ('/quem-somos', 'quem_somos')]) {
      Navigator.of(t.element(find.byType(Scaffold).first)).pushNamed(r);
      await t.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/$f.png'));
    }
  });

  testWidgets('busca sem resultado (rodada de UX)', (t) async {
    await app(t, const Size(1280, 720), open: MockRepository.demoToken);
    await t.enterText(find.byKey(const Key('search')), 'orçamento');
    await t.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/busca_vazia.png'));
  });

  testWidgets('celular: board e card', (t) async {
    await app(t, const Size(390, 780), open: MockRepository.demoToken);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../docs/telas/celular_board.png'));
  });
}
