# Desativar aluno libera a grade fixa e recorrente "a registrar" — design

- **Data:** 2026-12-26
- **Status:** aprovado em 2026-12-26.
- **Origem:** dois pedidos do cliente. São duas entregas independentes.

## 1. Por quê

1. Desativar um aluno só muda `alunos.ativo`. O horário em `agenda_fixa` fica, aparece na grade e ocupa vaga em `verificar_disponibilidade_v2`. Em 26/12/2026 há dois casos em produção: alunos #23 e #154.
2. No plano recorrente, às vezes o cartão não passa e a gestão precisa chamar o aluno. Hoje nada mostra o mês que não foi registrado:
   - desde a ILU-116 nenhuma cobrança nasce sozinha, então o mês sem registro não tem linha nenhuma;
   - o selo "Em dia" (`situacaoPlano`, `calcularStatusVencimento`) só olha `data_fim` do plano;
   - Comissões olha a mensalidade paga e diz "Mês não pago". Daí a divergência que o cliente viu na aluna #93.

**Sucesso:** aluno desativado some da grade na hora. Todo mês recorrente sem registro aparece para a gestão, e nenhuma tela mostra "Em dia" para quem tem mês vencido sem pagamento.

## 2. Fora do escopo

- Criar cobrança sozinho (decisão do usuário na ILU-116, mantida em 26/12/2026).
- Bloquear agendamento por mês não registrado. A regra dos 5 dias após o fim do plano não muda.
- Mudar regra ou valor de comissão.
- Mostrar "a registrar" no portal do aluno. É controle interno da gestão.

## 3. Entrega A — desativar aluno

- Gatilho no banco quando `alunos.ativo` passa de verdadeiro para falso, para valer em qualquer tela:
  - apaga as linhas de `agenda_fixa` do aluno;
  - cancela as `presencas` com status `agendado` de hoje (Brasília) em diante, com motivo "Aluno desativado".
- Histórico de presenças, planos, modalidades e cobranças não mudam.
- Reativar não devolve horários. A gestão escolhe de novo no perfil.
- A confirmação de "Desativar" avisa que os horários fixos e as aulas futuras serão removidos. A de "Reativar" avisa que os horários precisam ser escolhidos de novo.
- A mesma migration limpa os alunos que já estão inativos (hoje, 2 horários).

## 4. Entrega B — recorrente "a registrar"

### 4.1 Regra

Um mês está "a registrar" quando todas valem:

- o aluno está ativo e não é bolsista;
- o ciclo que vale naquela data é `recorrente` e não está cancelado. Com mais de um ciclo no mesmo plano, vale o de início mais recente; empate, o não finalizado;
- o vencimento do mês é o "aniversário" do ciclo (`data_inicio` + k meses), antes de `data_fim`;
- a data não cai em pausa do plano nem depois de `encerrado_em`;
- não existe mensalidade `regular` ou `plano_livre` daquele plano, paga ou em aberto, com vencimento naquele mês. É o mesmo critério de mês usado em Comissões;
- o mês não foi dispensado (4.3);
- o mês é de 11/2026 (`configuracoes_repasse.corte_competencia`) até o mês atual. Mês futuro não aparece.

A regra fica numa função só no banco, restrita à gestão, e todas as telas leem dela. Valor sugerido: o do ciclo (`historico_planos.valor_pago`), que é o negociado.

Conferida em produção, só leitura, em 26/12/2026: aponta 6 meses de 4 alunos (2 em novembro, 4 em dezembro), os mesmos achados à mão, sem falso alerta para quem pagou à vista.

### 4.2 Telas

- **Financeiro:** quadro "A registrar" acima da tabela, com os meses do período escolhido, e aviso quando houver meses anteriores pendentes. Não entra nos totais de Recebido, Pendente e Atrasado, porque ainda não é cobrança.

  ```
  A registrar em dezembro (2)                        R$ 500,00
  Aluna Exemplo      2x Treino Semestral   venc. 06/12   R$ 225,00
                                      [Registrar pagamento] [Dispensar]
  ```

- **Perfil do aluno:** o mesmo quadro na aba Financeiro, com todos os meses dele. No cartão do plano, "Em dia" vira "A registrar: dez/2026".
- **Lista de alunos:** "Em dia" vira "A registrar" a partir do dia do vencimento.
- **Cobrança em aberto já vencida:** o selo vira "Pagamento atrasado", também no à vista. Plano vencido, vencendo ou pausado mantém o selo de hoje, e o de pagamento aparece junto.
- **Dashboard:** a frase "Todos os alunos estão em dia" só aparece sem atraso e sem mês a registrar vencido. Havendo mês a registrar, mostra a quantidade com link para o Financeiro.

### 4.3 Ações

- **Registrar pagamento:** abre o Novo lançamento preenchido com aluno, plano, vencimento e valor. A gestão confirma forma e data. Só então nasce a mensalidade paga, com a comissão pelo caminho de hoje.
  - Nesse caminho, o formulário não seleciona sozinho uma cobrança em aberto de outro mês, e "só este mês" vem marcado.
  - Se o cartão não passou, a opção "Fica em aberto", que já existe, cria a cobrança, que passa a aparecer como pendente ou atrasada.
- **Dispensar mês** (proposta minha): para mês que não será cobrado. Pede um motivo e guarda quem dispensou, numa tabela nova por plano e mês. Pode ser desfeito. Não cria pagamento nem comissão. Sem isso, o aviso ficaria para sempre, ou a gestão teria que lançar um pagamento falso.

## 5. Abordagens consideradas

1. **Aviso calculado na hora (escolhida pelo usuário em 26/12/2026).** Nada é gravado até a gestão agir, e não há cobrança para limpar em pausa, troca ou encerramento. Em troca, o mês não entra nos totais do Financeiro.
2. **Cobrança pendente criada todo mês.** Entraria nos totais, mas volta o que foi desligado na ILU-116 e exige limpar cobranças quando o plano muda.
3. **Só trocar o texto do selo.** Menor, mas não diz qual mês falta nem dá controle.

Para a entrega A, o gatilho no banco foi preferido a fazer a limpeza na tela: a tela pode falhar no meio e deixar o aluno inativo ainda na grade.

## 6. Entrega e testes

- Duas migrations com "down" e teste SQL, primeiro em staging. Produção só com confirmação do usuário, e antes do merge do frontend.
- Testes da regra: à vista, renovação no meio do ciclo, fim de mês (dia 31), pausa, encerramento, dois planos, cobrança em aberto no mês, bolsista, dispensa.
- Testes da entrega A: horários e reservas removidos, histórico intacto, reativar não devolve, editar outro campo não dispara.
- Os meses pendentes em produção não são corrigidos pelo sistema: a gestão confere e registra ou dispensa cada um.
