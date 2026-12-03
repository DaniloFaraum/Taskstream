import 'package:flutter/material.dart';
import '../theme.dart';
import 'nav.dart';
import 'widgets.dart';

/// "Ops... Você não deveria estar aqui!" (link inválido, revogado ou rota inexistente).
class NotFoundPage extends StatelessWidget {
  const NotFoundPage({super.key});

  void _home(BuildContext c) => Navigator.of(c).pushNamedAndRemoveUntil('/', (_) => false);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      backgroundColor: p.dark ? Colors.black : p.bg,
      body: SafeArea(
        child: Column(children: [
          const SiteBar(),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text('Ops... Você não deveria estar aqui! Volte para a página inicial',
                      key: const Key('not-found-title'), textAlign: TextAlign.center, style: TextStyle(fontSize: 20, color: p.muted)),
                  const SizedBox(height: 22),
                  Container(
                    width: 340,
                    padding: const EdgeInsets.all(22),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10)),
                    child: Column(children: [
                      const _Mascot(),
                      const SizedBox(height: 18),
                      PrimaryButton('Voltar para a Página Inicial', () => _home(context), expand: true),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Ilustração simples (o mascote do design não faz parte dos arquivos do projeto).
class _Mascot extends StatelessWidget {
  const _Mascot();
  @override
  Widget build(BuildContext context) => SizedBox(
        height: 190,
        child: Stack(alignment: Alignment.center, children: [
          const Positioned(right: 10, top: 20, child: Icon(Icons.desktop_windows_outlined, size: 120, color: Color(0xFF9A9AA6))),
          Positioned(
            left: 14,
            bottom: 10,
            child: Container(
              width: 96,
              height: 96,
              decoration: const BoxDecoration(color: Color(0xFFE0473C), shape: BoxShape.circle),
              child: const Icon(Icons.sentiment_very_dissatisfied_rounded, size: 64, color: Colors.white),
            ),
          ),
          const Positioned(left: 40, top: 8, child: LogoMark(size: 34, color: TS.purple)),
        ]),
      );
}
