// Item 6 - teste funcional de responsividade: nenhuma tela pode estourar (overflow) em larguras de celular,
// e todas as ações da barra continuam alcançáveis pelo menu "Mais opções".
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskstream_app/app.dart';
import 'package:taskstream_app/mock_repository.dart';
import 'package:taskstream_app/prefs.dart';

Future<void> pumpAt(WidgetTester t, double w, {String? open, bool dark = false}) async {
  SharedPreferences.setMockInitialValues({'admin_${MockRepository.demoToken}': MockRepository.demoAdmin, 'dark': dark});
  final state = AppState(MockRepository(), await Prefs.load(), const Features(sharing: true, presentation: true, realtime: true, integrations: true), publicBase: 'https://taskstream.com');
  t.view.physicalSize = Size(w, 740);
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

Future<void> menu(WidgetTester t, String item) async {
  await t.tap(find.byKey(const Key('more-actions')));
  await t.pumpAndSettle();
  await t.tap(find.text(item).last);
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

  for (final w in [320.0, 360.0, 412.0]) {
    testWidgets('landing e criação sem overflow @${w.toInt()}', (t) async {
      await pumpAt(t, w);
      await t.enterText(find.byKey(const Key('create-title')), 'Quadro no celular');
      await t.tap(find.text('Criar'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('created-admin')), findsOneWidget);
      await t.tap(find.byKey(const Key('created-continue')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('more-actions')), findsOneWidget);
    });

    testWidgets('board, leitor e diálogos sem overflow @${w.toInt()}', (t) async {
      await pumpAt(t, w, open: MockRepository.demoToken);
      expect(find.byKey(const Key('more-actions')), findsOneWidget);
      await t.tap(find.text('Nova Task'));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancelar'));
      await t.pumpAndSettle();
      for (final item in ['Compartilhar', 'Integrações', 'Configurações']) {
        await menu(t, item);
        expect(find.byType(Dialog), findsOneWidget, reason: item);
        await t.tap(find.text(find.text('Fechar').evaluate().isNotEmpty ? 'Fechar' : 'Salvar').last);
        await t.pumpAndSettle();
      }
      await menu(t, 'Modo Apresentação');
      expect(find.byKey(const Key('exit-present')), findsOneWidget);
      await t.tap(find.byKey(const Key('exit-present')));
      await t.pumpAndSettle();
      await menu(t, 'Alternar tema');
      expect(Theme.of(t.element(find.byType(Scaffold).first)).brightness, Brightness.dark);
    });

    testWidgets('Client View sem overflow @${w.toInt()}', (t) async {
      await pumpAt(t, w, open: MockRepository.demoViewerToken, dark: true);
      expect(find.byKey(const Key('viewer-banner')), findsOneWidget);
      await menu(t, 'Modo Apresentação');
      expect(find.byKey(const Key('exit-present')), findsOneWidget);
    });
  }

  testWidgets('desktop mantém os ícones visíveis na barra', (t) async {
    await pumpAt(t, 1280, open: MockRepository.demoToken);
    expect(find.byKey(const Key('more-actions')), findsNothing);
    for (final tip in ['Integrações', 'Compartilhar', 'Modo Apresentação', 'Alternar tema', 'Configurações']) {
      expect(find.byTooltip(tip), findsOneWidget, reason: tip);
    }
  });
}
