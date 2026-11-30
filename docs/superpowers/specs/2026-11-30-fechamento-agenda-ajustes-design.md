# Fechamento da agenda — ajustes pós-publicação

Data: 2026-11-30. Continuação de `2026-11-26-agenda-busca-aluno-e-fechamento-design.md` (Parte 2, em produção via PR #73).

## Por quê
O fechamento da agenda foi publicado com alguns pontos menores conhecidos. O usuário quer todos resolvidos, e quer que a **gestão** feche o Natal (pendente desde a publicação) pela tela, conferindo antes quem será desmarcado — "para não desmarcar alguém sem querer sem eles terem essa noção".

## O que muda
1. **Aplicar fechamento pendente pela tela.** Na lista "Fechamentos futuros" da Agenda, fechamento com `aplicado_em IS NULL` aparece como **Pendente** com o botão **Ver prévia e aplicar** → mostra a prévia de sempre ("Vai desmarcar N alunas em M aulas…" + leads) → **Aplicar** (confirmação, travado contra clique duplo). Banco: RPC admin `aplicar_fechamento(p_id)` em cima de `_aplicar_fechamento`. O Natal (id 15 em produção) **não** é aplicado por nós: a gestão aplica.
2. **Horário de Brasília no front.** Tudo que compara horário (`fechamentoDaAula` "começa depois de criado", `slotFechado`) calcula no fuso `America/Sao_Paulo`, independentemente do fuso do navegador.
3. **Reabrir criterioso + aviso para a gestão.** Ao reabrir, só volta a ficar marcada quem: está ativa (`alunos.ativo`), tem o plano da aula válido no dia (início/fim/encerrado), não está em pausa e — **só para aula avulsa/agendamento** — ainda tem cota na semana (`planos.frequencia_semanal`, mesma contagem do agendamento). *Decisão minha:* turma fixa não passa pela cota (é o horário contratado), inclusive a já gerada pela rotina diária (`origem = 'fixo'`). Avulsa que não volta continua com a aula em haver. Turma fixa que não volta (inativa, plano, pausa) tem a linha apagada, para as regras diárias da turma fixa decidirem de novo; turma fixa já gerada sem motivo volta a ficar marcada. *Decisão do usuário (30/11):* avulsa tem a mesma tolerância do app — o plano conta como ativo até `data_fim + 4`; turma fixa para no `data_fim`. `reabrir_fechamento` devolve também `nao_remarcadas: [{aluno_id, nome, data_aula, horario, atividade, motivo}]` com motivo em texto ("Aluna inativa", "Plano não está ativo nesse dia", "Plano pausado nesse dia", "Sem cota na semana"); a tela mostra essa lista **só para a gestão** logo após reabrir. A aluna não recebe aviso.
4. **Clique em "hoje" na visão de mês** com fechamento de dia inteiro criado hoje: mostra "Agenda fechada: <motivo>" em vez de abrir "Nova aula" (na visão de mês o clique representa o dia inteiro, não 00:00).
5. **Importar feriados** fica desabilitado enquanto a lista de fechamentos estiver carregando **ou recarregando**, para não oferecer de novo um feriado recém-criado.
6. **Segundo aviso ao professor.** Ao aplicar um fechamento, a notificação `agenda_fechada` conta só as aulas desmarcadas **nessa aplicação** (e não sai se forem zero) — linhas que o reabrir religou a um fechamento pendente não geram aviso repetido.
7. **Prévia atrasada.** Fechar/limpar o formulário invalida qualquer prévia ainda carregando (mesmo contador de pedidos).
8. **Testes de tela.** Adicionar `@testing-library/react` + `jsdom` só como dependências de teste (ambiente `jsdom` apenas nos arquivos de teste de componente/hook). Cobrir: bloqueio de agendamento em data fechada (`useAgendamento`), trava de clique duplo e prévia atrasada (`ModalFechamentos`), aplicar pendente e lista de não remarcadas.

## Abordagens
- Aplicar pendente: botão na lista (escolhida) vs. a gestão criar outro fechamento por cima (duplica o fechamento).
- Reabrir: regra no banco devolvendo a lista (escolhida) vs. checar no front (frágil: plano, pausa e cota vivem no banco).
- Segundo aviso: contar só as desmarcações da aplicação (escolhida) vs. proibir religar a pendente (reabrir do feriado deixaria de devolver essas aulas).
- Testes: biblioteca de testes de componente (escolhida) vs. só funções puras (não pega erro de tela como a prévia atrasada).

## Fora do escopo
Aviso para a aluna sobre não remarcação; cota mensal (não existe); aplicar o Natal por SQL.

## Restrições
Mudanças de banco numa migration nova (+ down), testadas no staging antes; produção só com confirmação. PR como rascunho até a migration estar em produção (o merge publica o front).

## Fica para o construtor
Layout exato do selo "Pendente" e da lista de não remarcadas; textos dos toasts; como reaproveitar a contagem de cota existente (`_uso_semanal` / regra do agendamento).
