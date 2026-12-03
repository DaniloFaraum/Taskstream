import 'dart:async';
import 'package:flutter/foundation.dart';
import 'models.dart';
import 'prefs.dart';
import 'repository.dart';

typedef Notify = void Function(String message, {bool error});

/// Estado de um quadro aberto: snapshot, busca, ações com atualização otimista e eventos em tempo real.
class BoardController extends ChangeNotifier {
  final BoardRepository repo;
  final Prefs prefs;
  final String token;
  final bool realtimeEnabled;
  Notify? notify;

  Access? access;
  Role role = Role.editor;
  Board? board;
  List<BoardColumn> columns = [];
  List<CardModel> cards = [];
  List<Label> labels = [];
  int seq = 0;
  bool loading = true;
  String? loadError;
  String query = '';

  String connStatus = 'off'; // off | connecting | on
  int online = 0;
  bool revoked = false;
  RealtimeConnection? _rt;
  StreamSubscription<RealtimeMessage>? _sub;
  bool _disposed = false;

  BoardController(this.repo, this.prefs, this.token, {this.realtimeEnabled = false});

  bool get canEdit => role == Role.editor && !revoked;

  // ------------------------------------------------------------------ carga
  Future<void> load() async {
    loading = true;
    loadError = null;
    notifyListeners();
    try {
      _apply(await repo.openSession(token));
      await prefs.remember(token, board!.title, viewer: role == Role.viewer);
      if (realtimeEnabled) startRealtime();
    } on ApiException catch (e) {
      loadError = e.isUnauthorized || e.status == 404 ? 'notfound' : e.message;
    } catch (e) {
      loadError = 'Não foi possível conectar ao servidor.';
    }
    loading = false;
    if (!_disposed) notifyListeners();
  }

  void _apply(Session s) {
    access = Access(token, s.boardId);
    role = s.role;
    seq = s.seq;
    board = s.snapshot.board;
    columns = List.of(s.snapshot.columns)..sort((a, b) => a.position.compareTo(b.position));
    cards = List.of(s.snapshot.cards);
    labels = List.of(s.snapshot.labels);
  }

  Label? labelById(String id) {
    for (final l in labels) {
      if (l.id == id) return l;
    }
    return null;
  }

  // ------------------------------------------------------------------ importação (Item 5)
  /// Importação em andamento ou recém-terminada (alimenta a barra de progresso).
  ImportJob? importJob;

  Future<void> startImport({String? exportJson, String? trelloBoard, String? apiKey, String? apiToken}) async {
    final job = await repo.importTrello(access!, exportJson: exportJson, trelloBoard: trelloBoard, apiKey: apiKey, apiToken: apiToken);
    importJob = job;
    if (!_disposed) notifyListeners();
    if (!realtimeEnabled || connStatus != 'on') unawaited(_pollImport(job.id)); // sem WebSocket: consulta o status
  }

  Future<void> _pollImport(String id) async {
    for (var i = 0; i < 300 && !_disposed; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (importJob?.id != id || importJob!.done) return;
      try {
        final j = await repo.importStatus(access!, id);
        if (j.done) return _importFinished(j);
      } catch (_) {}
    }
  }

  void _importFinished(ImportJob j) {
    if (_disposed) return;
    importJob = j;
    notifyListeners();
    if (j.status == 'completed') reload(); // etiquetas e ordem definitiva
  }

  void dismissImport() {
    importJob = null;
    notifyListeners();
  }

  Future<void> reload() async {
    try {
      _apply(await repo.openSession(token));
      _rt?.resubscribe(); // retoma o replay a partir do seq do novo snapshot
      notifyListeners();
    } on ApiException catch (e) {
      notify?.call(e.message, error: true);
    }
  }

  // ------------------------------------------------------------------ leitura
  List<CardModel> cardsOf(String columnId, {bool filtered = true}) {
    final q = query.trim().toLowerCase();
    return cards
        .where((c) => c.columnId == columnId)
        .where((c) =>
            !filtered ||
            q.isEmpty ||
            c.title.toLowerCase().contains(q) ||
            c.description.toLowerCase().contains(q) ||
            (c.cardKey ?? '').toLowerCase().contains(q))
        .toList()
      ..sort((a, b) => a.position.compareTo(b.position));
  }

  /// Coluna "concluída": a que se chama Done/Concluído/Feito/Pronto; se nenhuma tiver esse nome, a última
  /// (quando há mais de uma). Tasks nela não recebem aviso de prazo.
  bool isDoneColumn(String columnId) {
    final rx = RegExp(r'done|conclu|feito|finaliz|pronto', caseSensitive: false);
    final named = columns.where((c) => rx.hasMatch(c.title)).toList();
    if (named.isNotEmpty) return named.any((c) => c.id == columnId);
    return columns.length > 1 && columns.last.id == columnId;
  }

  BoardColumn? columnById(String id) {
    for (final c in columns) {
      if (c.id == id) return c;
    }
    return null;
  }

  void setQuery(String q) {
    query = q;
    notifyListeners();
  }

  // ------------------------------------------------------------------ mutadores sensíveis a versão
  void _upsertCard(CardModel c) {
    final i = cards.indexWhere((x) => x.id == c.id);
    if (i >= 0) {
      if (cards[i].version > c.version) return;
      cards[i] = c;
    } else {
      cards.add(c);
    }
  }

  void _upsertColumn(BoardColumn c) {
    final i = columns.indexWhere((x) => x.id == c.id);
    if (i >= 0) {
      if (columns[i].version > c.version) return;
      columns[i] = c;
    } else {
      columns.add(c);
    }
    columns.sort((a, b) => a.position.compareTo(b.position));
  }

  Future<void> _guard(Future<void> Function() fn) async {
    try {
      await fn();
    } catch (e) {
      await _handleError(e);
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _handleError(Object e) async {
    if (e is ApiException) {
      if (e.isConflict) {
        notify?.call('Alguém alterou isso antes de você. Quadro atualizado.', error: true);
        await reload();
      } else if (e.isUnauthorized) {
        revoked = true;
      } else {
        notify?.call(e.message, error: true);
      }
    } else {
      notify?.call('Sem conexão com o servidor.', error: true);
    }
  }

  // ------------------------------------------------------------------ ações
  Future<void> rename(String title) => _guard(() async {
        board = await repo.renameBoard(access!, title, board!.version);
        await prefs.remember(token, board!.title);
      });

  Future<void> addColumn(String title) => _guard(() async => _upsertColumn(await repo.createColumn(access!, title)));

  Future<void> renameColumn(BoardColumn c, String title) => _guard(() async => _upsertColumn(await repo.patchColumn(access!, c.id, c.version, title: title)));

  Future<void> setWip(BoardColumn c, int? limit) =>
      _guard(() async => _upsertColumn(await repo.patchColumn(access!, c.id, c.version, wipLimit: limit, clearWip: limit == null)));

  Future<void> removeColumn(BoardColumn c) => _guard(() async {
        await repo.deleteColumn(access!, c.id);
        columns.removeWhere((x) => x.id == c.id);
      });

  Future<void> addCard({required String columnId, required String title, String description = '', DateTime? due}) =>
      _guard(() async => _upsertCard(await repo.createCard(access!, columnId: columnId, title: title, description: description, due: due)));

  /// Salva edição e, se a coluna mudou, move para o fim da coluna nova.
  Future<void> editCard(CardModel c, {required String title, required String description, DateTime? due, required String columnId}) => _guard(() async {
        var cur = await repo.patchCard(access!, c.id, c.version, title: title, description: description, due: due, clearDue: due == null);
        _upsertCard(cur);
        if (columnId != c.columnId) {
          final last = cardsOf(columnId, filtered: false).where((x) => x.id != c.id).fold<double>(0, (m, x) => x.position > m ? x.position : m);
          cur = await repo.moveCard(access!, c.id, cur.version, columnId, last + 1024);
          _upsertCard(cur);
        }
      });

  Future<void> removeCard(CardModel c) => _guard(() async {
        await repo.deleteCard(access!, c.id);
        cards.removeWhere((x) => x.id == c.id);
      });

  /// Posição fracionária: só o card movido muda (RF02).
  double positionAt(String columnId, int index, String excludeId) {
    final list = cardsOf(columnId, filtered: false).where((c) => c.id != excludeId).toList();
    final prev = index > 0 && index - 1 < list.length ? list[index - 1] : null;
    final next = index < list.length ? list[index] : null;
    if (prev != null && next != null) return (prev.position + next.position) / 2;
    if (prev != null) return prev.position + 1024;
    if (next != null) return next.position - 1024;
    return 1024;
  }

  Future<void> moveCard(CardModel card, String columnId, int index) async {
    final backup = card;
    final pos = positionAt(columnId, index, card.id);
    final i = cards.indexWhere((c) => c.id == card.id);
    if (i < 0) return;
    cards[i] = card.copyWith(columnId: columnId, position: pos); // otimista
    notifyListeners();
    try {
      _upsertCard(await repo.moveCard(access!, card.id, backup.version, columnId, pos));
      notifyListeners();
    } catch (e) {
      final j = cards.indexWhere((c) => c.id == card.id);
      if (j >= 0) cards[j] = backup;
      await _handleError(e);
      if (!_disposed) notifyListeners();
    }
  }

  // ------------------------------------------------------------------ tempo real (Item 4)
  void startRealtime() {
    _stopRealtime();
    final a = access;
    if (a == null) return;
    _rt = repo.connect(a, lastSeq: () => seq);
    _sub = _rt?.messages.listen(_onMessage);
  }

  /// Encerra a conexão em tempo real (ex.: app em segundo plano). [startRealtime] retoma com replay.
  void disconnect() {
    _stopRealtime();
    connStatus = 'off';
    online = 0;
    if (!_disposed) notifyListeners();
  }

  void _stopRealtime() {
    _sub?.cancel();
    _rt?.close();
    _sub = null;
    _rt = null;
  }

  void _onMessage(RealtimeMessage m) {
    switch (m.kind) {
      case 'status':
        connStatus = m.status ?? 'off';
        if (connStatus != 'on') online = 0;
      case 'presence':
        online = m.count ?? 0;
      case 'toast':
        notify?.call(m.text ?? '');
      case 'event':
        applyEvent(m.event!);
        return;
      case 'resync':
        reload();
        return;
      case 'revoked':
        revoked = true;
        connStatus = 'off';
        _stopRealtime();
    }
    if (!_disposed) notifyListeners();
  }

  /// Idempotente: ignora seq já visto; lacuna => recarrega o snapshot.
  void applyEvent(BoardEvent e) {
    if (e.seq <= seq) return;
    if (e.seq > seq + 1) {
      reload();
      return;
    }
    seq = e.seq;
    final d = e.data;
    switch (e.type) {
      case 'card.created' || 'card.updated' || 'card.moved':
        _upsertCard(CardModel.fromJson(d['card'] as Map<String, dynamic>));
      case 'card.deleted':
        cards.removeWhere((c) => c.id == d['id']);
      case 'column.created' || 'column.updated':
        _upsertColumn(BoardColumn.fromJson(d['column'] as Map<String, dynamic>));
      case 'column.deleted':
        columns.removeWhere((c) => c.id == d['id']);
      case 'board.updated':
        board = Board.fromJson(d['board'] as Map<String, dynamic>);
      case 'import.progress':
        final j = ImportJob.fromEvent(d);
        if (j.done) {
          _importFinished(j);
          return;
        }
        importJob = j;
    }
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopRealtime();
    super.dispose();
  }
}
