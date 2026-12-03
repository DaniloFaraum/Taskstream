import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:taskstream_app/realtime_client.dart';
import 'package:taskstream_app/repository.dart';

/// Servidor WebSocket mínimo em memória para exercitar o protocolo do cliente (sem a API real).
class FakeServer {
  late HttpServer http;
  final received = <Map<String, dynamic>>[];
  final sockets = <WebSocket>[];
  int connections = 0;
  Uri get uri => Uri.parse('ws://127.0.0.1:${http.port}/api/v1/boards/b1/ws');

  Future<FakeServer> start() async {
    http = await HttpServer.bind('127.0.0.1', 0);
    http.listen((req) async {
      final ws = await WebSocketTransformer.upgrade(req);
      connections++;
      sockets.add(ws);
      ws.listen((d) => received.add(jsonDecode(d as String) as Map<String, dynamic>));
    });
    return this;
  }

  void send(Map<String, Object?> m) => sockets.last.add(jsonEncode(m));
  Future<void> stop() async {
    for (final s in sockets) {
      await s.close();
    }
    await http.close(force: true);
  }
}

Future<void> until(bool Function() c, [String what = '']) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!c()) {
    if (DateTime.now().isAfter(end)) fail('timeout: $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  HttpOverrides.global = null;

  test('auth, auth_ok (que traz seq) não vira evento, hello com last_seq, evento/toast/presença', () async {
    final srv = await FakeServer().start();
    var seq = 41;
    final c = RealtimeClient(uri: srv.uri, token: 'TOK', clientId: 'cli', lastSeq: () => seq);
    final got = <RealtimeMessage>[];
    c.messages.listen(got.add);
    await until(() => srv.received.isNotEmpty, 'auth');
    expect(srv.received.first, {'type': 'auth', 'token': 'TOK', 'client_id': 'cli'});
    srv.send({'type': 'auth_ok', 'role': 'editor', 'seq': 41});
    await until(() => srv.received.length == 2, 'hello');
    expect(srv.received[1], {'type': 'hello', 'last_seq': 41});
    expect(got.where((m) => m.kind == 'event'), isEmpty, reason: 'auth_ok não é evento do quadro');
    expect(got.any((m) => m.kind == 'status' && m.status == 'on'), true);

    srv.send({'seq': 42, 'type': 'card.created', 'actor': {'type': 'user', 'label': 'Ana'}, 'entity': {'type': 'card', 'id': 'x'}, 'data': {'card': {}, 'origin': 'outro'}, 'at': '2026-11-07T10:00:00Z'});
    srv.send({'type': 'toast', 'seq': 42, 'message': 'Ana criou TS-1: x'});
    srv.send({'type': 'presence', 'count': 2});
    await until(() => got.length >= 5, 'mensagens');
    final ev = got.firstWhere((m) => m.kind == 'event').event!;
    expect((ev.seq, ev.type, ev.actor, ev.origin), (42, 'card.created', 'Ana', 'outro'));
    expect(got.firstWhere((m) => m.kind == 'toast').text, 'Ana criou TS-1: x');
    expect(got.firstWhere((m) => m.kind == 'presence').count, 2);

    seq = 50;
    c.resubscribe();
    await until(() => srv.received.length == 3, 'novo hello');
    expect(srv.received[2], {'type': 'hello', 'last_seq': 50});

    srv.send({'type': 'resync_required', 'seq': 50});
    await until(() => got.any((m) => m.kind == 'resync'), 'resync');
    c.close();
    await srv.stop();
  });

  test('reconecta sozinho e repete o hello com o último seq', () async {
    final srv = await FakeServer().start();
    var seq = 7;
    final c = RealtimeClient(uri: srv.uri, token: 'T', clientId: 'c', lastSeq: () => seq);
    final st = <String?>[];
    c.messages.listen((m) {
      if (m.kind == 'status') st.add(m.status);
    });
    await until(() => srv.received.isNotEmpty);
    srv.send({'type': 'auth_ok', 'role': 'editor', 'seq': 7});
    await until(() => st.contains('on'));
    seq = 9;
    await srv.sockets.last.close(); // queda de conexão
    await until(() => srv.connections == 2, 'reconexão');
    await until(() => srv.received.where((m) => m['type'] == 'auth').length == 2);
    srv.send({'type': 'auth_ok', 'role': 'editor', 'seq': 9});
    await until(() => srv.received.where((m) => m['type'] == 'hello').length == 2, 'hello após reconectar');
    expect(srv.received.where((m) => m['type'] == 'hello').last['last_seq'], 9);
    expect(st, containsAllInOrder(['connecting', 'on', 'off', 'connecting', 'on']));
    c.close();
    await srv.stop();
  });

  test('fechamento 4401 vira "revogado" e não reconecta', () async {
    final srv = await FakeServer().start();
    final c = RealtimeClient(uri: srv.uri, token: 'T', clientId: 'c', lastSeq: () => 0);
    final kinds = <String>[];
    c.messages.listen((m) => kinds.add(m.kind));
    await until(() => srv.received.isNotEmpty);
    await srv.sockets.last.close(4401, 'link revogado');
    await until(() => kinds.contains('revoked'), 'revoked');
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(srv.connections, 1, reason: 'não tenta reconectar após 4401');
    await srv.stop();
  });
}
