import 'package:flutter/material.dart';

/// Identidade visual do TaskStream (roxo + Poppins, claro e escuro), conforme o design.
class TS {
  static const purple = Color(0xFF7A2BE0);
  static const purpleLight = Color(0xFFA06AF0);
  static const danger = Color(0xFFC9372C);
}

class Palette {
  final Color bg, bar, panel, border, text, muted, accent, field, onAccent;
  final bool dark;
  const Palette._(this.bg, this.bar, this.panel, this.border, this.text, this.muted, this.accent, this.field, this.onAccent, this.dark);

  static const light = Palette._(
    Color(0xFFFAFAFB),
    Colors.white,
    Colors.white,
    Color(0xFFE6E6EC),
    Color(0xFF2B2B33),
    Color(0xFF7C7C88),
    TS.purple,
    Colors.white,
    Colors.white,
    false,
  );
  static const darkP = Palette._(
    Color(0xFF1C1C1E),
    Color(0xFF38393C),
    Color(0xFF343538),
    Color(0xFF45464A),
    Color(0xFFF2F2F5),
    Color(0xFFA9A9B3),
    TS.purpleLight,
    Color(0xFF3B3C40),
    Color(0xFF1C1C1E),
    true,
  );

  static Palette of(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? darkP : light;

  /// Cor do "chip" de status. Os 4 nomes padrão têm cor própria; os demais recebem uma da paleta.
  (Color bg, Color fg) chip(String status, int index) {
    final k = status.toLowerCase().replaceAll(' ', '');
    final map = <String, int>{'backlog': 0, 'todo': 1, 'inprogress': 2, 'done': 3};
    final i = map[k] ?? (index % 4);
    const l = [
      (Color(0xFFEDE7F9), Color(0xFF5B3FA0)),
      (Color(0xFFF0E8FD), Color(0xFF7A3FD0)),
      (Color(0xFFE3EEFF), Color(0xFF2A6BC4)),
      (Color(0xFFE2F4E7), Color(0xFF2E7D4F)),
    ];
    const d = [
      (Color(0xFF3F3A52), Color(0xFFC9B8F0)),
      (Color(0xFF433856), Color(0xFFD2B6FA)),
      (Color(0xFF2F3E55), Color(0xFF9CC4FA)),
      (Color(0xFF2C4A38), Color(0xFF8AD6A5)),
    ];
    return (dark ? d : l)[i];
  }
}

ThemeData buildTheme(Brightness b) {
  final p = b == Brightness.dark ? Palette.darkP : Palette.light;
  return ThemeData(
    useMaterial3: true,
    brightness: b,
    fontFamily: 'Poppins',
    scaffoldBackgroundColor: p.bg,
    colorScheme: ColorScheme.fromSeed(seedColor: TS.purple, brightness: b).copyWith(primary: p.accent, surface: p.panel),
    dialogBackgroundColor: p.bar,
    textTheme: Typography.material2021().black.apply(fontFamily: 'Poppins', bodyColor: p.text, displayColor: p.text),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: Color(0xFF2B2B33),
      contentTextStyle: TextStyle(fontFamily: 'Poppins', color: Colors.white),
    ),
  );
}

/// Formato de data do design: mm/dd/yyyy.
/// dd/mm/aaaa (padrão brasileiro; o mm/dd do design confundia prazos - teste de usabilidade, Item 6).
String fmtDate(DateTime d) => '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year.toString().padLeft(4, '0')}';

/// Relógio do app (substituível nos testes para capturas determinísticas).
DateTime Function() clock = DateTime.now;

/// Situação do prazo de uma task (rodada de UX): atrasada, hoje, amanhã ou em até 2 dias. Null = sem destaque.
(String label, bool late)? dueStatus(DateTime due) {
  final n = clock();
  final today = DateTime(n.year, n.month, n.day);
  final d = due.toLocal();
  final days = DateTime(d.year, d.month, d.day).difference(today).inDays;
  if (days < 0) return (days == -1 ? 'Atrasada 1 dia' : 'Atrasada ${-days} dias', true);
  if (days == 0) return ('Vence hoje', false);
  if (days == 1) return ('Vence amanhã', false);
  if (days == 2) return ('Em 2 dias', false);
  return null;
}
