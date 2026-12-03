import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../app.dart';
import '../controller.dart';
import '../models.dart';
import '../theme.dart';
import 'dialogs.dart';
import 'integrations_dialog.dart';
import 'not_found_page.dart';
import 'widgets.dart';

class BoardPage extends StatefulWidget {
  final String token;
  const BoardPage({super.key, required this.token});
  @override
  State<BoardPage> createState() => _BoardPageState();
}

final _modifiers = <LogicalKeyboardKey>{
  LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlRight, LogicalKeyboardKey.altLeft, //
  LogicalKeyboardKey.altRight, LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaRight,
};

class _BoardPageState extends State<BoardPage> {
  BoardController? _c;
  bool _presenting = false;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_c == null) {
      final app = AppScope.of(context);
      _c = BoardController(app.repo, app.prefs, widget.token, realtimeEnabled: app.features.realtime)
        ..notify = (m, {bool error = false}) {
          if (mounted) showToast(context, m, error: error);
        }
        ..load();
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _setPresenting(false, rebuild: false);
    super.dispose();
  }

  void _setPresenting(bool v, {bool rebuild = true}) {
    if (_presenting == v) return;
    _presenting = v;
    if (!kIsWeb) {
      try {
        SystemChrome.setEnabledSystemUIMode(v ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
      } catch (_) {}
    }
    if (rebuild && mounted) setState(() {});
  }

  void _back() => Navigator.of(context).pushNamedAndRemoveUntil('/', (_) => false);

  void _clearSearch() {
    _search.clear();
    _c!.setQuery('');
  }

  void _newTask(BoardController c) {
    if (c.columns.isEmpty) return showToast(context, 'Crie uma coluna primeiro.', error: true);
    showTaskDialog(context, c, columnId: c.columns.first.id);
  }

  /// Atalhos (rodada de UX): Esc sai da apresentação / limpa a busca, "/" pesquisa, "N" cria task.
  KeyEventResult _onKey(BoardController c, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.escape) {
      if (_presenting) {
        _setPresenting(false);
        return KeyEventResult.handled;
      }
      if (c.query.isNotEmpty) {
        _clearSearch();
        _searchFocus.unfocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final mod = HardwareKeyboard.instance.logicalKeysPressed.any(_modifiers.contains);
    if (_searchFocus.hasFocus || _presenting || c.loading || mod) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.slash) {
      _searchFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyN && c.canEdit) {
      _newTask(c);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = _c!;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        if (c.loadError == 'notfound') return const NotFoundPage();
        final p = Palette.of(context);
        final app = AppScope.of(context);
        return Scaffold(
          body: SafeArea(
            child: Focus(
              autofocus: true,
              onKeyEvent: (_, e) => _onKey(c, e),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _topBar(context, c, app, p),
                if (c.loading)
                  const Expanded(child: Center(child: CircularProgressIndicator()))
                else if (c.loadError != null)
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.cloud_off_outlined, size: 40, color: p.muted),
                          const SizedBox(height: 12),
                          Text(c.loadError!, key: const Key('load-error'), textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
                          const SizedBox(height: 16),
                          PrimaryButton('Tentar novamente', c.load, key: const Key('retry')),
                        ]),
                      ),
                    ),
                  )
                else if (c.revoked)
                  Expanded(
                      child: Center(
                          child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text('Este link foi revogado. Peça um novo link a quem compartilhou o quadro.',
                                  key: const Key('revoked'), textAlign: TextAlign.center, style: TextStyle(color: p.muted, fontSize: 16)))))
                else ...[
                  if (c.role == Role.viewer && !_presenting) _viewerBanner(p),
                  if (!_presenting) _subHeader(context, c, app, p),
                  if (!_presenting && c.importJob != null) ImportBanner(c: c),
                  Expanded(child: _BoardView(c: c, presenting: _presenting)),
                ],
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _viewerBanner(Palette p) => Container(
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        decoration: BoxDecoration(color: p.dark ? const Color(0xFF2C2D30) : const Color(0xFFEDE7F9), borderRadius: BorderRadius.circular(8)),
        child: Text('Client View · você está vendo este quadro somente para leitura.',
            key: const Key('viewer-banner'), textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: p.dark ? p.muted : const Color(0xFF5B3FA0))),
      );

  Widget _topBar(BuildContext context, BoardController c, AppState app, Palette p) {
    final width = MediaQuery.of(context).size.width;
    final narrow = width < 560;
    final compact = width < 760; // celular: ações secundárias vão para o menu "Mais opções" (Item 6)
    final f = app.features;
    // ações da barra: (chave, ícone, rótulo, ação) - visíveis como ícones no desktop e como menu no celular
    final actions = <(String, IconData, String, VoidCallback)>[
      if (!_presenting && f.integrations && c.canEdit && !c.loading)
        ('integrations', Icons.extension_outlined, 'Integrações', () => showIntegrationsDialog(context, c)),
      if (!_presenting && f.sharing && c.canEdit && !c.loading) ('share', Icons.share_outlined, 'Compartilhar', () => showShareDialog(context, c)),
      if (!_presenting && f.presentation && !c.loading) ('present', Icons.slideshow_rounded, 'Modo Apresentação', () => _setPresenting(true)),
      ('theme', p.dark ? Icons.nightlight_round : Icons.wb_sunny_outlined, 'Alternar tema', app.toggleTheme),
      if (!_presenting) ('settings', Icons.settings, 'Configurações', () => showSettingsDialog(context)),
    ];
    final Widget trailing = compact
        ? PopupMenuButton<String>(
            key: const Key('more-actions'),
            tooltip: 'Mais opções',
            icon: Icon(Icons.more_vert, color: p.accent, size: 26),
            onSelected: (k) => actions.firstWhere((a) => a.$1 == k).$4(),
            itemBuilder: (_) => [
              for (final a in actions)
                PopupMenuItem(value: a.$1, child: Row(children: [Icon(a.$2, size: 20, color: p.accent), const SizedBox(width: 12), Text(a.$3)])),
            ],
          )
        : Row(mainAxisSize: MainAxisSize.min, children: [for (final a in actions) BarIcon(a.$2, a.$3, a.$4)]);
    return TopBar(iconInset: true, children: [
      narrow ? LogoMark(color: p.dark ? Colors.white : TS.purple) : const Brand(),
      SizedBox(width: narrow ? 6 : 14),
      if (_presenting) ...[
        Expanded(
            child: Text(c.board?.title ?? '', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: p.text))),
        narrow
            ? IconButton(
                key: const Key('exit-present'),
                tooltip: 'Sair da apresentação',
                onPressed: () => _setPresenting(false),
                icon: Icon(Icons.close_fullscreen, color: p.accent))
            : TextButton.icon(
                key: const Key('exit-present'),
                onPressed: () => _setPresenting(false),
                icon: Icon(Icons.close_fullscreen, color: p.accent, size: 18),
                label: Text('Sair da apresentação', style: TextStyle(color: p.text, fontSize: 12)),
              ),
      ] else ...[
        narrow
            ? IconButton(key: const Key('back'), tooltip: 'Voltar', onPressed: _back, icon: Icon(Icons.arrow_back, color: p.text, size: 22))
            : TextButton.icon(
                key: const Key('back'),
                onPressed: _back,
                icon: Icon(Icons.arrow_back, color: p.text, size: 18),
                label: Text('Voltar', style: TextStyle(color: p.text, fontSize: 13)),
              ),
        // o indicador fica encostado nos ícones; antes dividia o espaço com o Spacer e, em telas largas (16:9),
        // empurrava os ícones para o meio da barra
        Expanded(child: f.realtime && !c.loading ? Align(alignment: Alignment.centerRight, child: _connChip(c, p)) : const SizedBox()),
      ],
      trailing,
    ]);
  }

  Widget _connChip(BoardController c, Palette p) {
    final on = c.connStatus == 'on';
    final label = on ? (c.online > 1 ? 'ao vivo · ${c.online}' : 'ao vivo') : (c.connStatus == 'connecting' ? 'conectando…' : 'offline');
    return Container(
      key: const Key('conn-chip'),
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: p.dark ? const Color(0xFF2C2D30) : const Color(0xFFF1EEF8), borderRadius: BorderRadius.circular(99)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.circle, size: 8, color: on ? const Color(0xFF2E9E5B) : TS.danger),
        const SizedBox(width: 6),
        Flexible(child: Text(label, overflow: TextOverflow.ellipsis, maxLines: 1, style: TextStyle(fontSize: 11, color: p.muted))),
      ]),
    );
  }

  Widget _subHeader(BuildContext context, BoardController c, AppState app, Palette p) {
    final title = c.board?.title ?? '';
    final titleW = InkWell(
      key: const Key('board-title'),
      onTap: !c.canEdit
          ? null
          : () async {
              final v = await promptText(context, title: 'Renomear quadro', initial: title, hint: 'Nome do quadro');
              if (v != null && v.trim().isNotEmpty && v.trim() != title) c.rename(v.trim());
            },
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
            child: Text(title,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: p.text, decoration: TextDecoration.underline, decorationColor: p.accent))),
        if (c.canEdit) Padding(padding: const EdgeInsets.only(left: 6), child: Icon(Icons.edit, size: 13, color: p.accent)),
      ]),
    );
    final label = Row(mainAxisSize: MainAxisSize.min, children: [
      Text('Kanban Online:  ', style: TextStyle(fontSize: 14, color: p.muted)),
      Flexible(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 260), child: titleW)),
    ]);
    final wide = MediaQuery.of(context).size.width >= 760;
    final newTask = c.canEdit ? Tooltip(message: wide ? 'Nova task (atalho: N)' : 'Nova task', child: PrimaryButton('Nova Task', () => _newTask(c))) : null;
    final search = Tooltip(
      message: wide ? 'Pesquisar (atalho: /)' : '',
      child: TextField(
        key: const Key('search'),
        controller: _search,
        focusNode: _searchFocus,
        onChanged: c.setQuery,
        style: const TextStyle(fontSize: 13),
        decoration: fieldDecoration(context, 'Pesquisar...',
            suffix: c.query.isEmpty
                ? Icon(Icons.search, size: 18, color: p.accent)
                : IconButton(
                    key: const Key('search-clear'), tooltip: 'Limpar busca', icon: Icon(Icons.close, size: 18, color: p.accent), onPressed: _clearSearch)),
      ),
    );
    final pad = gutterOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, 18, pad, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LayoutBuilder(
          builder: (context, cons) => cons.maxWidth >= 720
              ? Row(children: [
                  Expanded(child: Align(alignment: Alignment.centerLeft, child: label)),
                  if (newTask != null) ...[newTask, const SizedBox(width: 12)],
                  SizedBox(width: 230, child: search),
                ])
              // celular: título em cima; busca e "Nova Task" lado a lado (antes ocupavam 3 linhas)
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Align(alignment: Alignment.centerLeft, child: label),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: search),
                    if (newTask != null) ...[const SizedBox(width: 8), newTask]
                  ]),
                ]),
        ),
        if (c.query.trim().isNotEmpty) _searchInfo(c, p),
      ]),
    );
  }

  /// Resultado da busca: quantas tasks apareceram, por que o arrastar pausou e como limpar.
  Widget _searchInfo(BoardController c, Palette p) {
    final n = c.columns.fold<int>(0, (s, col) => s + c.cardsOf(col.id).length);
    final msg = n == 0
        ? 'Nenhuma task encontrada para "${c.query.trim()}".'
        : '$n ${n == 1 ? 'task encontrada' : 'tasks encontradas'}${c.canEdit ? ' · arrastar fica pausado durante a busca' : ''}';
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
        Text(msg, key: const Key('search-info'), style: TextStyle(fontSize: 12, color: p.muted)),
        TextButton(
          onPressed: _clearSearch,
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
          child: Text('Limpar busca', style: TextStyle(fontSize: 12, color: p.accent)),
        ),
      ]),
    );
  }
}

// ======================================================================= colunas e cards

class _BoardView extends StatelessWidget {
  final BoardController c;
  final bool presenting;
  const _BoardView({required this.c, required this.presenting});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return LayoutBuilder(builder: (context, cons) {
      final narrow = cons.maxWidth < 560;
      // 5,5 = respiro (4) + borda (1,5) da coluna: o cabeçalho da coluna alinha com a logo e com o título
      final pad = gutterOf(context) - 5.5;
      final double colW;
      if (presenting) {
        colW = ((cons.maxWidth - 48 - 20 * (c.columns.length - 1)) / (c.columns.isEmpty ? 1 : c.columns.length)).clamp(220.0, 420.0);
      } else if (narrow) {
        // celular: uma coluna quase inteira na tela e a próxima "espiando" (antes: 1,5 coluna cortada)
        colW = (cons.maxWidth - pad * 2 - 36).clamp(200.0, 320.0);
      } else {
        // telas largas (16:9): as colunas crescem até 300 px em vez de ficarem num canto
        final n = c.columns.isEmpty ? 1 : c.columns.length;
        colW = ((cons.maxWidth - pad * 2 - 14 * n - 52) / n).clamp(232.0, 300.0);
      }
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(pad, 12, pad, 16),
        child: SizedBox(
          height: cons.maxHeight - 28,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final col in c.columns) ...[
              _ColumnView(key: ValueKey(col.id), c: c, col: col, width: colW, presenting: presenting),
              SizedBox(width: presenting ? 20 : 14),
            ],
            if (c.canEdit && !presenting)
              Align(
                alignment: Alignment.topCenter,
                child: Tooltip(
                  message: 'Nova coluna',
                  child: InkWell(
                    key: const Key('add-column'),
                    borderRadius: BorderRadius.circular(6),
                    onTap: () async {
                      final v = await promptText(context, title: 'Nova coluna', hint: 'Nome da coluna', maxLength: 80);
                      if (v != null && v.trim().isNotEmpty) c.addColumn(v.trim());
                    },
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(color: p.panel, borderRadius: BorderRadius.circular(6), border: Border.all(color: p.border)),
                      child: Icon(Icons.add, color: p.accent),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      );
    });
  }
}

class _ColumnView extends StatefulWidget {
  final BoardController c;
  final BoardColumn col;
  final double width;
  final bool presenting;
  const _ColumnView({super.key, required this.c, required this.col, required this.width, required this.presenting});
  @override
  State<_ColumnView> createState() => _ColumnViewState();
}

class _ColumnViewState extends State<_ColumnView> {
  final Map<String, GlobalKey> _keys = {};

  /// Onde o card arrastado vai cair (índice entre os outros cards); desenha a linha indicadora.
  int? _hover;

  /// Índice de inserção entre os cards (sem o arrastado), pela posição vertical do ponto solto.
  int _indexFor(double dy, List<CardModel> others) {
    for (var i = 0; i < others.length; i++) {
      final ro = _keys[others[i].id]?.currentContext?.findRenderObject();
      if (ro is RenderBox && ro.attached) {
        final mid = ro.localToGlobal(Offset.zero).dy + ro.size.height / 2;
        if (dy < mid) return i;
      }
    }
    return others.length;
  }

  void _setHover(int? i) {
    if (_hover != i && mounted) setState(() => _hover = i);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final col = widget.col;
    final p = Palette.of(context);
    final scale = widget.presenting ? 1.3 : 1.0;
    final cards = c.cardsOf(col.id);
    final total = c.cardsOf(col.id, filtered: false).length;
    final full = col.wipLimit != null && total >= col.wipLimit!;
    final dndOn = c.canEdit && !widget.presenting && c.query.trim().isEmpty;
    List<CardModel> othersOf(String id) => cards.where((x) => x.id != id).toList();

    Widget tile(CardModel card) => _CardTile(c: c, card: card, col: col, scale: scale, presenting: widget.presenting);
    Widget draggable(CardModel card) {
      final feedback = Material(color: Colors.transparent, child: SizedBox(width: widget.width - 16, child: Opacity(opacity: 0.92, child: tile(card))));
      final ghost = Opacity(opacity: 0.3, child: tile(card));
      // mouse: arrasta na hora; toque: segura um instante (assim o dedo ainda rola o quadro)
      return _MouseDraggable<CardModel>(
        data: card,
        feedback: feedback,
        childWhenDragging: ghost,
        child:
            _TouchDraggable<CardModel>(data: card, delay: const Duration(milliseconds: 150), feedback: feedback, childWhenDragging: ghost, child: tile(card)),
      );
    }

    return SizedBox(
      width: widget.width,
      child: DragTarget<CardModel>(
        onWillAcceptWithDetails: (_) => dndOn,
        onMove: (d) {
          if (dndOn) _setHover(_indexFor(d.offset.dy + 28, othersOf(d.data.id)));
        },
        onLeave: (_) => _setHover(null),
        onAcceptWithDetails: (d) {
          final i = _indexFor(d.offset.dy + 28, othersOf(d.data.id));
          _setHover(null);
          c.moveCard(d.data, col.id, i);
        },
        builder: (context, cand, _) {
          final active = cand.isNotEmpty;
          final dragId = active ? cand.first?.id : null;
          // espaçadores fixos de 10 px entre os cards: a linha indicadora aparece dentro deles, sem empurrar o layout
          var k = 0;
          var drawn = false;
          Widget gap(int idx) {
            final on = active && !drawn && idx == _hover;
            if (on) drawn = true;
            return SizedBox(
              height: 10,
              child: on
                  ? Center(
                      child: Container(
                          key: const Key('drop-indicator'), height: 3, decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(2))))
                  : null,
            );
          }

          final items = <Widget>[];
          for (final card in cards) {
            items.add(gap(k));
            items.add(KeyedSubtree(key: _keys.putIfAbsent(card.id, GlobalKey.new), child: dndOn ? draggable(card) : tile(card)));
            if (card.id != dragId) k++;
          }
          items.add(gap(k));
          if (cards.isEmpty) items.add(_empty(context, p, searching: c.query.trim().isNotEmpty, canAdd: c.canEdit && !widget.presenting));

          return AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: active ? p.accent.withOpacity(p.dark ? 0.10 : 0.05) : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: active ? p.accent : Colors.transparent, width: 1.5),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _header(context, c, col, p, scale, full, total),
              // a coluna ocupa a altura toda: dá para soltar o card em qualquer ponto dela
              Expanded(
                  child:
                      SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...items, const SizedBox(height: 24)]))),
            ]),
          );
        },
      ),
    );
  }

  /// Coluna vazia: em vez de nada, um alvo claro para criar ou soltar tasks.
  Widget _empty(BuildContext context, Palette p, {required bool searching, required bool canAdd}) {
    final text = searching ? 'Nada encontrado aqui' : (canAdd ? '+  Adicionar task' : 'Sem tasks');
    return InkWell(
      key: Key('empty-${widget.col.title}'),
      borderRadius: BorderRadius.circular(6),
      onTap: canAdd && !searching ? () => showTaskDialog(context, widget.c, columnId: widget.col.id) : null,
      child: Container(
        height: 64,
        alignment: Alignment.center,
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(6), border: Border.all(color: p.border, width: 1.2)),
        child: Text(text, style: TextStyle(fontSize: 12, color: canAdd && !searching ? p.accent : p.muted)),
      ),
    );
  }

  Widget _header(BuildContext context, BoardController c, BoardColumn col, Palette p, double scale, bool full, int total) {
    final count = col.wipLimit != null ? '$total/${col.wipLimit}' : '$total';
    return Container(
      padding: EdgeInsets.fromLTRB(12, 4, c.canEdit && !widget.presenting ? 4 : 12, 4),
      constraints: const BoxConstraints(minHeight: 48),
      decoration: BoxDecoration(color: p.panel, borderRadius: BorderRadius.circular(6), border: Border.all(color: p.dark ? Colors.transparent : p.border)),
      child: Row(children: [
        Expanded(
          child: Row(children: [
            Flexible(
              child: Text(col.title,
                  key: Key('col-title-${col.title}'),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14 * scale, fontWeight: FontWeight.w500, color: p.text)),
            ),
            const SizedBox(width: 8),
            // contagem sempre visível; com limite WIP vira "2/3" e fica vermelha ao lotar
            Tooltip(
              message: col.wipLimit != null ? (full ? 'Limite WIP atingido' : 'Tasks / limite WIP') : 'Tasks nesta coluna',
              child: Container(
                key: Key('col-count-${col.title}'),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(
                    color: full ? TS.danger.withOpacity(0.12) : (p.dark ? p.field : const Color(0xFFF1EEF8)), borderRadius: BorderRadius.circular(99)),
                child: Text(count,
                    style: TextStyle(fontSize: 11 * scale, color: full ? TS.danger : p.muted, fontWeight: full ? FontWeight.w600 : FontWeight.w500)),
              ),
            ),
          ]),
        ),
        if (c.canEdit && !widget.presenting) ...[
          IconButton(
            key: Key('add-card-${col.title}'),
            visualDensity: VisualDensity.compact,
            tooltip: 'Adicionar task',
            icon: Icon(Icons.add, size: 18, color: p.accent),
            onPressed: () => showTaskDialog(context, c, columnId: col.id),
          ),
          PopupMenuButton<String>(
            tooltip: 'Coluna',
            padding: EdgeInsets.zero,
            icon: Icon(Icons.more_horiz, size: 18, color: p.muted),
            onSelected: (v) => _menu(context, v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rename', child: Text('Renomear')),
              PopupMenuItem(value: 'wip', child: Text('Limite WIP')),
              PopupMenuItem(value: 'delete', child: Text('Remover coluna')),
            ],
          ),
        ],
      ]),
    );
  }

  Future<void> _menu(BuildContext context, String v) async {
    final c = widget.c;
    final col = widget.col;
    if (v == 'rename') {
      final t = await promptText(context, title: 'Renomear coluna', initial: col.title, hint: 'Nome da coluna', maxLength: 80);
      if (t != null && t.trim().isNotEmpty) c.renameColumn(col, t.trim());
    } else if (v == 'wip') {
      final t = await promptText(context, title: 'Limite WIP (vazio = sem limite)', initial: col.wipLimit?.toString() ?? '', hint: 'Ex.: 3', maxLength: 3);
      if (t == null) return;
      final n = int.tryParse(t.trim());
      if (t.trim().isNotEmpty && (n == null || n < 1)) {
        if (context.mounted) showToast(context, 'Informe um número inteiro maior que zero.', error: true);
        return;
      }
      c.setWip(col, t.trim().isEmpty ? null : n);
    } else if (v == 'delete') {
      if (c.cardsOf(col.id, filtered: false).isNotEmpty) {
        // antes: confirmava e só então o servidor recusava; agora explica logo o que fazer
        showToast(context, 'Mova ou exclua as tasks de "${col.title}" antes de remover a coluna.', error: true);
        return;
      }
      final ok = await confirmAction(context, title: 'Remover coluna?', message: 'A coluna "${col.title}" será removida para todos.', confirm: 'Remover');
      if (ok) c.removeColumn(col);
    }
  }
}

/// Arraste com mouse: começa assim que o ponteiro se move (o "segurar" do toque não é óbvio no desktop).
class _MouseDraggable<T extends Object> extends Draggable<T> {
  const _MouseDraggable({required super.child, required super.feedback, super.data, super.childWhenDragging});
  @override
  MultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) =>
      ImmediateMultiDragGestureRecognizer(supportedDevices: const {PointerDeviceKind.mouse})..onStart = onStart;
}

/// Arraste por toque/caneta: depois de segurar (não rouba a rolagem horizontal do quadro).
class _TouchDraggable<T extends Object> extends LongPressDraggable<T> {
  const _TouchDraggable({required super.child, required super.feedback, super.data, super.childWhenDragging, super.delay});
  @override
  DelayedMultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) => DelayedMultiDragGestureRecognizer(
        delay: delay,
        supportedDevices: const {PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus, PointerDeviceKind.unknown},
      )..onStart = (pos) {
          final r = onStart(pos);
          if (r != null) HapticFeedback.selectionClick();
          return r;
        };
}

class _CardTile extends StatelessWidget {
  final BoardController c;
  final CardModel card;
  final BoardColumn col;
  final double scale;
  final bool presenting;
  const _CardTile({required this.c, required this.card, required this.col, required this.scale, required this.presenting});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final idx = c.columns.indexWhere((x) => x.id == col.id);
    final (chipBg, chipFg) = p.chip(col.title, idx < 0 ? 0 : idx);
    final small = TextStyle(fontSize: 10.5 * scale, color: p.text);
    final due = card.dueAt == null || c.isDoneColumn(col.id) ? null : dueStatus(card.dueAt!);
    return InkWell(
      key: Key('card-${card.title}'),
      borderRadius: BorderRadius.circular(6),
      onTap: presenting ? null : () => showTaskDialog(context, c, card: card, readOnly: !c.canEdit),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: p.panel,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: due != null && due.$2 ? TS.danger.withOpacity(0.55) : (p.dark ? Colors.transparent : p.border)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: Text(card.title,
                    maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13 * scale, fontWeight: FontWeight.w600, color: p.text))),
            if (card.cardKey != null)
              Padding(padding: const EdgeInsets.only(left: 6, top: 2), child: Text(card.cardKey!, style: TextStyle(fontSize: 9.5 * scale, color: p.muted))),
          ]),
          if (card.labelIds.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(spacing: 4, runSpacing: 4, children: [
              for (final l in card.labelIds.map(c.labelById).whereType<Label>())
                Container(
                  key: Key('label-${l.name}'),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(color: Color(l.color), borderRadius: BorderRadius.circular(4)),
                  child: Text(l.name, style: TextStyle(fontSize: 9.5 * scale, color: _onColor(Color(l.color)), fontWeight: FontWeight.w500)),
                ),
            ]),
          ],
          if (card.description.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(card.description, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5 * scale, color: p.text)),
          ],
          Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Divider(height: 1, color: p.dark ? p.text.withOpacity(0.7) : p.border)),
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Status:  ', style: small.copyWith(fontWeight: FontWeight.w600)),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(color: chipBg, borderRadius: BorderRadius.circular(4)),
              child: Text(col.title, style: TextStyle(fontSize: 10 * scale, color: chipFg)),
            ),
          ]),
          if (card.dueAt != null) ...[
            const SizedBox(height: 6),
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 4, children: [
              Text('Due Date:  ', style: small.copyWith(fontWeight: FontWeight.w600)),
              Text(fmtDate(card.dueAt!), style: small),
              if (due != null) ...[const SizedBox(width: 6), _DueFlag(label: due.$1, late: due.$2, scale: scale)],
            ]),
          ],
        ]),
      ),
    );
  }
}

/// Aviso de prazo no card: vermelho se atrasada, âmbar se vence em até 2 dias (não aparece na coluna concluída).
class _DueFlag extends StatelessWidget {
  final String label;
  final bool late;
  final double scale;
  const _DueFlag({required this.label, required this.late, required this.scale});
  @override
  Widget build(BuildContext context) {
    final dark = Palette.of(context).dark;
    final (bg, fg) = late
        ? (dark ? (const Color(0xFF4A2B2A), const Color(0xFFF2A39B)) : (const Color(0xFFFDE7E6), const Color(0xFFB3261E)))
        : (dark ? (const Color(0xFF4A3E22), const Color(0xFFF2CF7E)) : (const Color(0xFFFFF1D6), const Color(0xFF8A5A00)));
    return Container(
      key: const Key('due-flag'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(4)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(late ? Icons.error_outline : Icons.schedule, size: 10 * scale, color: fg),
        const SizedBox(width: 3),
        Text(label, style: TextStyle(fontSize: 9.5 * scale, color: fg, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

/// Texto legível sobre a cor da etiqueta.
Color _onColor(Color bg) => bg.computeLuminance() > 0.45 ? const Color(0xFF1E1E24) : Colors.white;
