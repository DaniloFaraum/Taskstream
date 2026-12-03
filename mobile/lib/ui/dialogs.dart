import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../app.dart';
import '../controller.dart';
import '../models.dart';
import '../theme.dart';
import 'widgets.dart';

/// "Adicionar Task" / edição (design): Title, Description, Progress, Confirmar, Cancelar.
Future<void> showTaskDialog(BuildContext context, BoardController c, {CardModel? card, String? columnId, bool readOnly = false}) {
  return showDialog<void>(context: context, builder: (_) => _TaskDialog(c: c, card: card, columnId: columnId, readOnly: readOnly));
}

class _TaskDialog extends StatefulWidget {
  final BoardController c;
  final CardModel? card;
  final String? columnId;
  final bool readOnly;
  const _TaskDialog({required this.c, this.card, this.columnId, required this.readOnly});
  @override
  State<_TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<_TaskDialog> {
  late final _title = TextEditingController(text: widget.card?.title ?? '');
  late final _desc = TextEditingController(text: widget.card?.description ?? '');
  late String? _col = widget.card?.columnId ?? widget.columnId;
  late DateTime? _due = widget.card?.dueAt;
  String? _err;

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(context: context, initialDate: _due ?? now, firstDate: DateTime(now.year - 1), lastDate: DateTime(now.year + 10));
    if (d != null) setState(() => _due = d);
  }

  void _confirm() {
    if (_title.text.trim().isEmpty) return setState(() => _err = 'Informe um título.');
    if (_col == null) return setState(() => _err = 'Escolha o progresso.');
    final nav = Navigator.of(context);
    final c = widget.c;
    final card = widget.card;
    final due = _due == null ? null : DateTime.utc(_due!.year, _due!.month, _due!.day, 12);
    if (card == null) {
      c.addCard(columnId: _col!, title: _title.text, description: _desc.text, due: due);
    } else {
      c.editCard(card, title: _title.text, description: _desc.text, due: due, columnId: _col!);
    }
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final ro = widget.readOnly;
    final editing = widget.card != null;
    // Ctrl+Enter salva de qualquer campo (inclusive da descrição, onde Enter quebra linha)
    return CallbackShortcuts(
      bindings: {
        if (!ro) const SingleActivator(LogicalKeyboardKey.enter, control: true): _confirm,
        if (!ro) const SingleActivator(LogicalKeyboardKey.enter, meta: true): _confirm,
      },
      child: StyledDialog(
        title: ro ? (widget.card?.cardKey ?? 'Task') : (editing ? 'Editar Task' : 'Adicionar Task'),
        children: [
          TextField(
            key: const Key('task-title'),
            controller: _title,
            enabled: !ro,
            autofocus: !editing && !ro, // nova task: já dá para digitar
            maxLength: 200,
            buildCounter: _noCounter,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _confirm(),
            onChanged: (_) {
              if (_err != null) setState(() => _err = null);
            },
            decoration: fieldDecoration(context, 'Title'),
          ),
          const SizedBox(height: 10),
          TextField(
              key: const Key('task-desc'), controller: _desc, enabled: !ro, minLines: 4, maxLines: 6, decoration: fieldDecoration(context, 'Description...')),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: const Key('task-progress'),
            value: _col,
            isExpanded: true,
            decoration: fieldDecoration(context, 'Progress...'),
            hint: Text('Progress...', style: TextStyle(color: p.muted, fontSize: 13)),
            dropdownColor: p.bar,
            style: TextStyle(color: p.text, fontFamily: 'Poppins', fontSize: 13),
            items: [for (final col in widget.c.columns) DropdownMenuItem(value: col.id, child: Text(col.title))],
            onChanged: ro ? null : (v) => setState(() => _col = v),
          ),
          const SizedBox(height: 10),
          InkWell(
            onTap: ro ? null : _pickDate,
            borderRadius: BorderRadius.circular(6),
            child: InputDecorator(
              decoration: fieldDecoration(context, '',
                  suffix: _due != null && !ro
                      ? IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => setState(() => _due = null))
                      : Icon(Icons.calendar_today_outlined, size: 18, color: p.muted)),
              child: Text(_due == null ? 'Due Date (opcional)' : fmtDate(_due!), style: TextStyle(fontSize: 13, color: _due == null ? p.muted : p.text)),
            ),
          ),
          if (_err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_err!, style: const TextStyle(color: TS.danger, fontSize: 12))),
          const SizedBox(height: 18),
          if (!ro) PrimaryButton('Confirmar', _confirm, expand: true),
          if (!ro) const SizedBox(height: 8),
          OutlineBtn(ro ? 'Fechar' : 'Cancelar', () => Navigator.pop(context), expand: true),
          if (editing && !ro)
            TextButton(
              key: const Key('delete-task'),
              onPressed: () async {
                final nav = Navigator.of(context);
                final ok = await confirmAction(context,
                    title: 'Excluir task?', message: 'A task "${widget.card!.title}" sai do quadro para todos. Não dá para desfazer.', confirm: 'Excluir');
                if (!ok) return;
                widget.c.removeCard(widget.card!);
                nav.pop();
              },
              child: const Text('Excluir task', style: TextStyle(color: TS.danger, fontSize: 12)),
            ),
        ],
      ),
    );
  }
}

Widget? _noCounter(BuildContext _, {required int currentLength, required bool isFocused, required int? maxLength}) => null;

/// Confirmação para ações destrutivas (Item 6: excluir task/coluna não tinha volta nem aviso).
Future<bool> confirmAction(BuildContext context, {required String title, required String message, required String confirm}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => StyledDialog(title: title, children: [
      Text(message, textAlign: TextAlign.center, style: TextStyle(color: Palette.of(ctx).muted, fontSize: 13)),
      const SizedBox(height: 18),
      ElevatedButton(
        key: const Key('confirm-yes'),
        onPressed: () => Navigator.pop(ctx, true),
        style: ElevatedButton.styleFrom(
            backgroundColor: TS.danger,
            foregroundColor: Colors.white,
            elevation: 0,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6))),
        child: Text(confirm),
      ),
      const SizedBox(height: 8),
      OutlineBtn('Cancelar', () => Navigator.pop(ctx, false), expand: true),
    ]),
  );
  return r ?? false;
}

/// "Configurações" + nome exibido nas notificações.
/// Item 6: o botão "Fazer Login" do design foi trocado por uma explicação - o produto não tem cadastro e o botão
/// levava a um beco sem saída nos testes.
Future<void> showSettingsDialog(BuildContext context) {
  final app = AppScope.of(context);
  final name = TextEditingController(text: app.prefs.actorName);
  return showDialog<void>(
    context: context,
    builder: (ctx) => StyledDialog(title: 'Configurações', children: [
      Text(
          'O TaskStream não tem cadastro: quem tem o link acessa o quadro. Para gerenciar links e integrações, guarde o token de administração mostrado ao criar o quadro.',
          key: const Key('no-login-info'),
          textAlign: TextAlign.center,
          style: TextStyle(color: Palette.of(ctx).muted, fontSize: 12)),
      const SizedBox(height: 18),
      Text('Seu nome nas notificações', style: TextStyle(color: Palette.of(ctx).muted, fontSize: 12)),
      const SizedBox(height: 6),
      TextField(controller: name, maxLength: 40, buildCounter: _noCounter, decoration: fieldDecoration(ctx, 'Ex.: Camila')),
      const SizedBox(height: 12),
      OutlineBtn('Salvar', () {
        app.prefs.setActorName(name.text.trim());
        Navigator.pop(ctx);
      }, expand: true),
    ]),
  );
}

/// Pergunta um texto curto (renomear quadro/coluna, limite WIP).
Future<String?> promptText(BuildContext context, {required String title, String initial = '', String hint = '', int maxLength = 120}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => StyledDialog(title: title, children: [
      TextField(
          key: const Key('prompt-field'),
          controller: ctl,
          autofocus: true,
          maxLength: maxLength,
          buildCounter: _noCounter,
          decoration: fieldDecoration(ctx, hint),
          onSubmitted: (v) => Navigator.pop(ctx, v)),
      const SizedBox(height: 16),
      PrimaryButton('Confirmar', () => Navigator.pop(ctx, ctl.text), expand: true),
      const SizedBox(height: 8),
      OutlineBtn('Cancelar', () => Navigator.pop(ctx), expand: true),
    ]),
  );
}

/// Compartilhar: link de edição + links somente leitura (Client View).
Future<void> showShareDialog(BuildContext context, BoardController c) {
  return showDialog<void>(context: context, builder: (_) => _ShareDialog(c: c, outer: context));
}

class _ShareDialog extends StatefulWidget {
  final BoardController c;
  final BuildContext outer;
  const _ShareDialog({required this.c, required this.outer});
  @override
  State<_ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<_ShareDialog> {
  final _label = TextEditingController();
  final _admin = TextEditingController();
  List<ShareLink> _links = [];
  String? _fresh; // URL recém-criada (exibida só agora)
  String? _error;
  bool _loaded = false;

  AppState get app => AppScope.of(context);
  String? get _adminToken => app.prefs.adminToken(widget.c.token);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      _refresh();
    }
  }

  Future<void> _refresh() async {
    final a = _adminToken;
    if (a == null || a.isEmpty) return;
    try {
      final l = await app.repo.listLinks(widget.c.access!, a);
      if (!mounted) return;
      setState(() {
        _links = l;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.status == 403 ? 'Token de administração inválido.' : e.message);
    }
  }

  Future<void> _create() async {
    try {
      final r = await app.repo.createLink(widget.c.access!, _adminToken!, _label.text.trim());
      _label.clear();
      setState(() => _fresh = r.url);
      _refresh();
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    }
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(context, 'Link copiado.');
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final admin = _adminToken;
    final hasAdmin = admin != null && admin.isNotEmpty && _error == null;
    final editorUrl = app.linkFor(widget.c.token);
    Widget linkRow(String url) => Row(children: [
          Expanded(child: SelectableText(url, style: TextStyle(fontSize: 12, color: p.text))),
          IconButton(tooltip: 'Copiar', icon: Icon(Icons.copy, size: 18, color: p.accent), onPressed: () => _copy(url)),
        ]);
    return StyledDialog(title: 'Compartilhar', width: 420, children: [
      Text('Link de edição (quem tiver pode editar)', style: TextStyle(color: p.muted, fontSize: 12)),
      linkRow(editorUrl),
      const Divider(height: 24),
      Text('Links somente leitura (Client View)', style: TextStyle(color: p.muted, fontSize: 12)),
      const SizedBox(height: 8),
      if (!hasAdmin) ...[
        Text(_error ?? 'Para gerar ou revogar links é preciso o token de administração, exibido só ao criar o quadro.',
            style: TextStyle(color: _error == null ? p.muted : TS.danger, fontSize: 12)),
        const SizedBox(height: 8),
        TextField(controller: _admin, decoration: fieldDecoration(context, 'Cole o token de administração')),
        const SizedBox(height: 8),
        OutlineBtn('Usar token', () async {
          await app.prefs.setAdminToken(widget.c.token, _admin.text.trim());
          setState(() => _error = null);
          _refresh();
        }, expand: true),
      ] else ...[
        if (_fresh != null)
          Container(
            padding: const EdgeInsets.all(10),
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(border: Border.all(color: p.accent), borderRadius: BorderRadius.circular(6)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Novo link — exibido só agora', style: TextStyle(color: p.accent, fontSize: 12, fontWeight: FontWeight.w500)),
              linkRow(_fresh!),
            ]),
          ),
        for (final l in _links)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l.label ?? 'Sem nome', style: TextStyle(color: p.text, fontSize: 13)),
            subtitle: Text(fmtDate(l.createdAt), style: TextStyle(color: p.muted, fontSize: 11)),
            trailing: l.revoked
                ? Text('revogado', style: TextStyle(color: p.muted, fontSize: 12))
                : TextButton(
                    onPressed: () async {
                      try {
                        await app.repo.revokeLink(widget.c.access!, admin, l.id);
                        _refresh();
                      } on ApiException catch (e) {
                        setState(() => _error = e.message);
                      }
                    },
                    child: const Text('Revogar', style: TextStyle(color: TS.danger, fontSize: 12))),
          ),
        if (_links.isEmpty) Text('Nenhum link ainda.', style: TextStyle(color: p.muted, fontSize: 12)),
        const SizedBox(height: 8),
        TextField(
            key: const Key('link-label'),
            controller: _label,
            maxLength: 60,
            buildCounter: _noCounter,
            decoration: fieldDecoration(context, 'Nome (ex.: Cliente - Apresentação)')),
        const SizedBox(height: 8),
        PrimaryButton('Gerar link somente leitura', _create, expand: true),
      ],
      const SizedBox(height: 12),
      OutlineBtn('Fechar', () => Navigator.pop(context), expand: true),
    ]);
  }
}

/// Item 6: depois de criar o quadro, mostra o link e o token de administração (antes ficavam só no aparelho;
/// sem cadastro, trocar de celular ou limpar o navegador fazia perder a administração para sempre).
Future<void> showBoardCreatedDialog(BuildContext context, {required String link, required String adminToken}) {
  void copy(BuildContext ctx, String text, String what) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(ctx, '$what copiado.');
  }

  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      final p = Palette.of(ctx);
      Widget row(String label, String value, Key key) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(color: p.muted, fontSize: 12)),
            Row(children: [
              Expanded(child: SelectableText(value, key: key, style: TextStyle(fontSize: 12.5, color: p.text, fontWeight: FontWeight.w500))),
              IconButton(tooltip: 'Copiar', icon: Icon(Icons.copy, size: 18, color: p.accent), onPressed: () => copy(ctx, value, label)),
            ]),
          ]);
      return StyledDialog(title: 'Quadro criado!', width: 420, children: [
        Text('Guarde estes dados. O TaskStream não tem cadastro, então não há como recuperá-los depois.',
            textAlign: TextAlign.center, style: TextStyle(color: p.muted, fontSize: 12)),
        const SizedBox(height: 14),
        row('Link do quadro (quem tiver pode editar)', link, const Key('created-link')),
        const SizedBox(height: 6),
        row('Token de administração (gera links de leitura e integrações)', adminToken, const Key('created-admin')),
        const SizedBox(height: 14),
        OutlineBtn('Copiar os dois', () => copy(ctx, 'TaskStream\nLink: $link\nToken de administração: $adminToken', 'Link e token'), expand: true),
        const SizedBox(height: 8),
        PrimaryButton('Abrir o quadro', () => Navigator.pop(ctx), expand: true, key: const Key('created-continue')),
      ]);
    },
  );
}
