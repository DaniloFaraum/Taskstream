import 'dart:async';
import 'dart:convert';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'models.dart';
import 'repository.dart';

/// Cliente WebSocket do quadro (protocolo da Entrega 1): auth -> hello(last_seq) -> eventos.
/// Reconecta com backoff e sempre pede só o que faltou (replay); 4401 = acesso revogado.
const _control = {'auth_ok', 'toast', 'presence', 'resync_required', 'pong'};

class RealtimeClient implements RealtimeConnection {
  final Uri uri;
  final String token;
  final String clientId;
  final int Function() lastSeq;
  final _ctl = StreamController<RealtimeMessage>();
  WebSocketChannel? _ch;
  Timer? _retry;
  Timer? _ping;
  int _tries = 0;
  bool _closed = false;

  RealtimeClient({required this.uri, required this.token, required this.clientId, required this.lastSeq}) {
    _connect();
  }

  @override
  Stream<RealtimeMessage> get messages => _ctl.stream;

  void _emit(RealtimeMessage m) {
    if (!_ctl.isClosed) _ctl.add(m);
  }

  void _connect() {
    if (_closed) return;
    _emit(const RealtimeMessage.status('connecting'));
    final ch = WebSocketChannel.connect(uri);
    _ch = ch;
    ch.sink.add(jsonEncode({'type': 'auth', 'token': token, 'client_id': clientId}));
    ch.stream.listen(
      (data) => _onData(data as String),
      onDone: () => _onClosed(ch),
      onError: (_) => _onClosed(ch),
      cancelOnError: true,
    );
  }

  void _send(Map<String, Object?> m) {
    try {
      _ch?.sink.add(jsonEncode(m));
    } catch (_) {}
  }

  @override
  void resubscribe() => _send({'type': 'hello', 'last_seq': lastSeq()});

  void _onData(String text) {
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final type = m['type'] as String?;
    // Mensagens de controle também podem carregar seq; o envelope de evento é o que NÃO é controle.
    if (m['seq'] != null && !_control.contains(type)) {
      _emit(RealtimeMessage.event(BoardEvent.fromJson(m)));
      return;
    }
    switch (type) {
      case 'auth_ok':
        _tries = 0;
        _emit(const RealtimeMessage.status('on'));
        resubscribe();
        _ping?.cancel();
        _ping = Timer.periodic(const Duration(seconds: 25), (_) => _send({'type': 'ping'}));
      case 'toast':
        _emit(RealtimeMessage.toast(m['message'] as String? ?? ''));
      case 'presence':
        _emit(RealtimeMessage.presence((m['count'] as num?)?.toInt() ?? 0));
      case 'resync_required':
        _emit(const RealtimeMessage.resync());
    }
  }

  void _onClosed(WebSocketChannel ch) {
    if (_closed || !identical(ch, _ch)) return;
    _ping?.cancel();
    if (ch.closeCode == 4401) {
      _emit(const RealtimeMessage.revoked());
      close();
      return;
    }
    _emit(const RealtimeMessage.status('off'));
    _tries++;
    final secs = (0.5 * (1 << (_tries > 5 ? 5 : _tries))).clamp(0.5, 15.0);
    _retry = Timer(Duration(milliseconds: (secs * 1000).round()), _connect);
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _retry?.cancel();
    _ping?.cancel();
    try {
      _ch?.sink.close();
    } catch (_) {}
    _ctl.close();
  }
}
