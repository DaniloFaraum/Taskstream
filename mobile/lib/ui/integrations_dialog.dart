import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../app.dart';
import '../controller.dart';
import '../models.dart';
import '../theme.dart';
import 'widgets.dart';

/// Arquivo escolhido pelo usuário (injetável nos testes).
typedef PickedFile = ({String name, List<int> bytes});

Future<PickedFile?> _defaultPick() async {
  final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['json'], withData: true);
  final f = r?.files.single;
  if (f == null || f.bytes == null) return null;
  return (name: f.name, bytes: f.bytes!);
}

Future<PickedFile?> Function() pickTrelloFile = _defaultPick;

const _maxExport = 20 * 1024 * 1024;

/// Integrações (Item 5): importar do Trello, tokens da CLI e webhook do GitHub.
Future<void> showIntegrationsDialog(BuildContext context, BoardController c) =>
    showDialog<void>(context: context, builder: (_) => _IntegrationsDialog(c: c, outer: context));

class _IntegrationsDialog extends StatefulWidget {
  final BoardController c;
  final BuildContext outer;
  const _IntegrationsDialog({required this.c, required this.outer});
  @override
  State<_IntegrationsDialog> createState() => _IntegrationsDialogState();
}

class _IntegrationsDialogState extends State<_IntegrationsDialog> {
  String _tab = 'trello';
  String _mode = 'file'; // file | api
  PickedFile? _file;
  final _board = TextEditingController();
  final _key = TextEditingController();
  final _token = TextEditingController();
  final _admin = TextEditingController();
  final _cliName = TextEditingController();
  String? _error;
  bool _busy = false;

  List<CliToken>? _cli;
  String? _freshCli;
  GitHubSetup? _gh;
  String? _openedCol;
  String? _mergedCol;

  AppState get app => AppScope.of(context);
  BoardController get c => widget.c;
  String? get _adminToken {
    final t = app.prefs.adminToken(c.token);
    return t == null || t.isEmpty ? null : t;
  }

  @override
  void dispose() {
    for (final t in [_board, _key, _token, _admin, _cliName]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() fn) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await fn();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.status == 403 ? 'Token de administração inválido.' : e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Não foi possível concluir. Verifique a conexão.');
    }
    if (mounted) setState(() => _busy = false);
  }

  // ------------------------------------------------------------------ Trello
  Future<void> _pick() async {
    final f = await pickTrelloFile();
    if (f == null) return;
    setState(() {
      _error = f.bytes.length > _maxExport ? 'O arquivo passa de 20 MB.' : null;
      _file = f.bytes.length > _maxExport ? null : f;
    });
  }

  Future<void> _import() => _run(() async {
        if (_mode == 'file') {
          if (_file == null) throw const ApiException(422, 'Escolha o arquivo .json exportado do Trello.');
          await c.startImport(exportJson: utf8.decode(_file!.bytes, allowMalformed: true));
        } else {
          if (_board.text.trim().isEmpty || _key.text.trim().isEmpty || _token.text.trim().isEmpty) {
            throw const ApiException(422, 'Preencha o quadro, a chave e o token do Trello.');
          }
          await c.startImport(trelloBoard: _board.text.trim(), apiKey: _key.text.trim(), apiToken: _token.text.trim());
        }
        if (!mounted) return;
        Navigator.pop(context);
        showToast(widget.outer, 'Importação iniciada. Os cards aparecem no quadro conforme chegam.');
      });

  Widget _trello(Palette p) {
    final running = c.importJob != null && !c.importJob!.done;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Traga listas, cards, etiquetas, checklists e vencimentos de um quadro do Trello. Importar de novo atualiza o que mudou, sem duplicar.',
          style: TextStyle(color: p.muted, fontSize: 12)),
      const SizedBox(height: 12),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'file', label: Text('Arquivo JSON'), icon: Icon(Icons.upload_file, size: 16)),
          ButtonSegment(value: 'api', label: Text('API do Trello'), icon: Icon(Icons.cloud_outlined, size: 16)),
        ],
        selected: {_mode},
        showSelectedIcon: false,
        onSelectionChanged: (s) => setState(() {
          _mode = s.first;
          _error = null;
        }),
      ),
      const SizedBox(height: 12),
      if (_mode == 'file') ...[
        Text('No Trello: Menu do quadro > Imprimir, exportar e compartilhar > Exportar como JSON.', style: TextStyle(color: p.muted, fontSize: 11.5)),
        const SizedBox(height: 8),
        OutlineBtn(_file == null ? 'Escolher arquivo .json' : 'Trocar arquivo', _busy ? null : _pick, expand: true, key: const Key('pick-file')),
        if (_file != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('${_file!.name} · ${(_file!.bytes.length / 1024).toStringAsFixed(0)} KB',
                key: const Key('picked-name'), style: TextStyle(color: p.text, fontSize: 12)),
          ),
      ] else ...[
        TextField(key: const Key('trello-board'), controller: _board, decoration: fieldDecoration(context, 'URL ou id do quadro (trello.com/b/...)')),
        const SizedBox(height: 8),
        TextField(key: const Key('trello-key'), controller: _key, decoration: fieldDecoration(context, 'API key (trello.com/power-ups/admin)')),
        const SizedBox(height: 8),
        TextField(key: const Key('trello-token'), controller: _token, obscureText: true, decoration: fieldDecoration(context, 'Token de acesso')),
        const SizedBox(height: 4),
        Text('A chave e o token só são usados nesta importação; o TaskStream não os guarda.', style: TextStyle(color: p.muted, fontSize: 11)),
      ],
      const SizedBox(height: 12),
      PrimaryButton(running ? 'Importação em andamento…' : 'Importar', running || _busy ? null : _import, expand: true, key: const Key('do-import')),
    ]);
  }

  // ------------------------------------------------------------------ administrador (CLI e GitHub)
  Widget _adminGate(Palette p) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Precisa do token de administração, exibido só ao criar o quadro.', style: TextStyle(color: p.muted, fontSize: 12)),
        const SizedBox(height: 8),
        TextField(key: const Key('admin-field'), controller: _admin, decoration: fieldDecoration(context, 'Cole o token de administração')),
        const SizedBox(height: 8),
        OutlineBtn('Usar token', () async {
          await app.prefs.setAdminToken(c.token, _admin.text.trim());
          setState(() {
            _cli = null;
            _error = null;
          });
        }, expand: true),
      ]);

  Future<void> _loadCli() => _run(() async {
        final l = await app.repo.listCliTokens(c.access!, _adminToken!);
        if (mounted) setState(() => _cli = l);
      });

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(context, 'Copiado.');
  }

  Widget _copyRow(Palette p, String text, {Key? key}) => Row(children: [
        Expanded(child: SelectableText(text, key: key, style: TextStyle(fontSize: 12, color: p.text))),
        IconButton(tooltip: 'Copiar', icon: Icon(Icons.copy, size: 18, color: p.accent), onPressed: () => _copy(text)),
      ]);

  Widget _cliTab(Palette p) {
    if (_adminToken == null) return _adminGate(p);
    if (_cli == null && !_busy && _error == null) WidgetsBinding.instance.addPostFrameCallback((_) => _loadCli());
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Tokens para a CLI (tscli) editar este quadro pelo terminal. As ações aparecem como "CLI · nome".', style: TextStyle(color: p.muted, fontSize: 12)),
      const SizedBox(height: 8),
      if (_freshCli != null)
        Container(
          padding: const EdgeInsets.all(10),
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(border: Border.all(color: p.accent), borderRadius: BorderRadius.circular(6)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Novo token — exibido só agora', style: TextStyle(color: p.accent, fontSize: 12, fontWeight: FontWeight.w500)),
            _copyRow(p, _freshCli!, key: const Key('cli-token')),
            Text('TASKSTREAM_TOKEN=$_freshCli tscli show', style: TextStyle(fontFamily: 'monospace', fontSize: 11, color: p.muted)),
          ]),
        ),
      for (final t in _cli ?? const <CliToken>[])
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(t.name, style: TextStyle(color: p.text, fontSize: 13)),
          subtitle: Text(t.lastUsedAt == null ? 'nunca usado' : 'usado em ${fmtDate(t.lastUsedAt!)}', style: TextStyle(color: p.muted, fontSize: 11)),
          trailing: t.revoked
              ? Text('revogado', style: TextStyle(color: p.muted, fontSize: 12))
              : TextButton(
                  onPressed: () => _run(() async {
                        await app.repo.revokeCliToken(c.access!, _adminToken!, t.id);
                        final l = await app.repo.listCliTokens(c.access!, _adminToken!);
                        if (mounted) setState(() => _cli = l);
                      }),
                  child: const Text('Revogar', style: TextStyle(color: TS.danger, fontSize: 12))),
        ),
      if (_cli != null && _cli!.isEmpty) Text('Nenhum token ainda.', style: TextStyle(color: p.muted, fontSize: 12)),
      const SizedBox(height: 8),
      TextField(key: const Key('cli-name'), controller: _cliName, maxLength: 60, decoration: fieldDecoration(context, 'Nome (ex.: Notebook da Camila)')),
      PrimaryButton(
          'Gerar token da CLI',
          _busy
              ? null
              : () => _run(() async {
                    final name = _cliName.text.trim();
                    if (name.isEmpty) throw const ApiException(422, 'Dê um nome ao token.');
                    final (_, token) = await app.repo.createCliToken(c.access!, _adminToken!, name);
                    final l = await app.repo.listCliTokens(c.access!, _adminToken!);
                    _cliName.clear();
                    if (mounted) {
                      setState(() {
                        _freshCli = token;
                        _cli = l;
                      });
                    }
                  }),
          expand: true),
    ]);
  }

  String? _guessCol(List<String> hints, {bool last = false}) {
    for (final h in hints) {
      for (final col in c.columns) {
        if (col.title.toLowerCase().contains(h)) return col.id;
      }
    }
    if (c.columns.isEmpty) return null;
    return last ? c.columns.last.id : c.columns[c.columns.length > 2 ? 2 : 0].id;
  }

  Widget _github(Palette p) {
    if (_adminToken == null) return _adminGate(p);
    _openedCol ??= _guessCol(['progress', 'fazendo', 'andamento']);
    _mergedCol ??= _guessCol(['done', 'conclu', 'feito'], last: true);
    Widget pick(String label, String? value, ValueChanged<String?> on) => DropdownButtonFormField<String>(
          value: value,
          isExpanded: true,
          decoration: fieldDecoration(context, label).copyWith(labelText: label),
          dropdownColor: p.bar,
          style: TextStyle(color: p.text, fontFamily: 'Poppins', fontSize: 13),
          items: [for (final col in c.columns) DropdownMenuItem(value: col.id, child: Text(col.title))],
          onChanged: on,
        );
    if (_gh != null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('No GitHub: Settings > Webhooks > Add webhook. Content type application/json, evento "Pull requests". Segredo exibido só agora.',
            style: TextStyle(color: p.muted, fontSize: 12)),
        const SizedBox(height: 8),
        Text('Payload URL', style: TextStyle(color: p.muted, fontSize: 11)),
        _copyRow(p, _gh!.webhookUrl, key: const Key('gh-url')),
        Text('Secret', style: TextStyle(color: p.muted, fontSize: 11)),
        _copyRow(p, _gh!.secret),
        Text('Cite o código do card (ex.: TS-3) no título ou na branch do PR.', style: TextStyle(color: p.muted, fontSize: 11.5)),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Move cards automaticamente quando um PR cita o código do card (TS-n) no título ou na branch.', style: TextStyle(color: p.muted, fontSize: 12)),
      const SizedBox(height: 10),
      pick('PR aberto move para', _openedCol, (v) => setState(() => _openedCol = v)),
      const SizedBox(height: 8),
      pick('PR com merge move para', _mergedCol, (v) => setState(() => _mergedCol = v)),
      const SizedBox(height: 12),
      PrimaryButton(
          'Conectar GitHub',
          _busy || _openedCol == null || _mergedCol == null
              ? null
              : () => _run(() async {
                    final r = await app.repo.connectGitHub(c.access!, _adminToken!, openedColumnId: _openedCol!, mergedColumnId: _mergedCol!);
                    if (mounted) setState(() => _gh = r);
                  }),
          expand: true,
          key: const Key('gh-connect')),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return StyledDialog(title: 'Integrações', width: 460, children: [
      Wrap(alignment: WrapAlignment.center, spacing: 8, children: [
        for (final (id, label) in const [('trello', 'Trello'), ('cli', 'CLI'), ('github', 'GitHub')])
          ChoiceChip(
            key: Key('tab-$id'),
            label: Text(label),
            selected: _tab == id,
            onSelected: (_) => setState(() {
              _tab = id;
              _error = null;
            }),
          ),
      ]),
      const SizedBox(height: 14),
      switch (_tab) { 'cli' => _cliTab(p), 'github' => _github(p), _ => _trello(p) },
      if (_error != null)
        Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(_error!, key: const Key('integrations-error'), style: const TextStyle(color: TS.danger, fontSize: 12))),
      const SizedBox(height: 12),
      OutlineBtn('Fechar', () => Navigator.pop(context), expand: true),
    ]);
  }
}

/// Faixa de progresso da importação (vista por todos que estão com o quadro aberto).
class ImportBanner extends StatelessWidget {
  final BoardController c;
  const ImportBanner({super.key, required this.c});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final j = c.importJob!;
    final failed = j.status == 'failed';
    final text = switch (j.status) {
      'completed' => 'Importação do Trello concluída: ${j.stat('cards')} cards novos, ${j.stat('updated')} atualizados'
          '${j.stat('skipped') > 0 ? ', ${j.stat('skipped')} ignorados (arquivados ou excluídos aqui)' : ''}.',
      'failed' => 'A importação falhou: ${j.error ?? 'erro desconhecido'}',
      _ => 'Importando do Trello… ${j.percent}%',
    };
    return Container(
      key: const Key('import-banner'),
      margin: const EdgeInsets.fromLTRB(24, 4, 24, 0),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: failed ? TS.danger.withOpacity(0.12) : (p.dark ? const Color(0xFF2C2D30) : const Color(0xFFEDE7F9)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(text, style: TextStyle(fontSize: 12, color: failed ? TS.danger : p.text)),
            if (!j.done) ...[
              const SizedBox(height: 6),
              LinearProgressIndicator(value: j.percent / 100, minHeight: 4, color: p.accent, backgroundColor: p.border),
            ],
          ]),
        ),
        if (j.done) IconButton(tooltip: 'Fechar', icon: Icon(Icons.close, size: 16, color: p.muted), onPressed: c.dismissImport),
      ]),
    );
  }
}
