/// Modelos do TaskStream (espelham os schemas do openapi.yaml).
class Board {
  final String id;
  final String title;
  final int version;
  const Board({required this.id, required this.title, required this.version});
  factory Board.fromJson(Map<String, dynamic> j) => Board(id: j['id'] as String, title: j['title'] as String, version: (j['version'] as num).toInt());
}

class BoardColumn {
  final String id;
  final String title;
  final double position;
  final int? wipLimit;
  final int version;
  const BoardColumn({required this.id, required this.title, required this.position, this.wipLimit, required this.version});
  factory BoardColumn.fromJson(Map<String, dynamic> j) => BoardColumn(
        id: j['id'] as String,
        title: j['title'] as String,
        position: (j['position'] as num).toDouble(),
        wipLimit: (j['wip_limit'] as num?)?.toInt(),
        version: (j['version'] as num).toInt(),
      );
}

/// Etiqueta do quadro (Item 5: chega pela importação do Trello).
class Label {
  final String id;
  final String name;
  final int color; // ARGB
  const Label({required this.id, required this.name, required this.color});
  factory Label.fromJson(Map<String, dynamic> j) {
    final hex = (j['color'] as String? ?? '#B6BBBF').replaceFirst('#', '');
    return Label(id: j['id'] as String, name: j['name'] as String, color: 0xFF000000 | (int.tryParse(hex, radix: 16) ?? 0xB6BBBF));
  }
}

class CardModel {
  final String id;
  final String columnId;
  final String? cardKey;
  final String title;
  final String description;
  final double position;
  final DateTime? dueAt;
  final int version;
  final List<String> labelIds;
  const CardModel({
    required this.id,
    required this.columnId,
    this.cardKey,
    required this.title,
    this.description = '',
    required this.position,
    this.dueAt,
    required this.version,
    this.labelIds = const [],
  });
  factory CardModel.fromJson(Map<String, dynamic> j) => CardModel(
        id: j['id'] as String,
        columnId: j['column_id'] as String,
        cardKey: j['card_key'] as String?,
        title: j['title'] as String,
        description: (j['description'] as String?) ?? '',
        position: (j['position'] as num).toDouble(),
        dueAt: j['due_at'] == null ? null : DateTime.parse(j['due_at'] as String).toLocal(),
        version: (j['version'] as num).toInt(),
        labelIds: ((j['label_ids'] as List?) ?? const []).cast<String>(),
      );
  CardModel copyWith({String? columnId, double? position, int? version}) => CardModel(
        id: id,
        columnId: columnId ?? this.columnId,
        cardKey: cardKey,
        title: title,
        description: description,
        position: position ?? this.position,
        dueAt: dueAt,
        version: version ?? this.version,
        labelIds: labelIds,
      );
}

class Snapshot {
  final Board board;
  final List<BoardColumn> columns;
  final List<CardModel> cards;
  final List<Label> labels;
  const Snapshot(this.board, this.columns, this.cards, [this.labels = const []]);
  factory Snapshot.fromJson(Map<String, dynamic> j) => Snapshot(
        Board.fromJson(j['board'] as Map<String, dynamic>),
        (j['columns'] as List).map((e) => BoardColumn.fromJson(e as Map<String, dynamic>)).toList(),
        (j['cards'] as List).map((e) => CardModel.fromJson(e as Map<String, dynamic>)).toList(),
        ((j['labels'] as List?) ?? const []).map((e) => Label.fromJson(e as Map<String, dynamic>)).toList(),
      );
}

enum Role { editor, viewer }

class Session {
  final String boardId;
  final Role role;
  final int seq;
  final Snapshot snapshot;
  const Session(this.boardId, this.role, this.seq, this.snapshot);
  factory Session.fromJson(Map<String, dynamic> j) => Session(
        j['board_id'] as String,
        j['role'] == 'viewer' ? Role.viewer : Role.editor,
        (j['seq'] as num).toInt(),
        Snapshot.fromJson(j['snapshot'] as Map<String, dynamic>),
      );
}

class CreatedBoard {
  final Board board;
  final String token;
  final String adminToken;
  final String editorUrl;
  const CreatedBoard(this.board, this.token, this.adminToken, this.editorUrl);
}

/// Link secundário de compartilhamento (Item 4).
class ShareLink {
  final String id;
  final String? label;
  final DateTime createdAt;
  final bool revoked;
  const ShareLink({required this.id, this.label, required this.createdAt, required this.revoked});
  factory ShareLink.fromJson(Map<String, dynamic> j) => ShareLink(
        id: j['id'] as String,
        label: j['label'] as String?,
        createdAt: DateTime.parse(j['created_at'] as String).toLocal(),
        revoked: j['revoked_at'] != null,
      );
}

class CreatedLink {
  final ShareLink link;
  final String url;
  const CreatedLink(this.link, this.url);
}

/// Evento do quadro (envelope do WebSocket - Item 4).
class BoardEvent {
  final int seq;
  final String type;
  final String actor;
  final Map<String, dynamic> data;
  final String? origin;
  const BoardEvent({required this.seq, required this.type, required this.actor, required this.data, this.origin});
  factory BoardEvent.fromJson(Map<String, dynamic> j) {
    final data = (j['data'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    return BoardEvent(
      seq: (j['seq'] as num).toInt(),
      type: j['type'] as String,
      actor: ((j['actor'] as Map?)?['label'] as String?) ?? 'Alguém',
      data: data,
      origin: data['origin'] as String?,
    );
  }
}

/// Para onde o app aponta um quadro: token da URL + id resolvido pela sessão.
class Access {
  final String token;
  final String boardId;
  const Access(this.token, this.boardId);
}

class ApiException implements Exception {
  final int status;
  final String message;
  const ApiException(this.status, this.message);
  bool get isConflict => status == 409;
  bool get isUnauthorized => status == 401;
  @override
  String toString() => message;
}

// ---------------------------------------------------------------- Item 5: integrações

/// Job de importação (import_jobs). Progresso chega pelo WebSocket (import.progress).
class ImportJob {
  final String id;
  final String status; // queued | running | completed | failed
  final int percent;
  final Map<String, int> stats;
  final String? error;
  const ImportJob({required this.id, required this.status, this.percent = 0, this.stats = const {}, this.error});
  bool get done => status == 'completed' || status == 'failed';
  int stat(String k) => stats[k] ?? 0;
  static Map<String, int> _stats(Object? m) => ((m as Map?) ?? const {}).map((k, v) => MapEntry(k as String, (v as num).toInt()));
  factory ImportJob.fromJson(Map<String, dynamic> j) => ImportJob(
        id: j['id'] as String,
        status: j['status'] as String,
        percent: j['status'] == 'completed' || j['status'] == 'failed' ? 100 : 0,
        stats: _stats(j['stats']),
        error: j['error_summary'] as String?,
      );

  /// A partir do evento import.progress.
  factory ImportJob.fromEvent(Map<String, dynamic> d) => ImportJob(
        id: d['job_id'] as String,
        status: d['status'] as String? ?? 'running',
        percent: (d['percent'] as num?)?.toInt() ?? 0,
        stats: _stats(d['stats']),
        error: (d['error'] as String?)?.isEmpty == true ? null : d['error'] as String?,
      );
}

/// Token da CLI (RF11). O valor só existe na resposta de criação.
class CliToken {
  final String id;
  final String name;
  final DateTime? lastUsedAt;
  final bool revoked;
  const CliToken({required this.id, required this.name, this.lastUsedAt, required this.revoked});
  factory CliToken.fromJson(Map<String, dynamic> j) => CliToken(
        id: j['id'] as String,
        name: j['name'] as String,
        lastUsedAt: j['last_used_at'] == null ? null : DateTime.parse(j['last_used_at'] as String).toLocal(),
        revoked: j['revoked_at'] != null,
      );
}

/// Resultado de "conectar GitHub": URL do webhook e segredo (exibidos uma vez).
class GitHubSetup {
  final String integrationId;
  final String webhookUrl;
  final String secret;
  const GitHubSetup(this.integrationId, this.webhookUrl, this.secret);
}
