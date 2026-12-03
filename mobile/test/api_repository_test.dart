import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:taskstream_app/api_repository.dart';
import 'package:taskstream_app/models.dart';

const _card = {
  'id': 'c1', 'column_id': 'col1', 'card_key': 'TS-1', 'title': 'T', 'description': null,
  'position': 1024.0, 'due_at': null, 'version': 2, 'label_ids': [],
  'created_at': '2026-11-01T10:00:00Z', 'updated_at': '2026-11-01T10:00:00Z',
};

ApiRepository repoWith(http.Client c, {String actor = ''}) => ApiRepository('http://api.test/', client: c, actorName: () => actor, clientId: 'cli-1');

void main() {
  const a = Access('tok', 'b1');

  test('createBoard envia Idempotency-Key e extrai o token da editor_url', () async {
    late http.Request seen;
    final r = repoWith(MockClient((req) async {
      seen = req;
      return http.Response(
        jsonEncode({
          'board': {'id': 'b1', 'title': 'Q', 'version': 1},
          'editor_url': 'http://app/AbCdEfGhIjKlMnOpQrStUv',
          'admin_token': 'ADM',
        }),
        201,
      );
    }));
    final c = await r.createBoard('  Q ');
    expect(seen.url.toString(), 'http://api.test/api/v1/boards');
    expect(seen.headers['Idempotency-Key'], isNotEmpty);
    expect(jsonDecode(seen.body), {'title': 'Q'});
    expect(c.token, 'AbCdEfGhIjKlMnOpQrStUv');
    expect(c.adminToken, 'ADM');
  });

  test('openSession usa X-Board-Token e interpreta papel, seq e snapshot', () async {
    final r = repoWith(MockClient((req) async {
      expect(req.headers['X-Board-Token'], 'tok');
      expect(req.headers['X-Client-Id'], 'cli-1');
      return http.Response(
        jsonEncode({
          'board_id': 'b1', 'role': 'viewer', 'seq': 7,
          'snapshot': {
            'board': {'id': 'b1', 'title': 'Q', 'version': 3},
            'columns': [{'id': 'col1', 'title': 'Backlog', 'position': 1024, 'wip_limit': 2, 'version': 1}],
            'cards': [_card], 'labels': [],
          },
        }),
        200,
      );
    }));
    final s = await r.openSession('tok');
    expect(s.role, Role.viewer);
    expect(s.seq, 7);
    expect(s.snapshot.columns.single.wipLimit, 2);
    expect(s.snapshot.cards.single.cardKey, 'TS-1');
  });

  test('moveCard envia version/position e patchCard envia If-Match', () async {
    final seen = <http.Request>[];
    final r = repoWith(MockClient((req) async {
      seen.add(req);
      return http.Response(jsonEncode(_card), 200);
    }));
    await r.moveCard(a, 'c1', 2, 'col2', 1536.5);
    await r.patchCard(a, 'c1', 2, title: 'N', clearDue: true);
    expect(seen[0].url.path, '/api/v1/boards/b1/cards/c1/move');
    expect(jsonDecode(seen[0].body), {'column_id': 'col2', 'position': 1536.5, 'version': 2});
    expect(seen[1].method, 'PATCH');
    expect(seen[1].headers['If-Match'], '"2"');
    expect(jsonDecode(seen[1].body), {'title': 'N', 'due_at': null});
  });

  test('createCard manda data em UTC e actor codificado', () async {
    late http.Request seen;
    final r = repoWith(MockClient((req) async {
      seen = req;
      return http.Response(jsonEncode(_card), 201);
    }), actor: 'José Ç');
    await r.createCard(a, columnId: 'col1', title: 'T', due: DateTime.utc(2026, 11, 20, 12));
    expect(seen.headers['X-Actor'], Uri.encodeComponent('José Ç'));
    expect(jsonDecode(seen.body)['due_at'], '2026-11-20T12:00:00.000Z');
  });

  test('erros RFC 7807 viram ApiException com o detail e o status', () async {
    final r = repoWith(MockClient((_) async => http.Response(
        jsonEncode({'type': 'x', 'title': 'Conflito de versão', 'status': 409, 'detail': 'O card foi alterado por outra pessoa; recarregue.'}), 409,
        headers: {'content-type': 'application/problem+json'})));
    await expectLater(
      r.moveCard(a, 'c1', 1, 'col1', 1),
      throwsA(isA<ApiException>().having((e) => e.isConflict, 'conflict', true).having((e) => e.message, 'msg', contains('outra pessoa'))),
    );
  });

  test('401 e falha de rede', () async {
    final r401 = repoWith(MockClient((_) async => http.Response(jsonEncode({'title': 'Token inválido', 'status': 401}), 401)));
    await expectLater(r401.openSession('x'), throwsA(isA<ApiException>().having((e) => e.isUnauthorized, 'unauthorized', true)));
    final rNet = repoWith(MockClient((_) async => throw http.ClientException('down')));
    await expectLater(rNet.openSession('x'), throwsA(isA<ApiException>().having((e) => e.status, 'status', 0)));
  });

  test('DELETE 204 não falha', () async {
    final r = repoWith(MockClient((_) async => http.Response('', 204)));
    await r.deleteCard(a, 'c1');
    await r.deleteColumn(a, 'col1');
  });

  test('links: gerar, listar e revogar usam X-Admin-Token', () async {
    final seen = <http.Request>[];
    final r = repoWith(MockClient((req) async {
      seen.add(req);
      if (req.method == 'POST') {
        return http.Response(
            jsonEncode({
              'link': {'id': 'l1', 'role': 'viewer', 'label': 'Cliente', 'created_at': '2026-11-07T10:00:00Z', 'revoked_at': null},
              'url': 'http://app/ViewerTokenViewerToken1',
            }),
            201);
      }
      if (req.method == 'GET') {
        return http.Response(
            jsonEncode([
              {'id': 'l1', 'role': 'viewer', 'label': 'Cliente', 'created_at': '2026-11-07T10:00:00Z', 'revoked_at': null},
              {'id': 'l2', 'role': 'viewer', 'label': null, 'created_at': '2026-11-07T11:00:00Z', 'revoked_at': '2026-11-07T12:00:00Z'},
            ]),
            200);
      }
      return http.Response('', 204);
    }));
    final c = await r.createLink(a, 'ADM', 'Cliente');
    expect(c.url, endsWith('ViewerTokenViewerToken1'));
    expect(jsonDecode(seen[0].body), {'role': 'viewer', 'label': 'Cliente'});
    final l = await r.listLinks(a, 'ADM');
    expect(l.map((x) => x.revoked), [false, true]);
    await r.revokeLink(a, 'ADM', 'l1');
    for (final q in seen) {
      expect(q.headers['X-Admin-Token'], 'ADM');
      expect(q.headers['X-Board-Token'], 'tok');
    }
    expect(seen.last.url.path, '/api/v1/boards/b1/links/l1');
  });

  test('403 ao gerar link sem ser administrador vira ApiException', () async {
    final r = repoWith(MockClient((_) async => http.Response(jsonEncode({'title': 'Requer token de administração', 'status': 403}), 403)));
    await expectLater(r.createLink(a, 'ruim', ''), throwsA(isA<ApiException>().having((e) => e.status, 'status', 403)));
  });
}
