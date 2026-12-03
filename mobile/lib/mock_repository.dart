import 'dart:math';
import 'models.dart';
import 'repository.dart';

/// Repositório em memória do protótipo (Item 2): nada sai do aparelho.
class MockRepository implements BoardRepository {
  static const demoToken = 'DemoQuadroTeste0000001';
  static const demoViewerToken = 'DemoSomenteLeitura0001';
  static const demoAdmin = 'DemoAdmin000000000000A';

  final Map<String, _MBoard> _byToken = {};
  final Map<String, _MBoard> _byViewer = {};
  final Random _rnd;
  int _ids = 0;

  /// [randomSeed] torna os tokens gerados reproduzíveis (usado nas capturas de tela).
  MockRepository({bool seed = true, int? randomSeed}) : _rnd = Random(randomSeed) {
    if (seed) {
      final b = _newBoard('Quadro 1 - Teste', demoToken, demoAdmin);
      final cols = b.columns;
      _addCard(b, cols[0].id, 'Definir paleta de cores', 'Escolher o roxo da marca', DateTime(2026, 11, 14));
      _addCard(b, cols[0].id, 'Fotografar produtos', 'Sessão de fotos da vitrine', DateTime(2026, 11, 20));
      _addCard(b, cols[1].id, 'Layout da página inicial', 'Wireframe aprovado pelo cliente', DateTime(2026, 11, 18));
      _addCard(b, cols[2].id, 'Cadastro de produtos', 'Importar planilha', DateTime(2026, 11, 25));
      _addCard(b, cols[3].id, 'Reunião de briefing', 'Ata enviada ao cliente', DateTime(2026, 10, 30));
      _byViewer[demoViewerToken] = b;
      b.links.add(_MLink('seed', 'Cliente - Apresentação', demoViewerToken));
    }
  }

  String _id() => 'm${++_ids}-${_rnd.nextInt(1 << 20)}';
  String _tok() {
    const a = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    return List.generate(22, (_) => a[_rnd.nextInt(a.length)]).join();
  }

  _MBoard _newBoard(String title, String token, String admin) {
    final b = _MBoard(_id(), title, token, admin);
    var pos = 1024.0;
    for (final n in ['Backlog', 'To do', 'In Progress', 'Done']) {
      b.columns.add(BoardColumn(id: _id(), title: n, position: pos, version: 1));
      pos += 1024;
    }
    _byToken[token] = b;
    return b;
  }

  CardModel _addCard(_MBoard b, String col, String title, String desc, DateTime? due) {
    final pos = b.cards.where((c) => c.columnId == col).fold<double>(0, (m, c) => max(m, c.position)) + 1024;
    final c = CardModel(id: _id(), columnId: col, cardKey: 'TS-${b.cards.length + 1}', title: title, description: desc, position: pos, dueAt: due, version: 1);
    b.cards.add(c);
    return c;
  }

  (_MBoard, Role) _resolve(String token) {
    final e = _byToken[token];
    if (e != null) return (e, Role.editor);
    final v = _byViewer[token];
    if (v != null && v.links.any((l) => l.token == token && !l.revoked)) return (v, Role.viewer);
    throw const ApiException(401, 'Link inválido ou revogado');
  }

  _MBoard _edit(Access a) {
    final (b, r) = _resolve(a.token);
    if (r != Role.editor) throw const ApiException(403, 'Este link é somente leitura.');
    return b;
  }

  @override
  Future<CreatedBoard> createBoard(String title) async {
    final t = title.trim();
    if (t.isEmpty) throw const ApiException(422, "'title' é obrigatório.");
    final token = _tok();
    final b = _newBoard(t, token, _tok());
    return CreatedBoard(Board(id: b.id, title: b.title, version: 1), token, b.admin, 'https://taskstream.com/$token');
  }

  @override
  Future<Session> openSession(String token) async {
    final (b, role) = _resolve(token);
    return Session(b.id, role, b.seq, Snapshot(Board(id: b.id, title: b.title, version: b.version), List.of(b.columns), List.of(b.cards)));
  }

  @override
  Future<Board> renameBoard(Access a, String title, int version) async {
    final b = _edit(a);
    b.title = title.trim();
    b.version++;
    return Board(id: b.id, title: b.title, version: b.version);
  }

  @override
  Future<BoardColumn> createColumn(Access a, String title) async {
    final b = _edit(a);
    final pos = b.columns.fold<double>(0, (m, c) => max(m, c.position)) + 1024;
    final c = BoardColumn(id: _id(), title: title.trim(), position: pos, version: 1);
    b.columns.add(c);
    return c;
  }

  @override
  Future<BoardColumn> patchColumn(Access a, String id, int version, {String? title, int? wipLimit, bool clearWip = false}) async {
    final b = _edit(a);
    final i = b.columns.indexWhere((c) => c.id == id);
    final o = b.columns[i];
    final n = BoardColumn(id: id, title: title ?? o.title, position: o.position, wipLimit: clearWip ? null : (wipLimit ?? o.wipLimit), version: o.version + 1);
    b.columns[i] = n;
    return n;
  }

  @override
  Future<void> deleteColumn(Access a, String id) async {
    final b = _edit(a);
    if (b.cards.any((c) => c.columnId == id)) throw const ApiException(422, 'Mova ou exclua os cards antes de remover a coluna.');
    b.columns.removeWhere((c) => c.id == id);
  }

  void _wip(_MBoard b, String colId) {
    final col = b.columns.firstWhere((c) => c.id == colId);
    if (col.wipLimit != null && b.cards.where((c) => c.columnId == colId).length + 1 > col.wipLimit!) {
      throw ApiException(422, "Limite WIP atingido: '${col.title}' permite no máximo ${col.wipLimit} cards.");
    }
  }

  @override
  Future<CardModel> createCard(Access a, {required String columnId, required String title, String description = '', DateTime? due}) async {
    final b = _edit(a);
    if (title.trim().isEmpty) throw const ApiException(422, "'title' é obrigatório.");
    _wip(b, columnId);
    return _addCard(b, columnId, title.trim(), description, due);
  }

  @override
  Future<CardModel> patchCard(Access a, String id, int version, {String? title, String? description, DateTime? due, bool clearDue = false}) async {
    final b = _edit(a);
    final i = b.cards.indexWhere((c) => c.id == id);
    final o = b.cards[i];
    final n = CardModel(
      id: id,
      columnId: o.columnId,
      cardKey: o.cardKey,
      title: title ?? o.title,
      description: description ?? o.description,
      position: o.position,
      dueAt: clearDue ? null : (due ?? o.dueAt),
      version: o.version + 1,
    );
    b.cards[i] = n;
    return n;
  }

  @override
  Future<CardModel> moveCard(Access a, String id, int version, String columnId, double position) async {
    final b = _edit(a);
    final i = b.cards.indexWhere((c) => c.id == id);
    final o = b.cards[i];
    if (o.version != version) throw const ApiException(409, 'O card foi alterado por outra pessoa; recarregue.');
    if (o.columnId != columnId) _wip(b, columnId);
    final n = o.copyWith(columnId: columnId, position: position, version: o.version + 1);
    b.cards[i] = n;
    return n;
  }

  @override
  Future<void> deleteCard(Access a, String id) async => _edit(a).cards.removeWhere((c) => c.id == id);

  @override
  Future<List<ShareLink>> listLinks(Access a, String adminToken) async {
    final b = _edit(a);
    if (adminToken != b.admin) throw const ApiException(403, 'Requer token de administração');
    return b.links.map((l) => ShareLink(id: l.id, label: l.label, createdAt: l.at, revoked: l.revoked)).toList();
  }

  @override
  Future<CreatedLink> createLink(Access a, String adminToken, String label) async {
    final b = _edit(a);
    if (adminToken != b.admin) throw const ApiException(403, 'Requer token de administração');
    final l = _MLink(_id(), label.isEmpty ? null : label, _tok());
    b.links.add(l);
    _byViewer[l.token] = b;
    return CreatedLink(ShareLink(id: l.id, label: l.label, createdAt: l.at, revoked: false), 'https://taskstream.com/${l.token}');
  }

  @override
  Future<void> revokeLink(Access a, String adminToken, String linkId) async {
    final b = _edit(a);
    if (adminToken != b.admin) throw const ApiException(403, 'Requer token de administração');
    b.links.firstWhere((l) => l.id == linkId).revoked = true;
  }

  // ---- integrações: só existem com a API (Item 5)
  static const _offline = ApiException(501, 'Integrações precisam da API do TaskStream (não funcionam no protótipo).');
  @override
  Future<ImportJob> importTrello(Access a, {String? exportJson, String? trelloBoard, String? apiKey, String? apiToken}) async => throw _offline;
  @override
  Future<ImportJob> importStatus(Access a, String jobId) async => throw _offline;
  @override
  Future<List<CliToken>> listCliTokens(Access a, String adminToken) async => const [];
  @override
  Future<(CliToken, String)> createCliToken(Access a, String adminToken, String name) async => throw _offline;
  @override
  Future<void> revokeCliToken(Access a, String adminToken, String id) async => throw _offline;
  @override
  Future<GitHubSetup> connectGitHub(Access a, String adminToken, {required String openedColumnId, required String mergedColumnId}) async => throw _offline;

  @override
  RealtimeConnection? connect(Access a, {required int Function() lastSeq}) => null;
}

class _MLink {
  final String id;
  final String? label;
  final String token;
  final DateTime at = DateTime.now();
  bool revoked = false;
  _MLink(this.id, this.label, this.token);
}

class _MBoard {
  final String id;
  String title;
  final String token;
  final String admin;
  int version = 1;
  int seq = 1;
  final List<BoardColumn> columns = [];
  final List<CardModel> cards = [];
  final List<_MLink> links = [];
  _MBoard(this.id, this.title, this.token, this.admin);
}
