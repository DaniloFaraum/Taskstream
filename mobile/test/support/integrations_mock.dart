import 'dart:async';
import 'package:taskstream_app/mock_repository.dart';
import 'package:taskstream_app/models.dart';
import 'package:taskstream_app/repository.dart';

/// Mock com integrações: importa "de mentira" e devolve etiquetas no snapshot.
class IntegrationsMock extends MockRepository {
  IntegrationsMock({super.randomSeed});
  String? lastExport;
  String? lastBoard;
  int statusCalls = 0;
  final List<CliToken> tokens = [];
  StreamController<RealtimeMessage>? rt;

  @override
  Future<Session> openSession(String token) async {
    final s = await super.openSession(token);
    final cards = [
      for (final (i, c) in s.snapshot.cards.indexed)
        i == 0 ? CardModel(id: c.id, columnId: c.columnId, cardKey: c.cardKey, title: c.title, description: c.description, position: c.position, dueAt: c.dueAt, version: c.version, labelIds: const ['l1']) : c,
    ];
    return Session(s.boardId, s.role, s.seq, Snapshot(s.snapshot.board, s.snapshot.columns, cards, const [Label(id: 'l1', name: 'Urgente', color: 0xFFEB5A46)]));
  }

  @override
  Future<ImportJob> importTrello(Access a, {String? exportJson, String? trelloBoard, String? apiKey, String? apiToken}) async {
    lastExport = exportJson;
    lastBoard = trelloBoard;
    return const ImportJob(id: 'j1', status: 'queued');
  }

  @override
  Future<ImportJob> importStatus(Access a, String jobId) async {
    statusCalls++;
    return const ImportJob(id: 'j1', status: 'completed', percent: 100, stats: {'cards': 6, 'updated': 0, 'skipped': 2});
  }

  @override
  Future<List<CliToken>> listCliTokens(Access a, String adminToken) async => List.of(tokens);

  @override
  Future<(CliToken, String)> createCliToken(Access a, String adminToken, String name) async {
    final t = CliToken(id: 't${tokens.length}', name: name, revoked: false);
    tokens.add(t);
    return (t, 'CliToken00000000000001');
  }
}

