import 'package:flutter/material.dart';
import '../theme.dart';
import 'nav.dart';
import 'widgets.dart';

/// Perguntas frequentes, agrupadas por tema (antes era um diálogo com 3 respostas).
class FaqPage extends StatelessWidget {
  const FaqPage({super.key});

  static const groups = <(String, IconData, List<(String, String)>)>[
    (
      'Começando',
      Icons.rocket_launch_outlined,
      [
        (
          'Preciso criar conta?',
          'Não. O TaskStream não tem cadastro: ao criar um quadro você recebe um link, e quem tem esse link acessa o quadro. Sem e-mail, sem senha.'
        ),
        ('Preciso instalar alguma coisa?', 'Não. O TaskStream abre direto no navegador, no computador ou no celular. Basta o link.'),
        (
          'Funciona no celular?',
          'Sim. O quadro se adapta à tela: as colunas ocupam a largura do celular e as ações ficam no menu ⋮ "Mais opções". Para mover um card sem arrastar, abra-o e troque o Progress.'
        ),
      ]
    ),
    (
      'Compartilhar',
      Icons.share_outlined,
      [
        (
          'Como chamo minha equipe?',
          'Copie o link do quadro (em Compartilhar ou no navegador) e envie. Quem abrir o link pode editar e vê as mudanças dos outros na hora.'
        ),
        (
          'Como mostro o quadro ao cliente sem ele editar?',
          'Em Compartilhar, dê um nome ao link (ex.: "Cliente") e toque em "Gerar link somente leitura". O cliente vê o quadro em modo Client View, sem botões de edição.'
        ),
        (
          'Dá para cancelar um link que já enviei?',
          'Links somente leitura podem ser revogados em Compartilhar: quem estiver com o quadro aberto perde o acesso na hora. O link de edição não é revogável, então envie-o só para a equipe.'
        ),
        (
          'O que é o Modo Apresentação?',
          'Uma visão em tela cheia, com letras maiores e sem botões, para mostrar o andamento em reuniões. Saia com Esc ou pelo botão "Sair da apresentação".'
        ),
      ]
    ),
    (
      'Segurança e dados',
      Icons.lock_outline,
      [
        (
          'Meus quadros estão seguros?',
          'Cada link tem 22 caracteres aleatórios — impossível de adivinhar. O servidor guarda só o hash (SHA-256) dos links, nunca o link em si.'
        ),
        (
          'O que é o token de administração?',
          'Um segundo código mostrado só ao criar o quadro. Ele permite gerar e revogar links somente leitura e usar as integrações. Guarde-o junto com o link (o botão "Copiar os dois" ajuda).'
        ),
        (
          'Perdi o link do quadro. E agora?',
          'Veja "Seus quadros" na página inicial: os quadros que você abriu ficam salvos neste dispositivo. Como não há cadastro, não existe recuperação por e-mail — por isso o app mostra o link e o token logo ao criar.'
        ),
      ]
    ),
    (
      'Recursos',
      Icons.tune,
      [
        (
          'Consigo trazer meus quadros do Trello?',
          'Sim. No quadro, abra Integrações → Trello e envie o arquivo JSON exportado do Trello ou informe a chave e o token da API. A importação mostra o progresso ao vivo e pode ser repetida sem duplicar cards.'
        ),
        (
          'Existe atalho de teclado?',
          'No computador: N cria uma task, / vai para a busca, Esc limpa a busca ou sai da apresentação. Na task, Enter salva o título e Ctrl+Enter salva de qualquer campo.'
        ),
        (
          'O que significam os avisos coloridos nos cards?',
          'Vermelho: a task passou do prazo ("Atrasada N dias"). Âmbar: vence hoje, amanhã ou em 2 dias. Tasks na coluna concluída (Done) não recebem aviso.'
        ),
      ]
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final w = MediaQuery.sizeOf(context).width;
    var n = 0;
    final list = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (g, icon, qs) in groups) ...[
        Padding(
          padding: const EdgeInsets.only(top: 28, bottom: 12),
          child: Row(children: [
            IconBadge(icon, size: 34),
            const SizedBox(width: 10),
            Text(g, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.text)),
          ]),
        ),
        for (final (q, a) in qs) _Question(key: Key('faq-${n++}'), q: q, a: a, initiallyExpanded: n == 1),
      ],
    ]);

    return SitePage(
      active: SiteRoutes.faq,
      children: [
        Section(
          top: w < 600 ? 32 : 64,
          maxWidth: 820,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SectionTitle(
              eyebrow: 'FAQ',
              title: 'Perguntas frequentes',
              subtitle: 'O essencial sobre acesso sem cadastro, compartilhamento, segurança e recursos do TaskStream.',
              big: true,
            ),
            list,
            const SizedBox(height: 40),
            SiteCard(
              child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 14, spacing: 16, children: [
                Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text('Não achou sua resposta?', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.text)),
                  const SizedBox(height: 4),
                  Text('O jeito mais rápido de entender é testar: leva 10 segundos.', style: TextStyle(fontSize: 13, color: p.muted)),
                ]),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  OutlineBtn('Quem somos', () => goTo(context, SiteRoutes.about)),
                  PrimaryButton('Criar um quadro', () => Navigator.of(context).pushNamedAndRemoveUntil(SiteRoutes.home, (_) => false, arguments: 'create')),
                ]),
              ]),
            ),
          ]),
        ),
      ],
    );
  }
}

class _Question extends StatelessWidget {
  final String q, a;
  final bool initiallyExpanded;
  const _Question({super.key, required this.q, required this.a, this.initiallyExpanded = false});
  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: p.dark ? Colors.transparent : p.border));
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          shape: shape,
          collapsedShape: shape,
          backgroundColor: p.panel,
          collapsedBackgroundColor: p.panel,
          iconColor: p.accent,
          collapsedIconColor: p.muted,
          tilePadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
          expandedAlignment: Alignment.centerLeft,
          title: Text(q, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500, color: p.text)),
          children: [Text(a, style: TextStyle(fontSize: 13.5, height: 1.6, color: p.muted))],
        ),
      ),
    );
  }
}
