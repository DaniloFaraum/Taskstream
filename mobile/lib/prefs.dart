import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Dados que ficam SÓ no dispositivo (RF04/RF05): quadros recentes, favoritos, tema e tokens de admin.
class RecentBoard {
  final String token;
  final String title;
  final bool viewer;
  const RecentBoard(this.token, this.title, this.viewer);
}

class Prefs {
  final SharedPreferences _p;
  Prefs(this._p);

  static Future<Prefs> load() async => Prefs(await SharedPreferences.getInstance());

  List<RecentBoard> get recents {
    try {
      final l = jsonDecode(_p.getString('recents') ?? '[]') as List;
      return l.map((e) => RecentBoard(e['t'] as String, e['n'] as String, e['v'] == true)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> remember(String token, String title, {bool viewer = false}) {
    final l = recents.where((b) => b.token != token).toList()..insert(0, RecentBoard(token, title, viewer));
    return _p.setString('recents', jsonEncode(l.take(30).map((b) => {'t': b.token, 'n': b.title, 'v': b.viewer}).toList()));
  }

  /// Tira o quadro da lista de recentes (e dos favoritos) deste dispositivo.
  Future<void> forget(String token) async {
    await _p.setString('recents', jsonEncode(recents.where((b) => b.token != token).map((b) => {'t': b.token, 'n': b.title, 'v': b.viewer}).toList()));
    final f = favorites..remove(token);
    await _p.setStringList('favorites', f.toList());
  }

  /// Volta a lista de recentes a um estado anterior ("Desfazer").
  Future<void> restoreRecents(List<RecentBoard> l) => _p.setString('recents', jsonEncode(l.map((b) => {'t': b.token, 'n': b.title, 'v': b.viewer}).toList()));

  Set<String> get favorites => (_p.getStringList('favorites') ?? []).toSet();
  Future<void> toggleFavorite(String token) {
    final f = favorites;
    f.contains(token) ? f.remove(token) : f.add(token);
    return _p.setStringList('favorites', f.toList());
  }

  bool get dark => _p.getBool('dark') ?? false;
  Future<void> setDark(bool v) => _p.setBool('dark', v);

  String? adminToken(String boardToken) => _p.getString('admin_$boardToken');
  Future<void> setAdminToken(String boardToken, String admin) => _p.setString('admin_$boardToken', admin);

  String get actorName => _p.getString('actor') ?? '';
  Future<void> setActorName(String v) => _p.setString('actor', v);
}
