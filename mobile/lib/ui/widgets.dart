import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme.dart';

/// Marca do TaskStream: asterisco de 8 pontas.
class LogoMark extends StatelessWidget {
  final double size;
  final Color color;
  const LogoMark({super.key, this.size = 28, required this.color});
  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _LogoPainter(color));
}

class _LogoPainter extends CustomPainter {
  final Color color;
  _LogoPainter(this.color);
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = color
      ..strokeWidth = s.width * 0.11
      ..strokeCap = StrokeCap.round;
    final c = s.center(Offset.zero);
    for (var i = 0; i < 4; i++) {
      final a = i * math.pi / 4;
      final r = s.width * (i.isEven ? 0.48 : 0.36);
      final d = Offset(math.cos(a), math.sin(a)) * r;
      canvas.drawLine(c - d, c + d, p);
    }
  }

  @override
  bool shouldRepaint(_LogoPainter o) => o.color != color;
}

class Brand extends StatelessWidget {
  final VoidCallback? onTap;
  const Brand({super.key, this.onTap});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        LogoMark(color: p.dark ? Colors.white : TS.purple),
        const SizedBox(width: 8),
        Text('TaskStream', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: p.dark ? Colors.white : TS.purple)),
      ]),
    );
  }
}

/// Margem lateral única da tela: logo, título, colunas, busca e ícones começam/terminam na mesma linha.
double gutterOf(BuildContext context) => MediaQuery.sizeOf(context).width < 560 ? 20 : 28;

/// Barra superior arredondada do design.
/// [iconInset]: a barra termina num IconButton (o desenho do ícone fica 11 px para dentro do botão); compensa para
/// o ícone alinhar com a borda direita do conteúdo abaixo.
class TopBar extends StatelessWidget {
  final List<Widget> children;
  final bool iconInset;

  /// Páginas do site: o conteúdo da barra fica na mesma coluna centralizada do corpo (em 16:9 a logo e o menu
  /// não ficam mais colados nas bordas enquanto o texto da página está no centro).
  final double? maxContentWidth;
  const TopBar({super.key, required this.children, this.iconInset = false, this.maxContentWidth});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final g = gutterOf(context) - 12; // 12 = margem externa da barra
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      constraints: const BoxConstraints(minHeight: 68),
      padding: EdgeInsets.fromLTRB(g, 10, iconInset ? (g - 11).clamp(0.0, g) : g, 10),
      decoration: BoxDecoration(
        color: p.bar,
        borderRadius: BorderRadius.circular(12),
        boxShadow: p.dark ? null : [BoxShadow(color: Colors.black.withOpacity(0.06), blurRadius: 12, offset: const Offset(0, 2))],
      ),
      child: maxContentWidth == null
          ? Row(children: children)
          : Center(child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxContentWidth!), child: Row(children: children))),
    );
  }
}

class BarIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  const BarIcon(this.icon, this.tooltip, this.onPressed, {super.key});
  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, color: Palette.of(context).accent, size: 26),
      );
}

/// Botão cheio: roxo no claro, cinza no escuro (como no design).
class PrimaryButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool expand;
  const PrimaryButton(this.label, this.onPressed, {super.key, this.expand = false});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final b = ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        elevation: 0,
        backgroundColor: p.dark ? const Color(0xFF3B3C40) : TS.purple,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        textStyle: const TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.w500, fontSize: 13),
      ),
      child: Text(label),
    );
    return expand ? SizedBox(width: double.infinity, child: b) : b;
  }
}

class OutlineBtn extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool expand;
  const OutlineBtn(this.label, this.onPressed, {super.key, this.expand = false});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final b = OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: p.dark ? Colors.white : TS.purple,
        side: BorderSide(color: p.dark ? const Color(0xFF55565A) : TS.purple, width: 1.5),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        textStyle: const TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.w500, fontSize: 13),
      ),
      child: Text(label),
    );
    return expand ? SizedBox(width: double.infinity, child: b) : b;
  }
}

InputDecoration fieldDecoration(BuildContext context, String hint, {Widget? suffix}) {
  final p = Palette.of(context);
  final border = OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: p.dark ? Colors.transparent : p.border));
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: p.muted, fontSize: 13),
    filled: true,
    fillColor: p.dark ? p.field : Colors.white,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    border: border,
    enabledBorder: border,
    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: p.accent, width: 1.5)),
    suffixIcon: suffix,
  );
}

/// Diálogo no estilo do design: cartão claro/escuro, título central.
class StyledDialog extends StatelessWidget {
  final String title;
  final List<Widget> children;
  final double width;
  const StyledDialog({super.key, required this.title, required this.children, this.width = 340});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Dialog(
      backgroundColor: p.bar,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500, color: p.text)),
            const SizedBox(height: 14),
            ...children,
          ]),
        ),
      ),
    );
  }
}

void showToast(BuildContext context, String msg, {bool error = false, String? actionLabel, VoidCallback? onAction}) {
  final m = ScaffoldMessenger.maybeOf(context);
  m?.hideCurrentSnackBar();
  m?.showSnackBar(SnackBar(
    content: Text(msg),
    backgroundColor: error ? TS.danger : const Color(0xFF2B2B33),
    duration: Duration(seconds: onAction != null ? 5 : 3),
    action: onAction == null ? null : SnackBarAction(label: actionLabel ?? 'Desfazer', textColor: TS.purpleLight, onPressed: onAction),
    margin: const EdgeInsets.all(16),
  ));
}
