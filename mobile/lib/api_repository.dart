import 'dart:convert';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'models.dart';
import 'realtime_client.dart';
import 'repository.dart';

/// Cliente da API Go (openapi.yaml): X-Board-Token, If-Match, Idempotency-Key, erros RFC 7807.
class ApiRepository implements BoardRepository {
  final String baseUrl; // ex.: http://localhost:8086
  final http.Client _http;
  final String Function() actorName;
  final String clientId;
  final _rnd = Random.secure();

  ApiRepository(this.baseUrl, {http.Client? client, String Function()? actorName, String? clientId})
      : _http = client ?? http.Client(),
        actorName = actorName ?? (() => ''),
        clientId = clientId ?? _randomId();

  static String _randomId() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  String _key() => List.generate(16, (_) => _rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  Uri _u(String path) => Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/api/v1$path');

  Map<String, String> _headers({String? token, Map<String, String>? extra, bool json = true}) => {
        if (json) 'Content-Type': 'application/json',
        if (token != null) 'X-Board-Token': token,
        'X-Client-Id': clientId,
        if (actorName().isNotEmpty) 'X-Actor': Uri.encodeComponent(actorName()),
        ...?extra,
      };

  Future<Map<String, dynamic>?> _send(String method, String path, {String? token, Object? body, Map<String, String>? extra}) async {
    final req = http.Request(method, _u(path))..headers.addAll(_headers(token: token, extra: extra));
    if (body != null) req.body = jsonEncode(body);
    final http.Response res;
    try {
      res = await http.Response.fromStream(await _http.send(req).timeout(const Duration(seconds: 15)));
    } on ApiException {
      rethrow;
    } catch (_) {
      throw const ApiException(0, 'Não foi possível conectar ao servidor.');
    }
    if (res.statusCode == 204 || res.body.isEmpty) {
      if (res.statusCode >= 400) throw ApiException(res.statusCode, 'Erro ${res.statusCode}');
      return null;
    }
    Map<String, dynamic>? data;
    try {
      String text;
      try {
        text = utf8.decode(res.bodyBytes);
      } on FormatException {
        text = res.body; // servidor sem charset declarado
      }
      data = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      data = null;
    }
    if (res.statusCode >= 400) {
      throw ApiException(res.statusCode, (data?['detail'] ?? data?['title'] ?? 'Erro ${res.statusCode}') as String);
    }
    return data;
  }

  Map<String, String> _ifMatch(int v) => {'If-Match': '"$v"'};

  @override
  Future<CreatedBoard> createBoard(String title) async {
    final j = (await _send('POST', '/boards', body: {'title': title.trim()}, extra: {'Idempotency-Key': _key()}))!;
    final url = j['editor_url'] as String;
    return CreatedBoard(Board.fromJson(j['board'] as Map<String, dynamic>), url.substring(url.lastIndexOf('/') + 1), j['admin_token'] as String, url);
  }

  @override
  Future<Session> openSession(String token) async => Session.fromJson((await _send('GET', '/session', token: token))!);

  @override
  Future<Board> renameBoard(Access a, String title, int version) async =>
      Board.fromJson((await _send('PATCH', '/boards/${a.boardId}', token: a.token, body: {'title': title}, extra: _ifMatch(version)))!);

  @override
  Future<BoardColumn> createColumn(Access a, String title) async =>
      BoardColumn.fromJson((await _send('POST', '/boards/${a.boardId}/columns', token: a.token, body: {'title': title}, extra: {'Idempotency-Key': _key()}))!);

  @override
  Future<BoardColumn> patchColumn(Access a, String id, int version, {String? title, int? wipLimit, bool clearWip = false}) async {
    final body = <String, Object?>{if (title != null) 'title': title, if (clearWip) 'wip_limit': null else if (wipLimit != null) 'wip_limit': wipLimit};
    return BoardColumn.fromJson((await _send('PATCH', '/boards/${a.boardId}/columns/$id', token: a.token, body: body, extra: _ifMatch(version)))!);
  }

  @override
  Future<void> deleteColumn(Access a, String id) => _send('DELETE', '/boards/${a.boardId}/columns/$id', token: a.token);

  @override
  Future<CardModel> createCard(Access a, {required String columnId, required String title, String description = '', DateTime? due}) async {
    final body = <String, Object?>{
      'column_id': columnId,
      'title': title.trim(),
      if (description.isNotEmpty) 'description': description,
      if (due != null) 'due_at': due.toUtc().toIso8601String()
    };
    return CardModel.fromJson((await _send('POST', '/boards/${a.boardId}/cards', token: a.token, body: body, extra: {'Idempotency-Key': _key()}))!);
  }

  @override
  Future<CardModel> patchCard(Access a, String id, int version, {String? title, String? description, DateTime? due, bool clearDue = false}) async {
    final body = <String, Object?>{
      if (title != null) 'title': title,
      if (description != null) 'description': description,
      if (clearDue) 'due_at': null else if (due != null) 'due_at': due.toUtc().toIso8601String(),
    };
    return CardModel.fromJson((await _send('PATCH', '/boards/${a.boardId}/cards/$id', token: a.token, body: body, extra: _ifMatch(version)))!);
  }

  @override
  Future<CardModel> moveCard(Access a, String id, int version, String columnId, double position) async => CardModel.fromJson(
      (await _send('POST', '/boards/${a.boardId}/cards/$id/move', token: a.token, body: {'column_id': columnId, 'position': position, 'version': version}))!);

  @override
  Future<void> deleteCard(Access a, String id) => _send('DELETE', '/boards/${a.boardId}/cards/$id', token: a.token);

  // ---- compartilhamento (somente administrador: X-Admin-Token)
  Future<List<ShareLink>> _links(Access a, String admin) async {
    final req = http.Request('GET', _u('/boards/${a.boardId}/links'))..headers.addAll(_headers(token: a.token, extra: {'X-Admin-Token': admin}));
    final res = await _sendRaw(req);
    return (jsonDecode(res) as List).map((e) => ShareLink.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<String> _sendRaw(http.Request req) async {
    final http.Response res;
    try {
      res = await http.Response.fromStream(await _http.send(req).timeout(const Duration(seconds: 15)));
    } catch (_) {
      throw const ApiException(0, 'Não foi possível conectar ao servidor.');
    }
    String text;
    try {
      text = utf8.decode(res.bodyBytes);
    } on FormatException {
      text = res.body;
    }
    if (res.statusCode >= 400) {
      String msg = 'Erro ${res.statusCode}';
      try {
        final d = jsonDecode(text) as Map<String, dynamic>;
        msg = (d['detail'] ?? d['title'] ?? msg) as String;
      } catch (_) {}
      throw ApiException(res.statusCode, msg);
    }
    return text;
  }

  @override
  Future<List<ShareLink>> listLinks(Access a, String adminToken) => _links(a, adminToken);

  @override
  Future<CreatedLink> createLink(Access a, String adminToken, String label) async {
    final j = (await _send('POST', '/boards/${a.boardId}/links',
        token: a.token, body: {'role': 'viewer', if (label.isNotEmpty) 'label': label}, extra: {'X-Admin-Token': adminToken}))!;
    return CreatedLink(ShareLink.fromJson(j['link'] as Map<String, dynamic>), j['url'] as String);
  }

  @override
  Future<void> revokeLink(Access a, String adminToken, String linkId) =>
      _send('DELETE', '/boards/${a.boardId}/links/$linkId', token: a.token, extra: {'X-Admin-Token': adminToken});

  // ---- integrações (Item 5)
  @override
  Future<ImportJob> importTrello(Access a, {String? exportJson, String? trelloBoard, String? apiKey, String? apiToken}) async {
    final Object body;
    if (exportJson != null) {
      final Object? parsed;
      try {
        parsed = jsonDecode(exportJson);
      } on FormatException {
        throw const ApiException(422, 'O arquivo não é um JSON válido. Exporte pelo Trello em Menu > Imprimir, exportar e compartilhar > Exportar como JSON.');
      }
      body = {'source': 'export', 'export': parsed};
    } else {
      body = {'source': 'api', 'trello_board_id': trelloBoard ?? '', 'api_key': apiKey ?? '', 'token': apiToken ?? ''};
    }
    return ImportJob.fromJson((await _send('POST', '/boards/${a.boardId}/imports/trello', token: a.token, body: body, extra: {'Idempotency-Key': _key()}))!);
  }

  @override
  Future<ImportJob> importStatus(Access a, String jobId) async =>
      ImportJob.fromJson((await _send('GET', '/boards/${a.boardId}/imports/$jobId', token: a.token))!);

  @override
  Future<List<CliToken>> listCliTokens(Access a, String adminToken) async {
    final req = http.Request('GET', _u('/boards/${a.boardId}/cli-tokens'))..headers.addAll(_headers(token: a.token, extra: {'X-Admin-Token': adminToken}));
    return (jsonDecode(await _sendRaw(req)) as List).map((e) => CliToken.fromJson(e as Map<String, dynamic>)).toList();
  }

  @override
  Future<(CliToken, String)> createCliToken(Access a, String adminToken, String name) async {
    final j = (await _send('POST', '/boards/${a.boardId}/cli-tokens', token: a.token, body: {'name': name}, extra: {'X-Admin-Token': adminToken}))!;
    return (CliToken.fromJson(j), j['token'] as String);
  }

  @override
  Future<void> revokeCliToken(Access a, String adminToken, String id) =>
      _send('DELETE', '/boards/${a.boardId}/cli-tokens/$id', token: a.token, extra: {'X-Admin-Token': adminToken});

  @override
  Future<GitHubSetup> connectGitHub(Access a, String adminToken, {required String openedColumnId, required String mergedColumnId}) async {
    final adm = {'X-Admin-Token': adminToken};
    final j = (await _send('POST', '/boards/${a.boardId}/integrations/github', token: a.token, extra: adm))!;
    final id = (j['integration'] as Map<String, dynamic>)['id'] as String;
    for (final (trigger, col) in [('github.pull_request.opened', openedColumnId), ('github.pull_request.closed', mergedColumnId)]) {
      await _send('POST', '/boards/${a.boardId}/automation-rules',
          token: a.token, extra: adm, body: {'integration_id': id, 'trigger_event': trigger, 'match_pattern': r'TS-\d+', 'target_column_id': col});
    }
    return GitHubSetup(id, j['webhook_url'] as String, j['secret'] as String);
  }

  // ---- tempo real
  @override
  RealtimeConnection? connect(Access a, {required int Function() lastSeq}) {
    final base = Uri.parse(baseUrl.replaceAll(RegExp(r'/+$'), ''));
    final uri = base.replace(scheme: base.scheme == 'https' ? 'wss' : 'ws', path: '/api/v1/boards/${a.boardId}/ws');
    return RealtimeClient(uri: uri, token: a.token, clientId: clientId, lastSeq: lastSeq);
  }
}
