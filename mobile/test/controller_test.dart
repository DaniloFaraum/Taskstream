import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskstream_app/controller.dart';
import 'package:taskstream_app/mock_repository.dart';
import 'package:taskstream_app/models.dart';
import 'package:taskstream_app/prefs.dart';
import 'package:taskstream_app/repository.dart';
import 'dart:async';

Future<BoardController> demo() async {
  SharedPreferences.setMockInitialValues({});
  final c = BoardController(MockRepository(), await Prefs.load(), MockRepository.demoToken);
  await c.load();
  return c;
}

void main() {
  test('load resolve a sessão e guarda o quadro nos recentes', () async {
    final c = await demo();
    expect(c.board!.title, 'Quadro 1 - Teste');
    expect(c.columns.map((x) => x.title), ['Backlog', 'To do', 'In Progress', 'Done']);
    expect(c.prefs.recents.first.token, MockRepository.demoToken);
  });

  test('token inválido vira notfound', () async {
    SharedPreferences.setMockInitialValues({});
    final c = BoardController(MockRepository(), await Prefs.load(), 'TokenQueNaoExiste00001');
    await c.load();
    expect(c.loadError, 'notfound');
  });

  test('positionAt usa o ponto médio entre vizinhos e ignora o card movido', () async {
    final c = await demo();
    final col = c.columns.first;
    final cs = c.cardsOf(col.id);
    expect(cs.length, 2);
    final mid = c.positionAt(col.id, 1, cs[0].id); // 1 outro card => depois dele
    expect(mid, cs[1].position + 1024);
    expect(c.positionAt(col.id, 1, 'x'), (cs[0].position + cs[1].position) / 2);
    expect(c.positionAt(col.id, 0, 'x'), cs[0].position - 1024);
    expect(c.positionAt(c.columns[3].id, 5, 'x') > 0, true);
  });

  test('moveCard reordena só o card movido e sobe a versão', () async {
    final c = await demo();
    final col = c.columns.first;
    final cs = c.cardsOf(col.id);
    await c.moveCard(cs[1], col.id, 0);
    final after = c.cardsOf(col.id);
    expect(after.first.id, cs[1].id);
    expect(after.first.version, cs[1].version + 1);
    expect(after.last.version, cs.first.version); // o outro card não foi tocado
  });

  test('conflito de versão reverte e recarrega o quadro', () async {
    final c = await demo();
    final msgs = <String>[];
    c.notify = (m, {bool error = false}) => msgs.add(m);
    final card = c.cardsOf(c.columns.first.id).first;
    final stale = CardModel(id: card.id, columnId: card.columnId, title: card.title, position: card.position, version: 99);
    await c.moveCard(stale, c.columns[1].id, 0);
    expect(msgs.single, contains('Alguém alterou'));
    expect(c.cards.firstWhere((x) => x.id == card.id).columnId, card.columnId);
  });

  test('limite WIP vira mensagem de erro e não altera o quadro', () async {
    final c = await demo();
    final msgs = <String>[];
    c.notify = (m, {bool error = false}) => msgs.add(m);
    await c.setWip(c.columns[1], 1);
    final n = c.cards.length;
    await c.addCard(columnId: c.columns[1].id, title: 'extra');
    expect(msgs.single, contains('Limite WIP'));
    expect(c.cards.length, n);
  });

  test('busca filtra por título, descrição e chave', () async {
    final c = await demo();
    c.setQuery('ts-3');
    expect(c.cardsOf(c.columns[1].id).map((x) => x.title), ['Layout da página inicial']);
    c.setQuery('planilha');
    expect(c.cardsOf(c.columns[2].id).single.title, 'Cadastro de produtos');
    c.setQuery('');
  });

  test('applyEvent é idempotente e detecta lacuna', () async {
    final c = await demo();
    final base = c.seq;
    final j = {
      'id': 'novo', 'column_id': c.columns.first.id, 'card_key': 'TS-9', 'title': 'Remoto', 'description': null,
      'position': 99999.0, 'due_at': null, 'version': 1,
    };
    BoardEvent ev(int seq) => BoardEvent(seq: seq, type: 'card.created', actor: 'Ana', data: {'card': j});
    c.applyEvent(ev(base + 1));
    c.applyEvent(ev(base + 1)); // repetido: ignorado
    expect(c.cards.where((x) => x.id == 'novo').length, 1);
    expect(c.seq, base + 1);
  });

  group('tempo real', () {
    Future<(BoardController, FakeRt)> rt() async {
      SharedPreferences.setMockInitialValues({});
      final repo = RtMock();
      final c = BoardController(repo, await Prefs.load(), MockRepository.demoToken, realtimeEnabled: true);
      await c.load();
      return (c, repo.conn!);
    }

    Map<String, dynamic> cardJson(String id, String col, int version, {String title = 'Remoto', double pos = 99999}) =>
        {'id': id, 'column_id': col, 'card_key': 'TS-9', 'title': title, 'description': null, 'position': pos, 'due_at': null, 'version': version};

    test('status, presença e toast chegam do servidor', () async {
      final (c, f) = await rt();
      final msgs = <String>[];
      c.notify = (m, {bool error = false}) => msgs.add(m);
      f.push(const RealtimeMessage.status('on'));
      f.push(const RealtimeMessage.presence(3));
      f.push(const RealtimeMessage.toast('Camila moveu TS-3 para Done'));
      await Future<void>.delayed(Duration.zero);
      expect(c.connStatus, 'on');
      expect(c.online, 3);
      expect(msgs, ['Camila moveu TS-3 para Done']);
    });

    test('eventos card.created/moved/deleted atualizam o quadro em ordem', () async {
      final (c, f) = await rt();
      final base = c.seq;
      final col0 = c.columns[0].id, col3 = c.columns[3].id;
      f.push(RealtimeMessage.event(BoardEvent(seq: base + 1, type: 'card.created', actor: 'Ana', data: {'card': cardJson('n1', col0, 1)})));
      f.push(RealtimeMessage.event(BoardEvent(seq: base + 2, type: 'card.moved', actor: 'Ana', data: {'card': cardJson('n1', col3, 2)})));
      await Future<void>.delayed(Duration.zero);
      expect(c.cards.firstWhere((x) => x.id == 'n1').columnId, col3);
      expect(c.seq, base + 2);
      f.push(RealtimeMessage.event(BoardEvent(seq: base + 3, type: 'card.deleted', actor: 'Ana', data: {'id': 'n1'})));
      await Future<void>.delayed(Duration.zero);
      expect(c.cards.any((x) => x.id == 'n1'), false);
    });

    test('evento atrasado (versão antiga) não sobrescreve o estado local', () async {
      final (c, _) = await rt();
      final col0 = c.columns[0].id;
      final base = c.seq;
      c.applyEvent(BoardEvent(seq: base + 1, type: 'card.updated', actor: 'x', data: {'card': cardJson('n2', col0, 5, title: 'novo')}));
      c.applyEvent(BoardEvent(seq: base + 2, type: 'card.updated', actor: 'x', data: {'card': cardJson('n2', col0, 3, title: 'velho')}));
      expect(c.cards.firstWhere((x) => x.id == 'n2').title, 'novo');
    });

    test('lacuna de seq dispara recarga e novo hello', () async {
      final (c, f) = await rt();
      final before = f.resubs;
      c.applyEvent(BoardEvent(seq: c.seq + 5, type: 'card.deleted', actor: 'x', data: {'id': 'z'}));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(f.resubs, greaterThan(before));
    });

    test('resync_required recarrega o snapshot', () async {
      final (c, f) = await rt();
      final before = f.resubs;
      f.push(const RealtimeMessage.resync());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(f.resubs, greaterThan(before));
      expect(c.loading, false);
    });

    test('link revogado bloqueia edição e encerra a conexão', () async {
      final (c, f) = await rt();
      expect(c.canEdit, true);
      f.push(const RealtimeMessage.revoked());
      await Future<void>.delayed(Duration.zero);
      expect(c.revoked, true);
      expect(c.canEdit, false);
      expect(f.closed, true);
    });

    test('disconnect e startRealtime retomam do último seq', () async {
      final (c, f) = await rt();
      final repo = c.repo as RtMock;
      c.disconnect();
      expect(f.closed, true);
      expect(c.connStatus, 'off');
      c.startRealtime();
      expect(repo.conn, isNot(same(f)));
      expect(repo.lastSeqSeen!(), c.seq);
    });
  });
}

class FakeRt implements RealtimeConnection {
  final _c = StreamController<RealtimeMessage>();
  int resubs = 0;
  bool closed = false;
  void push(RealtimeMessage m) => _c.add(m);
  @override
  Stream<RealtimeMessage> get messages => _c.stream;
  @override
  void resubscribe() => resubs++;
  @override
  void close() {
    closed = true;
    _c.close();
  }
}

class RtMock extends MockRepository {
  FakeRt? conn;
  int Function()? lastSeqSeen;
  @override
  RealtimeConnection? connect(Access a, {required int Function() lastSeq}) {
    lastSeqSeen = lastSeq;
    return conn = FakeRt();
  }
}
