import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskstream_app/api_repository.dart';
import 'package:taskstream_app/app.dart';
import 'package:taskstream_app/controller.dart';
import 'package:taskstream_app/mock_repository.dart';
import 'package:taskstream_app/models.dart';
import 'package:taskstream_app/prefs.dart';
import 'package:taskstream_app/repository.dart';
import 'package:taskstream_app/ui/integrations_dialog.dart';
import 'support/integrations_mock.dart';

const _job = {'id': 'j1', 'provider': 'trello', 'status': 'queued', 'stats': {}, 'error_summary': null};

ApiRepository repoWith(http.Client c) => ApiRepository('http://api.test', client: c, clientId: 'cli-1');

void main() {
  const a = Access('tok', 'b1');

  group('ApiRepository (Item 5)', () {
    test('importTrello com arquivo envia o JSON exportado e Idempotency-Key', () async {
      late http.Request seen;
      final r = repoWith(MockClient((req) async {
        seen = req;
        return http.Response(jsonEncode(_job), 202);
      }));
      final job = await r.importTrello(a, exportJson: '{"name":"Q","lists":[],"cards":[]}');
      expect(seen.method, 'POST');
      expect(seen.url.toString(), 'http://api.test/api/v1/boards/b1/imports/trello');
      expect(seen.headers['Idempotency-Key'], isNotEmpty);
      expect(jsonDecode(seen.body), {'source': 'export', 'export': {'name': 'Q', 'lists': [], 'cards': []}});
      expect(job.status, 'queued');
      expect(job.done, false);
    });

    test('arquivo que não é JSON falha antes de chamar a API', () async {
      var calls = 0;
      final r = repoWith(MockClient((req) async {
        calls++;
        return http.Response('{}', 202);
      }));
      expect(() => r.importTrello(a, exportJson: 'isto não é json'), throwsA(isA<ApiException>().having((e) => e.status, 'status', 422)));
      expect(calls, 0);
    });

    test('importTrello pela API envia quadro, chave e token', () async {
      late Map body;
      final r = repoWith(MockClient((req) async {
        body = jsonDecode(req.body) as Map;
        return http.Response(jsonEncode(_job), 202);
      }));
      await r.importTrello(a, trelloBoard: 'https://trello.com/b/AbCd1234/x', apiKey: 'k', apiToken: 't');
      expect(body, {'source': 'api', 'trello_board_id': 'https://trello.com/b/AbCd1234/x', 'api_key': 'k', 'token': 't'});
    });

    test('erro RFC 7807 da importação vira mensagem', () async {
      final r = repoWith(MockClient((req) async => http.Response(jsonEncode({'title': 'Importação em andamento', 'detail': 'Aguarde a importação atual terminar.', 'status': 409}), 409)));
      expect(() => r.importTrello(a, exportJson: '{}'), throwsA(isA<ApiException>().having((e) => e.message, 'msg', 'Aguarde a importação atual terminar.')));
    });

    test('tokens da CLI usam X-Admin-Token e o valor só vem na criação', () async {
      final seen = <http.Request>[];
      final r = repoWith(MockClient((req) async {
        seen.add(req);
        if (req.method == 'POST') return http.Response(jsonEncode({'id': 't1', 'name': 'Note', 'token': 'TOKEN', 'created_at': '2026-11-14T10:00:00Z'}), 201);
        if (req.method == 'GET') return http.Response(jsonEncode([{'id': 't1', 'name': 'Note', 'created_at': '2026-11-14T10:00:00Z', 'last_used_at': null, 'revoked_at': null}]), 200);
        return http.Response('', 204);
      }));
      final (t, token) = await r.createCliToken(a, 'ADM', 'Note');
      expect(token, 'TOKEN');
      expect(t.name, 'Note');
      final l = await r.listCliTokens(a, 'ADM');
      expect(l.single.revoked, false);
      await r.revokeCliToken(a, 'ADM', 't1');
      expect(seen.map((s) => '${s.method} ${s.url.path}'), ['POST /api/v1/boards/b1/cli-tokens', 'GET /api/v1/boards/b1/cli-tokens', 'DELETE /api/v1/boards/b1/cli-tokens/t1']);
      expect(seen.every((s) => s.headers['X-Admin-Token'] == 'ADM'), true);
    });

    test('connectGitHub cria a integração e as duas regras padrão', () async {
      final bodies = <String, List<dynamic>>{};
      final r = repoWith(MockClient((req) async {
        bodies.putIfAbsent(req.url.path, () => []).add(req.body.isEmpty ? null : jsonDecode(req.body));
        if (req.url.path.endsWith('/integrations/github')) {
          return http.Response(jsonEncode({'integration': {'id': 'i1'}, 'webhook_url': 'http://api/api/v1/webhooks/github/i1', 'secret': 'S'}), 201);
        }
        return http.Response(jsonEncode({'id': 'r'}), 201);
      }));
      final g = await r.connectGitHub(a, 'ADM', openedColumnId: 'c2', mergedColumnId: 'c3');
      expect(g.webhookUrl, endsWith('/webhooks/github/i1'));
      expect(g.secret, 'S');
      final rules = bodies['/api/v1/boards/b1/automation-rules']!;
      expect(rules, [
        {'integration_id': 'i1', 'trigger_event': 'github.pull_request.opened', 'match_pattern': r'TS-\d+', 'target_column_id': 'c2'},
        {'integration_id': 'i1', 'trigger_event': 'github.pull_request.closed', 'match_pattern': r'TS-\d+', 'target_column_id': 'c3'},
      ]);
    });

    test('snapshot traz etiquetas e label_ids dos cards', () {
      final s = Snapshot.fromJson({
        'board': {'id': 'b', 'title': 'Q', 'version': 1},
        'columns': [],
        'cards': [{'id': 'c', 'column_id': 'x', 'title': 'T', 'position': 1, 'version': 1, 'label_ids': ['l1']}],
        'labels': [{'id': 'l1', 'name': 'Urgente', 'color': '#EB5A46'}],
      });
      expect(s.labels.single.color, 0xFFEB5A46);
      expect(s.cards.single.labelIds, ['l1']);
    });
  });

  group('controller (Item 5)', () {
    Future<(BoardController, StreamController<RealtimeMessage>)> withRt() async {
      SharedPreferences.setMockInitialValues({});
      final repo = _RtImport();
      final c = BoardController(repo, await Prefs.load(), MockRepository.demoToken, realtimeEnabled: true);
      await c.load();
      repo.ctl.add(const RealtimeMessage.status('on'));
      await Future<void>.delayed(Duration.zero);
      return (c, repo.ctl);
    }

    test('import.progress pelo WebSocket atualiza a barra e o fim recarrega o quadro', () async {
      final (c, rt) = await withRt();
      await c.startImport(exportJson: '{}');
      expect(c.importJob!.status, 'queued');
      final base = c.seq;
      c.applyEvent(BoardEvent(seq: base + 1, type: 'import.progress', actor: 'Importação Trello', data: {'job_id': 'j1', 'percent': 40, 'status': 'running', 'stats': {'cards': 2}}));
      expect(c.importJob!.percent, 40);
      expect(c.importJob!.done, false);
      c.applyEvent(BoardEvent(seq: base + 2, type: 'import.progress', actor: 'Importação Trello', data: {'job_id': 'j1', 'percent': 100, 'status': 'completed', 'stats': {'cards': 6, 'updated': 1}, 'error': ''}));
      expect(c.importJob!.status, 'completed');
      expect(c.importJob!.stat('cards'), 6);
      expect(c.importJob!.error, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(c.labels.single.name, 'Urgente'); // reload trouxe as etiquetas
      c.dismissImport();
      expect(c.importJob, isNull);
      await rt.close();
    });

    test('falha da importação chega com a mensagem', () async {
      final (c, rt) = await withRt();
      c.applyEvent(BoardEvent(seq: c.seq + 1, type: 'import.progress', actor: 'x', data: {'job_id': 'j9', 'percent': 100, 'status': 'failed', 'stats': {}, 'error': 'Chave ou token do Trello inválidos.'}));
      expect(c.importJob!.status, 'failed');
      expect(c.importJob!.error, contains('inválidos'));
      await rt.close();
    });

    test('sem WebSocket o controller consulta o status até terminar', () async {
      SharedPreferences.setMockInitialValues({});
      final repo = IntegrationsMock();
      final c = BoardController(repo, await Prefs.load(), MockRepository.demoToken);
      await c.load();
      await c.startImport(exportJson: '{}');
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(repo.statusCalls, greaterThan(0));
      expect(c.importJob!.status, 'completed');
    });
  });

  group('tela de integrações', () {
    setUpAll(() async {
      final l = FontLoader('Poppins');
      for (final f in ['Regular', 'Medium', 'SemiBold']) {
        l.addFont(rootBundle.load('assets/fonts/Poppins-$f.ttf'));
      }
      await l.load();
    });

    Future<IntegrationsMock> openDemo(WidgetTester t) async {
      SharedPreferences.setMockInitialValues({});
      final repo = IntegrationsMock();
      final state = AppState(repo, await Prefs.load(), const Features(sharing: true, presentation: true, integrations: true), publicBase: 'https://taskstream.com');
      t.view.physicalSize = const Size(1400, 1000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      await t.pumpWidget(TaskStreamApp(state));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('open-link')), MockRepository.demoToken);
      await t.tap(find.text('Abrir'));
      await t.pumpAndSettle();
      return repo;
    }

    testWidgets('etiquetas aparecem nos cards', (t) async {
      await openDemo(t);
      expect(find.byKey(const Key('label-Urgente')), findsOneWidget);
    });

    testWidgets('importar arquivo do Trello mostra o progresso e o resultado', (t) async {
      final repo = await openDemo(t);
      pickTrelloFile = () async => (name: 'trello.json', bytes: utf8.encode('{"name":"Meu quadro","lists":[],"cards":[]}'));
      await t.tap(find.byTooltip('Integrações'));
      await t.pumpAndSettle();
      expect(find.text('Integrações'), findsWidgets);
      await t.tap(find.byKey(const Key('do-import')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('integrations-error')), findsOneWidget); // sem arquivo
      await t.tap(find.byKey(const Key('pick-file')));
      await t.pumpAndSettle();
      expect(find.textContaining('trello.json'), findsOneWidget);
      await t.tap(find.byKey(const Key('do-import')));
      await t.pump();
      expect(repo.lastExport, contains('Meu quadro'));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Importando do Trello… 0%'), findsOneWidget);
      await t.pump(const Duration(seconds: 2)); // sem WebSocket: consulta o status
      await t.pumpAndSettle();
      expect(find.textContaining('Importação do Trello concluída: 6 cards novos'), findsOneWidget);
      await t.tap(find.descendant(of: find.byKey(const Key('import-banner')), matching: find.byTooltip('Fechar')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('import-banner')), findsNothing);
    });

    testWidgets('modo API exige os três campos', (t) async {
      final repo = await openDemo(t);
      await t.tap(find.byTooltip('Integrações'));
      await t.pumpAndSettle();
      await t.tap(find.text('API do Trello'));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('trello-board')), 'https://trello.com/b/AbCd1234/x');
      await t.tap(find.byKey(const Key('do-import')));
      await t.pumpAndSettle();
      expect(find.textContaining('Preencha o quadro'), findsOneWidget);
      await t.enterText(find.byKey(const Key('trello-key')), 'k');
      await t.enterText(find.byKey(const Key('trello-token')), 't');
      await t.tap(find.byKey(const Key('do-import')));
      await t.pump();
      expect(repo.lastBoard, 'https://trello.com/b/AbCd1234/x');
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
    });

    testWidgets('CLI pede o token de administração e gera token exibido uma vez', (t) async {
      await openDemo(t);
      await t.tap(find.byTooltip('Integrações'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('tab-cli')));
      await t.pumpAndSettle();
      expect(find.textContaining('exibido só ao criar o quadro'), findsOneWidget);
      await t.enterText(find.byKey(const Key('admin-field')), MockRepository.demoAdmin);
      await t.tap(find.text('Usar token'));
      await t.pumpAndSettle();
      expect(find.text('Nenhum token ainda.'), findsOneWidget);
      await t.enterText(find.byKey(const Key('cli-name')), 'Notebook');
      await t.tap(find.text('Gerar token da CLI'));
      await t.pumpAndSettle();
      expect(find.text('CliToken00000000000001'), findsOneWidget);
      expect(find.text('Notebook'), findsOneWidget);
    });
  });
}

class _RtImport extends IntegrationsMock {
  final ctl = StreamController<RealtimeMessage>.broadcast();
  @override
  RealtimeConnection? connect(Access a, {required int Function() lastSeq}) => _Conn(ctl);
}

class _Conn implements RealtimeConnection {
  final StreamController<RealtimeMessage> ctl;
  _Conn(this.ctl);
  @override
  Stream<RealtimeMessage> get messages => ctl.stream;
  @override
  void resubscribe() {}
  @override
  void close() {}
}
