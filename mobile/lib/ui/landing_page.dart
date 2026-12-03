import 'package:flutter/material.dart';
import '../app.dart';
import '../models.dart';
import '../prefs.dart';
import '../theme.dart';
import 'dialogs.dart';
import 'nav.dart';
import 'widgets.dart';

/// Página inicial: criar/abrir quadro logo no topo, "Seus quadros" para quem volta, e depois como funciona,
/// recursos e chamada final. FAQ e Quem somos ficam em páginas próprias.
class LandingPage extends StatefulWidget {
  const LandingPage({super.key});
  @override
  State<LandingPage> createState() => _LandingPageState();
}

class _LandingPageState extends State<LandingPage> {
  final _title = TextEditingController();
  final _link = TextEditingController();
  final _createFocus = FocusNode();
  final _scroll = ScrollController();
  bool _busy = false;
  bool _argsRead = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // vindo de "Criar novo Quadro" em outra página: já foca o campo do nome
    if (!_argsRead) {
      _argsRead = true;
      if (ModalRoute.of(context)?.settings.arguments == 'create') {
        WidgetsBinding.instance.addPostFrameCallback((_) => _createFocus.requestFocus());
      }
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _link.dispose();
    _createFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _focusCreate() {
    if (_scroll.hasClients && _scroll.offset > 0) {
      _scroll.animateTo(0, duration: const Duration(milliseconds: 350), curve: Curves.easeOut);
    }
    _createFocus.requestFocus();
  }

  Future<void> _create() async {
    final app = AppScope.of(context);
    if (_title.text.trim().isEmpty) return showToast(context, 'Dê um nome ao quadro.', error: true);
    setState(() => _busy = true);
    try {
      final r = await app.repo.createBoard(_title.text);
      await app.prefs.setAdminToken(r.token, r.adminToken);
      await app.prefs.remember(r.token, r.board.title);
      if (!mounted) return;
      await showBoardCreatedDialog(context, link: app.linkFor(r.token), adminToken: r.adminToken);
      if (mounted) Navigator.pushNamed(context, '/${r.token}');
    } on ApiException catch (e) {
      if (mounted) showToast(context, e.message, error: true);
    } catch (_) {
      if (mounted) showToast(context, 'Não foi possível conectar ao servidor.', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forget(RecentBoard b, bool wasFav) async {
    final app = AppScope.of(context);
    final before = app.prefs.recents;
    await app.prefs.forget(b.token);
    if (!mounted) return;
    setState(() {});
    showToast(context, '"${b.title}" saiu dos recentes. O quadro continua existindo.', actionLabel: 'Desfazer', onAction: () async {
      await app.prefs.restoreRecents(before);
      if (wasFav) await app.prefs.toggleFavorite(b.token);
      if (mounted) setState(() {});
    });
  }

  void _open() {
    final m = RegExp(r'[A-Za-z0-9]{22}').firstMatch(_link.text);
    if (m == null) return showToast(context, 'Link inválido.', error: true);
    Navigator.pushNamed(context, '/${m.group(0)}');
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final w = MediaQuery.sizeOf(context).width;
    final recents = app.prefs.recents;
    return SitePage(
      active: SiteRoutes.home,
      onCreate: _focusCreate,
      controller: _scroll,
      children: [
        Section(top: w < 600 ? 32 : 64, child: _hero(context, w)),
        if (recents.isNotEmpty) Section(top: 56, child: _yourBoards(context, app, recents)),
        Section(top: 88, child: _howItWorks(context)),
        Section(top: 88, child: _features(context)),
        Section(top: 88, child: _cta(context)),
      ],
    );
  }

  // ------------------------------------------------------------------ topo
  Widget _hero(BuildContext context, double w) {
    final p = Palette.of(context);
    final narrow = w < 600;
    final left = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(color: p.accent.withOpacity(p.dark ? 0.18 : 0.08), borderRadius: BorderRadius.circular(99)),
        child: Text('Sem cadastro  ·  Sem instalar  ·  Tempo real', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.accent)),
      ),
      const SizedBox(height: 18),
      Text.rich(
        TextSpan(children: [
          const TextSpan(text: 'Kanban colaborativo de '),
          TextSpan(text: 'acesso imediato', style: TextStyle(color: p.accent)),
        ]),
        style: TextStyle(fontSize: narrow ? 32 : 46, height: 1.15, fontWeight: FontWeight.w600, color: p.text),
      ),
      const SizedBox(height: 16),
      Text('Crie um quadro em segundos, mande o link para a equipe e acompanhe tudo ao vivo. Sem conta, sem senha, sem instalar nada.',
          style: TextStyle(fontSize: narrow ? 15 : 17, height: 1.6, color: p.muted)),
      const SizedBox(height: 28),
      _createCard(context),
      const SizedBox(height: 14),
      Row(children: [
        Expanded(
          child: TextField(
            key: const Key('open-link'),
            controller: _link,
            decoration: fieldDecoration(context, 'Recebeu um link? Cole aqui', suffix: Icon(Icons.link, size: 18, color: p.muted)),
            onSubmitted: (_) => _open(),
          ),
        ),
        const SizedBox(width: 8),
        OutlineBtn('Abrir', _open),
      ]),
      const SizedBox(height: 20),
      Wrap(spacing: 18, runSpacing: 8, children: [
        for (final (i, t) in [(Icons.lock_outline, 'Links protegidos'), (Icons.bolt_outlined, 'Atualiza ao vivo'), (Icons.smartphone, 'Funciona no celular')])
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(i, size: 16, color: p.accent),
            const SizedBox(width: 6),
            Text(t, style: TextStyle(fontSize: 12.5, color: p.muted)),
          ]),
      ]),
    ]);
    if (w >= 980) {
      return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Expanded(flex: 11, child: left),
        const SizedBox(width: 56),
        const Expanded(flex: 10, child: BoardPreview()),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      left,
      if (w >= 600) ...[const SizedBox(height: 40), const BoardPreview()],
    ]);
  }

  Widget _createCard(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.dark ? Colors.transparent : p.border),
        boxShadow: p.dark ? null : [BoxShadow(color: TS.purple.withOpacity(0.08), blurRadius: 20, offset: const Offset(0, 4))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Criar novo Quadro', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.text)),
        const SizedBox(height: 4),
        Text('Já vem com as colunas Backlog, To do, In Progress e Done.', style: TextStyle(fontSize: 12, color: p.muted)),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(
            child: TextField(
              key: const Key('create-title'),
              controller: _title,
              focusNode: _createFocus,
              autofocus: MediaQuery.sizeOf(context).width >= 760, // desktop: já dá para digitar o nome
              maxLength: 120,
              buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
              decoration: fieldDecoration(context, 'Ex.: Site da Padaria'),
              onSubmitted: (_) => _create(),
            ),
          ),
          const SizedBox(width: 8),
          PrimaryButton(_busy ? 'Criando…' : 'Criar', _busy ? null : _create),
        ]),
      ]),
    );
  }

  // ------------------------------------------------------------------ seus quadros
  Widget _yourBoards(BuildContext context, AppState app, List<RecentBoard> recents) {
    final p = Palette.of(context);
    final favs = app.prefs.favorites;
    Widget tile(RecentBoard b) {
      final fav = favs.contains(b.token);
      return Material(
        color: p.panel,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => Navigator.pushNamed(context, '/${b.token}'),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: p.dark ? Colors.transparent : p.border)),
            child: Row(children: [
              IconBadge(b.viewer ? Icons.visibility_outlined : Icons.view_kanban_outlined, size: 38),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text, fontWeight: FontWeight.w500, fontSize: 14)),
                  Text(b.viewer ? 'somente leitura' : 'pode editar', style: TextStyle(color: p.muted, fontSize: 11.5)),
                ]),
              ),
              IconButton(
                tooltip: fav ? 'Tirar dos favoritos' : 'Favoritar',
                icon: Icon(fav ? Icons.star : Icons.star_border, color: p.accent),
                onPressed: () async {
                  await app.prefs.toggleFavorite(b.token);
                  setState(() {});
                },
              ),
              // a lista só crescia; agora dá para tirar um quadro dela (com "Desfazer")
              IconButton(
                key: Key('forget-${b.title}'),
                tooltip: 'Remover dos recentes',
                icon: Icon(Icons.close, size: 18, color: p.muted),
                onPressed: () => _forget(b, fav),
              ),
            ]),
          ),
        ),
      );
    }

    Widget group(String title, List<RecentBoard> list) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.text)),
          const SizedBox(height: 12),
          ResponsiveGrid(gap: 12, children: [for (final b in list) tile(b)]),
        ]);

    final favList = recents.where((b) => favs.contains(b.token)).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(child: Text('Seus quadros', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: p.text))),
        Text('ficam só neste dispositivo', style: TextStyle(fontSize: 12, color: p.muted)),
      ]),
      const SizedBox(height: 18),
      if (favList.isNotEmpty) ...[group('Favoritos', favList), const SizedBox(height: 22)],
      group('Quadros recentes', recents),
    ]);
  }

  // ------------------------------------------------------------------ como funciona
  Widget _howItWorks(BuildContext context) {
    final p = Palette.of(context);
    const steps = [
      ('Crie o quadro', 'Dê um nome e pronto: o quadro nasce com as colunas do fluxo Kanban e um link só dele.'),
      ('Compartilhe o link', 'Mande o link para a equipe editar. Para o cliente, gere um link somente leitura.'),
      ('Trabalhe junto', 'Cada card movido aparece na hora para todos, com aviso de quem mexeu.'),
    ];
    return Column(children: [
      const SectionTitle(eyebrow: 'Como funciona', title: 'Do zero ao quadro compartilhado em três passos', center: true),
      const SizedBox(height: 36),
      ResponsiveGrid(children: [
        for (final (i, (t, d)) in steps.indexed)
          SiteCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: p.dark ? p.accent : TS.purple, borderRadius: BorderRadius.circular(10)),
                child: Text('${i + 1}', style: TextStyle(color: p.onAccent, fontWeight: FontWeight.w600, fontSize: 16)),
              ),
              const SizedBox(height: 16),
              Text(t, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.text)),
              const SizedBox(height: 6),
              Text(d, style: TextStyle(fontSize: 13.5, height: 1.55, color: p.muted)),
            ]),
          ),
      ]),
    ]);
  }

  // ------------------------------------------------------------------ recursos
  Widget _features(BuildContext context) {
    final p = Palette.of(context);
    const items = [
      (Icons.no_accounts_outlined, 'Sem cadastro', 'Quem tem o link entra. Nada de e-mail, senha ou convite.'),
      (Icons.sync_rounded, 'Tempo real', 'Mudanças chegam para todos na hora, com indicador de quem está online.'),
      (Icons.visibility_outlined, 'Client View', 'Link somente leitura para o cliente acompanhar — e revogar quando quiser.'),
      (Icons.slideshow_rounded, 'Modo Apresentação', 'Tela cheia, letras maiores e sem botões: ideal para reuniões.'),
      (Icons.move_down_rounded, 'Importar do Trello', 'Traga seus quadros por arquivo ou pela API, com progresso ao vivo.'),
      (Icons.schedule, 'Prazos à vista', 'Tasks atrasadas ou perto do prazo ganham destaque no card.'),
    ];
    return Column(children: [
      const SectionTitle(
        eyebrow: 'Recursos',
        title: 'Tudo o que um time pequeno precisa',
        subtitle: 'Pensado para freelancers, agências e equipes que querem organizar o trabalho sem burocracia.',
        center: true,
      ),
      const SizedBox(height: 36),
      ResponsiveGrid(children: [
        for (final (icon, t, d) in items)
          SiteCard(
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              IconBadge(icon),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: p.text)),
                  const SizedBox(height: 4),
                  Text(d, style: TextStyle(fontSize: 13, height: 1.5, color: p.muted)),
                ]),
              ),
            ]),
          ),
      ]),
    ]);
  }

  // ------------------------------------------------------------------ chamada final
  Widget _cta(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final text = Column(crossAxisAlignment: narrow ? CrossAxisAlignment.center : CrossAxisAlignment.start, children: [
      Text('Seu próximo projeto começa com um link.',
          textAlign: narrow ? TextAlign.center : TextAlign.start,
          style: const TextStyle(fontSize: 24, height: 1.3, fontWeight: FontWeight.w600, color: Colors.white)),
      const SizedBox(height: 6),
      Text('Leva menos de 10 segundos. Dúvidas? Veja o FAQ.',
          textAlign: narrow ? TextAlign.center : TextAlign.start, style: TextStyle(fontSize: 14, color: Colors.white.withOpacity(0.85))),
    ]);
    final btn = ElevatedButton(
      key: const Key('cta-create'),
      onPressed: _focusCreate,
      style: ElevatedButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: TS.purple,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 18),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.w600, fontSize: 14),
      ),
      child: const Text('Criar meu quadro'),
    );
    final faq = TextButton(
      onPressed: () => goTo(context, SiteRoutes.faq),
      child: const Text('Ler o FAQ', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w500)),
    );
    return Container(
      padding: EdgeInsets.all(narrow ? 28 : 44),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(colors: [Color(0xFF6A1FD0), Color(0xFF9B5CF2)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: narrow
          ? Column(children: [text, const SizedBox(height: 20), btn, faq])
          : Row(children: [Expanded(child: text), const SizedBox(width: 24), faq, const SizedBox(width: 8), btn]),
    );
  }
}

/// Prévia ilustrativa de um quadro (só desenho; não é clicável).
class BoardPreview extends StatelessWidget {
  const BoardPreview({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget miniCard(String t, int chip, {bool late = false}) {
      final (bg, fg) = p.chip('', chip);
      return Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: p.panel,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: late ? TS.danger.withOpacity(0.5) : (p.dark ? Colors.transparent : p.border)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.text)),
          const SizedBox(height: 6),
          Row(children: [
            Container(width: 34, height: 6, decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(3))),
            const SizedBox(width: 4),
            Container(width: 18, height: 6, decoration: BoxDecoration(color: fg.withOpacity(0.35), borderRadius: BorderRadius.circular(3))),
            const Spacer(),
            if (late) const Icon(Icons.error_outline, size: 11, color: TS.danger),
          ]),
        ]),
      );
    }

    Widget col(String t, List<Widget> cards) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: p.dark ? const Color(0xFF2A2B2E) : const Color(0xFFF5F3FA), borderRadius: BorderRadius.circular(10)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
                child: Text(t, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.muted)),
              ),
              ...cards,
            ]),
          ),
        );

    final window = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.bar,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.18), blurRadius: 30, offset: const Offset(0, 14))],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          for (final c in const [Color(0xFFFF5F57), Color(0xFFFEBC2E), Color(0xFF28C840)])
            Container(width: 9, height: 9, margin: const EdgeInsets.only(right: 5), decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Expanded(
              child: Text('Lançamento do site', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.text))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: p.dark ? p.field : const Color(0xFFF1EEF8), borderRadius: BorderRadius.circular(99)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.circle, size: 7, color: Color(0xFF2E9E5B)),
              const SizedBox(width: 5),
              Text('ao vivo · 3', style: TextStyle(fontSize: 10, color: p.muted)),
            ]),
          ),
        ]),
        const SizedBox(height: 14),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          col('A fazer', [miniCard('Textos da home', 1, late: true), miniCard('Logo em SVG', 0)]),
          const SizedBox(width: 8),
          col('Fazendo', [miniCard('Página de produtos', 2), miniCard('Formulário', 2)]),
          const SizedBox(width: 8),
          col('Feito', [miniCard('Briefing', 3), miniCard('Fotos da vitrine', 3)]),
        ]),
      ]),
    );

    return ExcludeSemantics(
      child: Container(
        key: const Key('board-preview'),
        padding: const EdgeInsets.fromLTRB(28, 28, 28, 44),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          gradient: const LinearGradient(colors: [Color(0xFF6A1FD0), Color(0xFFA06AF0)], begin: Alignment.topLeft, end: Alignment.bottomRight),
        ),
        child: Stack(clipBehavior: Clip.none, children: [
          window,
          Positioned(
            left: 12,
            bottom: -30,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(color: const Color(0xFF2B2B33), borderRadius: BorderRadius.circular(10), boxShadow: [
                BoxShadow(color: Colors.black.withOpacity(0.25), blurRadius: 16, offset: const Offset(0, 6)),
              ]),
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                CircleAvatar(radius: 10, backgroundColor: Color(0xFFA06AF0), child: Text('C', style: TextStyle(fontSize: 10, color: Colors.white))),
                SizedBox(width: 8),
                Text('Camila moveu "Fotos da vitrine" para Feito', style: TextStyle(fontSize: 11, color: Colors.white)),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
