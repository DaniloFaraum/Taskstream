import 'package:flutter/material.dart';
import '../theme.dart';
import 'nav.dart';
import 'widgets.dart';

/// Integrantes do grupo e orientador exibidos em "Quem somos": (nome, papel), iguais à capa da documentação.
const equipe = <(String, String)>[
  ('Arthur Stopa', 'Integrante'),
  ('Danilo Faraum', 'Integrante'),
  ('Lucas Isabel', 'Integrante'),
  ('Rafael Souza', 'Integrante'),
  ('Vinicius Alves', 'Integrante'),
  ('Elias Carneiro', 'Orientador'),
];

/// Quem somos: o porquê do produto, para quem ele é, no que acreditamos e quem fez.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final w = MediaQuery.sizeOf(context).width;
    Widget body(String t) => Text(t, style: TextStyle(fontSize: 15, height: 1.7, color: p.muted));

    const personas = [
      (
        Icons.work_outline,
        'Lucas Mendes, freelancer',
        'Dono de agência solo. Os clientes não querem criar conta: ele precisa mostrar o andamento por um link limpo, com Client View.'
      ),
      (
        Icons.group_outlined,
        'Camila Rocha, tech lead',
        'Lidera um time pequeno onde freelancers entram por pouco tempo. Quer onboarding imediato, e CLI e GitHub mantendo o board em dia.'
      ),
      (Icons.visibility_outlined, 'O cliente', 'Quer acompanhar o andamento sem poder mexer em nada. Recebe um link somente leitura que pode ser revogado.'),
    ];
    const values = [
      (Icons.bolt_outlined, 'Acesso imediato', 'Do clique ao quadro em segundos. O link é a chave: nada de onboarding.'),
      (Icons.sync_rounded, 'Colaboração ao vivo', 'Todo mundo vê o mesmo quadro, na mesma hora, com aviso de quem mudou o quê.'),
      (Icons.shield_outlined, 'Privacidade por padrão', 'Não pedimos nome, e-mail nem senha. Os links ficam guardados só como hash.'),
    ];

    Widget feature((IconData, String, String) f) => SiteCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            IconBadge(f.$1),
            const SizedBox(height: 14),
            Text(f.$2, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.text)),
            const SizedBox(height: 6),
            Text(f.$3, style: TextStyle(fontSize: 13.5, height: 1.55, color: p.muted)),
          ]),
        );

    return SitePage(
      active: SiteRoutes.about,
      children: [
        // ---------------------------------------------------------- abertura
        Section(
          top: w < 600 ? 32 : 64,
          child: LayoutBuilder(builder: (context, cons) {
            final intro = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SectionTitle(eyebrow: 'Quem somos', title: 'Fazemos o Kanban que abre na hora', big: true),
              const SizedBox(height: 16),
              body('O TaskStream nasceu de uma frustração simples: para organizar um projeto com outras pessoas, '
                  'as ferramentas conhecidas pedem cadastro, plano e convite para cada participante antes da primeira tarefa. '
                  'Nós invertemos a ordem — primeiro o quadro, depois (se precisar) o resto.'),
            ]);
            final stat = SiteCard(
              padding: const EdgeInsets.all(26),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final (n, l) in const [
                  ('0', 'cadastros para começar'),
                  ('1', 'link para chamar a equipe'),
                  ('22', 'caracteres aleatórios em cada link')
                ]) ...[
                  Text(n, style: TextStyle(fontSize: 34, fontWeight: FontWeight.w600, color: p.accent, height: 1.1)),
                  Text(l, style: TextStyle(fontSize: 13, color: p.muted)),
                  if (n != '22') const SizedBox(height: 16),
                ],
              ]),
            );
            return cons.maxWidth >= 860
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [Expanded(flex: 3, child: intro), const SizedBox(width: 56), Expanded(flex: 2, child: stat)])
                : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [intro, const SizedBox(height: 28), stat]);
          }),
        ),
        // ---------------------------------------------------------- para quem
        Section(
          top: 80,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SectionTitle(eyebrow: 'Para quem', title: 'Pensado a partir de três personas'),
            const SizedBox(height: 28),
            ResponsiveGrid(children: [for (final f in personas) feature(f)]),
          ]),
        ),
        // ---------------------------------------------------------- valores
        Section(
          top: 80,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SectionTitle(eyebrow: 'No que acreditamos', title: 'Três princípios guiam cada decisão'),
            const SizedBox(height: 28),
            ResponsiveGrid(children: [for (final f in values) feature(f)]),
          ]),
        ),
        // ---------------------------------------------------------- equipe
        Section(
          top: 80,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SectionTitle(eyebrow: 'A equipe', title: 'Um projeto da FATEC Osasco'),
            const SizedBox(height: 28),
            ResponsiveGrid(children: [
              SiteCard(
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const IconBadge(Icons.school_outlined),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('FATEC Osasco', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.text)),
                      const SizedBox(height: 4),
                      Text('Tecnologia em Desenvolvimento de Software Multiplataforma · Projeto de Desenvolvimento Mobile · 2º semestre de 2026',
                          style: TextStyle(fontSize: 13, height: 1.55, color: p.muted)),
                    ]),
                  ),
                ]),
              ),
              for (final (nome, papel) in equipe)
                SiteCard(
                  child: Row(children: [
                    CircleAvatar(
                      radius: 22,
                      backgroundColor: p.accent.withOpacity(0.15),
                      child: Text(nome.isEmpty ? '?' : nome[0], style: TextStyle(color: p.accent, fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(nome, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.text)),
                        Text(papel, style: TextStyle(fontSize: 13, color: p.muted)),
                      ]),
                    ),
                  ]),
                ),
            ]),
            const SizedBox(height: 40),
            Center(
              child: Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
                OutlineBtn('Perguntas frequentes', () => goTo(context, SiteRoutes.faq)),
                PrimaryButton('Criar um quadro', () => Navigator.of(context).pushNamedAndRemoveUntil(SiteRoutes.home, (_) => false, arguments: 'create')),
              ]),
            ),
          ]),
        ),
      ],
    );
  }
}
