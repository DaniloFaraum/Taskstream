import 'models.dart';

/// Fronteira entre a UI e os dados. Itens 3/4/5 usam [ApiRepository] (Go + PostgreSQL);
/// o protótipo do Item 2 usa [MockRepository].
abstract class BoardRepository {
  Future<CreatedBoard> createBoard(String title);
  Future<Session> openSession(String token);
  Future<Board> renameBoard(Access a, String title, int version);

  Future<BoardColumn> createColumn(Access a, String title);
  Future<BoardColumn> patchColumn(Access a, String id, int version, {String? title, int? wipLimit, bool clearWip = false});
  Future<void> deleteColumn(Access a, String id);

  Future<CardModel> createCard(Access a, {required String columnId, required String title, String description = '', DateTime? due});
  Future<CardModel> patchCard(Access a, String id, int version, {String? title, String? description, DateTime? due, bool clearDue = false});
  Future<CardModel> moveCard(Access a, String id, int version, String columnId, double position);
  Future<void> deleteCard(Access a, String id);

  // ---- compartilhamento (Item 4)
  Future<List<ShareLink>> listLinks(Access a, String adminToken);
  Future<CreatedLink> createLink(Access a, String adminToken, String label);
  Future<void> revokeLink(Access a, String adminToken, String linkId);

  // ---- integrações (Item 5)
  /// Importa um quadro do Trello: [exportJson] (arquivo exportado) OU [trelloBoard] + [apiKey] + [apiToken].
  Future<ImportJob> importTrello(Access a, {String? exportJson, String? trelloBoard, String? apiKey, String? apiToken});
  Future<ImportJob> importStatus(Access a, String jobId);
  Future<List<CliToken>> listCliTokens(Access a, String adminToken);
  Future<(CliToken, String)> createCliToken(Access a, String adminToken, String name);
  Future<void> revokeCliToken(Access a, String adminToken, String id);

  /// Conecta o GitHub e cria as regras padrão (PR aberto -> [openedColumnId]; merge -> [mergedColumnId]).
  Future<GitHubSetup> connectGitHub(Access a, String adminToken, {required String openedColumnId, required String mergedColumnId});

  /// Eventos em tempo real; vazio quando o item não tem WebSocket.
  RealtimeConnection? connect(Access a, {required int Function() lastSeq});
}

/// Conexão em tempo real (Item 4). Implementada por RealtimeClient.
abstract class RealtimeConnection {
  Stream<RealtimeMessage> get messages;

  /// Reenvia o hello com o último seq aplicado (usado após recarregar o snapshot).
  void resubscribe();
  void close();
}

class RealtimeMessage {
  final String kind; // status | event | toast | presence | resync | revoked
  final String? status;
  final BoardEvent? event;
  final String? text;
  final int? count;
  const RealtimeMessage._(this.kind, {this.status, this.event, this.text, this.count});
  const RealtimeMessage.status(String s) : this._('status', status: s);
  RealtimeMessage.event(BoardEvent e) : this._('event', event: e);
  const RealtimeMessage.toast(String t) : this._('toast', text: t);
  const RealtimeMessage.presence(int n) : this._('presence', count: n);
  const RealtimeMessage.resync() : this._('resync');
  const RealtimeMessage.revoked() : this._('revoked');
}
