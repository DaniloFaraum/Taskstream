// Ponta a ponta: dois "dispositivos" (BoardController + ApiRepository + WebSocket) contra a API Go + PostgreSQL REAIS.
// Executar com a API no ar:  flutter test --dart-define=TS_API_URL=http://localhost:8086 test/e2e_api_test.dart
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskstream_app/api_repository.dart';
import 'package:taskstream_app/controller.dart';
import 'package:taskstream_app/models.dart';
import 'package:taskstream_app/prefs.dart';

const apiUrl = String.fromEnvironment('TS_API_URL');

Future<void> until(bool Function() cond, {String what = 'condição', int ms = 5000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (!cond()) {
    if (DateTime.now().isAfter(end)) fail('timeout esperando: $what');
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  HttpOverrides.global = null; // permite rede real no flutter test
  if (apiUrl.isEmpty) {
    test('e2e (pulado: defina TS_API_URL)', () {}, skip: true);
    return;
  }

  test('colaboração em tempo real, replay, Client View e revogação', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await Prefs.load();
    final repoA = ApiRepository(apiUrl, actorName: () => 'Lucas');
    final repoB = ApiRepository(apiUrl, actorName: () => 'Camila');

    final created = await repoA.createBoard('E2E Tempo Real');
    final a = BoardController(repoA, prefs, created.token, realtimeEnabled: true);
    final b = BoardController(repoB, prefs, created.token, realtimeEnabled: true);
    final toasts = <String>[];
    b.notify = (m, {bool error = false}) => toasts.add(m);
    await a.load();
    await b.load();
    await until(() => a.connStatus == 'on' && b.connStatus == 'on', what: 'WebSocket conectado');
    await until(() => a.online == 2 && b.online == 2, what: 'presença = 2');

    // A cria e move; B vê ao vivo e recebe os avisos
    await a.addCard(columnId: a.columns[0].id, title: 'Home');
    await until(() => b.cards.any((c) => c.title == 'Home'), what: 'card criado chega em B');
    final card = a.cardsOf(a.columns[0].id).single;
    await a.moveCard(card, a.columns[3].id, 0);
    await until(() => b.cardsOf(b.columns[3].id).length == 1, what: 'movimentação chega em B');
    await until(() => toasts.any((t) => t == 'Lucas moveu TS-1 para Done'), what: 'toast de B');
    expect(toasts, contains('Lucas criou TS-1: Home'));
    expect(a.cards.length, 1, reason: 'o autor não duplica o card ao receber o próprio evento');

    // B cai, A edita, B volta e recebe só o que faltou (replay)
    final seqAntes = b.seq;
    b.disconnect();
    await a.addCard(columnId: a.columns[1].id, title: 'Enquanto B estava offline');
    await a.addCard(columnId: a.columns[1].id, title: 'Outro');
    expect(b.cards.length, 1);
    b.startRealtime();
    await until(() => b.cards.length == 3, what: 'replay após reconectar');
    expect(b.seq, seqAntes + 2);
    expect(b.seq, a.seq);

    // Compartilhar: A gera link somente leitura; um leitor vê ao vivo e não edita
    final link = await repoA.createLink(a.access!, created.adminToken, 'Cliente');
    final vToken = link.url.substring(link.url.lastIndexOf('/') + 1);
    final v = BoardController(ApiRepository(apiUrl), prefs, vToken, realtimeEnabled: true);
    await v.load();
    expect(v.role, Role.viewer);
    expect(v.canEdit, false);
    expect(v.cards.length, 3);
    await until(() => v.connStatus == 'on', what: 'leitor conectado');
    await a.addCard(columnId: a.columns[0].id, title: 'Para o cliente');
    await until(() => v.cards.any((c) => c.title == 'Para o cliente'), what: 'leitor recebe ao vivo');
    await expectLater(ApiRepository(apiUrl).createCard(v.access!, columnId: v.columns[0].id, title: 'x'), throwsA(isA<ApiException>().having((e) => e.status, 'status', 403)));

    // Revogar derruba o leitor
    expect((await repoA.listLinks(a.access!, created.adminToken)).single.revoked, false);
    await repoA.revokeLink(a.access!, created.adminToken, link.link.id);
    await until(() => v.revoked, what: 'leitor derrubado');
    expect(v.canEdit, false);
    final again = BoardController(ApiRepository(apiUrl), prefs, vToken);
    await again.load();
    expect(again.loadError, 'notfound');

    for (final c in [a, b, v]) {
      c.dispose();
    }
  });

  test('Item 5: importa o Trello e um colaborador vê os cards e o progresso ao vivo', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await Prefs.load();
    final repo = ApiRepository(apiUrl, actorName: () => 'Lucas');
    final created = await repo.createBoard('E2E Importação');
    final a = BoardController(repo, prefs, created.token, realtimeEnabled: true);
    final b = BoardController(ApiRepository(apiUrl, actorName: () => 'Camila'), prefs, created.token, realtimeEnabled: true);
    final toasts = <String>[];
    b.notify = (m, {bool error = false}) => toasts.add(m);
    await a.load();
    await b.load();
    await until(() => a.connStatus == 'on' && b.connStatus == 'on', what: 'WebSocket conectado');

    await a.startImport(exportJson: File('test/fixtures/trello_export.json').readAsStringSync());
    await until(() => b.importJob?.status == 'completed', what: 'B recebe o fim da importação', ms: 15000);
    expect(b.importJob!.stat('cards'), 6);
    expect(b.importJob!.stat('skipped'), 2);
    await until(() => b.labels.length == 4 && b.cards.length == 6, what: 'B recarrega com etiquetas');
    expect(toasts, contains('Importação Trello concluída: 6 cards novos, 0 atualizados'));
    expect(b.columns.map((c) => c.title), containsAll(['A fazer', 'Fazendo', 'Done']));
    final paleta = b.cards.firstWhere((c) => c.title == 'Definir paleta de cores');
    expect(paleta.labelIds.map((id) => b.labelById(id)!.name).toSet(), {'Design', 'Verde'});
    await until(() => a.importJob?.done == true, what: 'A também vê o fim');

    // reimportar não duplica
    await a.startImport(exportJson: File('test/fixtures/trello_export.json').readAsStringSync());
    await until(() => a.importJob?.status == 'completed' && a.importJob!.stat('unchanged') == 6, what: 'reimportação', ms: 15000);
    expect(a.cards.length, 6);

    // token da CLI edita como editor
    final (_, cliToken) = await repo.createCliToken(a.access!, created.adminToken, 'Terminal');
    final cli = ApiRepository(apiUrl);
    final ses = await cli.openSession(cliToken);
    await cli.createCard(Access(cliToken, ses.boardId), columnId: ses.snapshot.columns.first.id, title: 'Pela CLI');
    await until(() => b.cards.any((c) => c.title == 'Pela CLI'), what: 'card da CLI chega ao vivo');
    for (final c in [a, b]) {
      c.dispose();
    }
  });
}
