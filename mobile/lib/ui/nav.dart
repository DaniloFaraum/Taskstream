import 'package:flutter/material.dart';
import '../theme.dart';
import 'widgets.dart';

/// Rotas das páginas institucionais (FAQ e Quem somos agora são páginas, não diálogos).
/// Largura máxima do conteúdo das páginas do site (barra, seções e rodapé usam a mesma).
const kSiteMaxWidth = 1120.0;

class SiteRoutes {
  static const home = '/';
  static const faq = '/faq';
  static const about = '/quem-somos';
}

void goTo(BuildContext context, String route) {
  if (ModalRoute.of(context)?.settings.name == route) return;
  if (route == SiteRoutes.home) {
    Navigator.of(context).pushNamedAndRemoveUntil(route, (_) => false);
  } else {
    Navigator.of(context).pushNamed(route);
  }
}

/// Barra do site (landing, FAQ, Quem somos, 404): marca, links com a página atual destacada e o botão de criar.
class SiteBar extends StatelessWidget {
  /// Rota atual ('' = nenhuma, ex.: 404).
  final String active;

  /// "Criar novo Quadro": na landing foca o campo; nas outras páginas volta para a landing já focando.
  final VoidCallback? onCreate;
  const SiteBar({super.key, this.active = '', this.onCreate});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final create = onCreate ?? () => Navigator.of(context).pushNamedAndRemoveUntil(SiteRoutes.home, (_) => false, arguments: 'create');
    final links = <(String, String)>[('Início', SiteRoutes.home), ('FAQ', SiteRoutes.faq), ('Quem somos', SiteRoutes.about)];
    return TopBar(iconInset: !wide, maxContentWidth: kSiteMaxWidth, children: [
      Brand(onTap: () => goTo(context, SiteRoutes.home)),
      const Spacer(),
      if (wide) ...[
        for (final (label, route) in links)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: TextButton(
              key: Key('nav-$route'),
              onPressed: () => goTo(context, route),
              style: TextButton.styleFrom(
                minimumSize: Size.zero,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                foregroundColor: p.text,
                backgroundColor: active == route ? p.accent.withOpacity(p.dark ? 0.18 : 0.08) : null,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: Text(label,
                  style: TextStyle(fontSize: 13, fontWeight: active == route ? FontWeight.w600 : FontWeight.w500, color: active == route ? p.accent : p.text)),
            ),
          ),
        const SizedBox(width: 12),
        PrimaryButton('Criar novo Quadro', create, key: const Key('nav-create')),
      ] else
        PopupMenuButton<String>(
          key: const Key('site-menu'),
          tooltip: 'Menu',
          icon: Icon(Icons.menu, color: p.accent, size: 26),
          onSelected: (r) => r == 'create' ? create() : goTo(context, r),
          itemBuilder: (_) => [
            for (final (label, route) in links)
              PopupMenuItem(
                  value: route,
                  child: Text(label,
                      style: TextStyle(color: active == route ? p.accent : p.text, fontWeight: active == route ? FontWeight.w600 : FontWeight.w400))),
            const PopupMenuItem(value: 'create', child: Text('Criar novo Quadro')),
          ],
        ),
    ]);
  }
}

/// Esqueleto das páginas do site: barra + conteúdo rolável + rodapé.
class SitePage extends StatelessWidget {
  final String active;
  final List<Widget> children;
  final VoidCallback? onCreate;
  final ScrollController? controller;
  const SitePage({super.key, required this.active, required this.children, this.onCreate, this.controller});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          SiteBar(active: active, onCreate: onCreate),
          Expanded(
            // páginas curtas: o rodapé fica no fim da tela, não no meio
            child: LayoutBuilder(
              builder: (context, cons) => SingleChildScrollView(
                controller: controller,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: cons.maxHeight),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children), const SiteFooter()],
                  ),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Faixa de conteúdo centralizada com largura máxima (mesma margem lateral da barra).
class Section extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  final double top, bottom;
  const Section({super.key, required this.child, this.maxWidth = kSiteMaxWidth, this.top = 0, this.bottom = 0});
  @override
  Widget build(BuildContext context) {
    final g = gutterOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(g, top, g, bottom),
      child: Center(child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: child)),
    );
  }
}

/// Cabeçalho de seção: rótulo pequeno em roxo, título e texto de apoio.
class SectionTitle extends StatelessWidget {
  final String eyebrow, title;
  final String? subtitle;
  final bool center;
  final bool big;
  const SectionTitle({super.key, required this.eyebrow, required this.title, this.subtitle, this.center = false, this.big = false});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final align = center ? TextAlign.center : TextAlign.start;
    return Column(crossAxisAlignment: center ? CrossAxisAlignment.center : CrossAxisAlignment.start, children: [
      Text(eyebrow.toUpperCase(), textAlign: align, style: TextStyle(fontSize: 12, letterSpacing: 1.4, fontWeight: FontWeight.w600, color: p.accent)),
      const SizedBox(height: 8),
      Text(title,
          textAlign: align, style: TextStyle(fontSize: big ? (narrow ? 30 : 40) : (narrow ? 24 : 30), height: 1.2, fontWeight: FontWeight.w600, color: p.text)),
      if (subtitle != null) ...[
        const SizedBox(height: 10),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Text(subtitle!, textAlign: align, style: TextStyle(fontSize: 15, height: 1.6, color: p.muted)),
        ),
      ],
    ]);
  }
}

/// Ícone em círculo roxo claro (motivo visual repetido nas páginas do site).
class IconBadge extends StatelessWidget {
  final IconData icon;
  final double size;
  const IconBadge(this.icon, {super.key, this.size = 44});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: p.accent.withOpacity(p.dark ? 0.18 : 0.10), shape: BoxShape.circle),
      child: Icon(icon, color: p.accent, size: size * 0.5),
    );
  }
}

/// Cartão branco/cinza com borda leve, usado nas grades do site.
class SiteCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const SiteCard({super.key, required this.child, this.padding = const EdgeInsets.all(22)});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(color: p.panel, borderRadius: BorderRadius.circular(14), border: Border.all(color: p.dark ? Colors.transparent : p.border)),
      child: child,
    );
  }
}

/// Grade responsiva: 1, 2 ou [maxCols] colunas conforme a largura disponível.
class ResponsiveGrid extends StatelessWidget {
  final List<Widget> children;
  final int maxCols;
  final double gap;
  const ResponsiveGrid({super.key, required this.children, this.maxCols = 3, this.gap = 16});
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, cons) {
        final cols = cons.maxWidth >= 860 ? maxCols : (cons.maxWidth >= 560 ? 2 : 1);
        final w = (cons.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(spacing: gap, runSpacing: gap, children: [for (final c in children) SizedBox(width: w, child: c)]);
      });
}

class SiteFooter extends StatelessWidget {
  const SiteFooter({super.key});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 600;
    Widget link(String label, String route) => TextButton(
          onPressed: () => goTo(context, route),
          style: TextButton.styleFrom(minimumSize: Size.zero, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
          child: Text(label, style: TextStyle(fontSize: 13, color: p.muted)),
        );
    final brand = Column(crossAxisAlignment: narrow ? CrossAxisAlignment.center : CrossAxisAlignment.start, children: [
      const Brand(),
      const SizedBox(height: 6),
      Text('Kanban colaborativo de acesso imediato.', style: TextStyle(fontSize: 12, color: p.muted)),
    ]);
    final links =
        Wrap(alignment: WrapAlignment.center, children: [link('Início', SiteRoutes.home), link('FAQ', SiteRoutes.faq), link('Quem somos', SiteRoutes.about)]);
    return Container(
      margin: const EdgeInsets.only(top: 56),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: p.border))),
      child: Section(
        top: 28,
        bottom: 28,
        child: Column(children: [
          narrow ? Column(children: [brand, const SizedBox(height: 12), links]) : Row(children: [brand, const Spacer(), links]),
          const SizedBox(height: 18),
          Text('Projeto acadêmico · FATEC Osasco · Desenvolvimento de Software Multiplataforma · 2026',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: p.muted)),
        ]),
      ),
    );
  }
}
