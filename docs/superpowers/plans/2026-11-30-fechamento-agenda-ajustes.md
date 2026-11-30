# Fechamento da agenda — ajustes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Resolver os pontos menores do fechamento da agenda e dar à gestão um jeito de aplicar pela tela um fechamento pendente (o Natal), conferindo a prévia antes.

**Architecture:** Uma migration nova ajusta três funções do banco (aplicar pela tela, aviso ao professor só do que foi desmarcado na aplicação, reabrir criterioso que devolve quem não voltou). No front, as comparações de horário passam a ser feitas em "relógio de São Paulo" (strings `yyyy-MM-dd HH:mm:ss`), sem depender do fuso do navegador; a tela de fechamentos ganha "Pendente — ver prévia e aplicar" e a lista de não remarcadas; testes de componente entram com Testing Library + jsdom só nos arquivos de teste.

**Tech Stack:** Postgres/Supabase (migration + down, testes SQL no staging), React + React Query, vitest, `@testing-library/react` + `jsdom` (devDependencies).

**Spec:** `docs/superpowers/specs/2026-11-30-fechamento-agenda-ajustes-design.md` (base: `docs/superpowers/specs/2026-11-26-agenda-busca-aluno-e-fechamento-design.md`, Parte 2).

## Global Constraints

- Banco: migration nova `supabase/migrations/20261201120000_fechamento_agenda_ajustes2.sql` + down de mesmo nome em `supabase/migrations-down/`; não editar as migrations já em produção (`20261127120000`, `20261127121000`, `20261130120000`). Testar no **staging** (`mytmreoqysbxisszludl`) com `--project-ref` explícito, em `BEGIN … ROLLBACK`; nunca relinkar o CLI; produção só com confirmação do usuário.
- O Natal (id 15 em produção) **não** é aplicado por nós: só a gestão, pela tela.
- O aviso de não remarcadas é **só para a gestão**, na hora de reabrir. Motivos exatos (texto): `'Aluna inativa'`, `'Plano não está ativo nesse dia'`, `'Plano pausado nesse dia'`, `'Sem cota na semana'` (nessa ordem de prioridade).
- Cota: só semanal — limite em `planos.regras_acesso` (elemento com `modalidade` = área da aula, campo `limite`; `999` = livre; sem regra = sem limite), uso por `public._uso_semanal(aluno, area, segunda_da_semana, plano_aluno_id)`. A cota **só** vale para avulsa/agendamento (linha que era `agendado` com `origem` diferente de `'fixo'`); turma fixa — criada pelo fechamento ou já gerada pela rotina diária — não passa pela cota. (Atualizado após a revisão final: ver o registro de decisões.)
- Fuso: horário de comparação sempre o de São Paulo. No front, nada de comparar `Date` do navegador com timestamps: converter `criado_em` para relógio de SP com `Intl.DateTimeFormat('sv-SE', { timeZone: 'America/Sao_Paulo', … })`.
- O merge publica o frontend: PR como rascunho até a migration estar em produção.

## Review Focus

1. Reabrir com duas aulas avulsas da mesma aluna na mesma semana e cota para uma só: volta só uma (a de data mais cedo), a outra aparece como "Sem cota na semana" — caso `Q2` em Task 1.
2. Navegador em outro fuso (ex.: UTC ou Lisboa): fechamento criado às 23:30 de SP cobre a aula das 23:45 do mesmo dia e não a das 23:15 — teste com `process.env.TZ` em Task 3.
3. Aplicar duas vezes o mesmo pendente (duplo clique ou duas abas): uma aplicação só, segunda chamada devolve zeros sem erro — caso `A2` em Task 1 + trava na tela em Task 4.
4. Reabrir quando nada volta (todas inativas): toast "Agenda reaberta. 0 aulas remarcadas." e a lista de não remarcadas aparece — teste de componente em Task 4.
5. Clique em "hoje" na visão de mês com fechamento de dia inteiro criado hoje às 10h: avisa fechado; o mesmo clique na visão de semana às 08:00 (antes do `criado_em`) não avisa — Task 3.

---

### Task 1: Migration — aplicar pela tela, aviso ao professor e reabrir criterioso

**Files:**
- Create: `supabase/migrations/20261201120000_fechamento_agenda_ajustes2.sql`
- Create: `supabase/migrations-down/20261201120000_fechamento_agenda_ajustes2.sql` (restaura `_aplicar_fechamento` de `20261127121000` e `reabrir_fechamento` de `20261130120000`; derruba `aplicar_fechamento`)
- Create: `scripts/sql-tests/fechamento_agenda_ajustes2.sql`

**Interfaces:**
- Produces:
  - `public.aplicar_fechamento(p_id bigint) RETURNS jsonb` — `SECURITY DEFINER`, `SET search_path = ''`, grant só `authenticated`. Admin (`'Sem permissão.'`); `data_fim < hoje` → `'Este fechamento já passou.'`; inexistente → `'Fechamento não encontrado.'`; devolve `public._aplicar_fechamento(p_id)` (`{canceladas, criadas, professores}`; já aplicado → zeros).
  - `public._aplicar_fechamento(p_id)`: igual ao atual, mas a notificação `agenda_fechada` considera **só as presenças ligadas nesta chamada** (guardar os ids do CTE `ligadas` num array e filtrar por ele); professor sem aula desmarcada nesta chamada não recebe aviso.
  - `public.reabrir_fechamento(p_id)`: além das regras atuais, só volta quem tem `alunos.ativo IS NOT FALSE`; para linhas com `status_anterior = 'agendado'`, também exige cota livre (`_uso_semanal(...) < limite`, limite do plano da aula para a área; sem limite ou 999 = livre), avaliando as linhas em ordem de `data_aula, horario` e uma a uma (cada remarcação conta para a próxima). Linhas que falham por inativa/plano/pausa/cota continuam `cancelado` e entram em `nao_remarcadas`. Retorno: `{remarcadas, removidas, nao_remarcadas: [{aluno_id, nome, data_aula, horario, atividade, motivo}]}` ordenado por `data_aula, horario, nome`. Linhas que não voltam por já ter começado, por reposição usada ou por outro fechamento ainda cobrir **não** entram na lista (comportamento atual).
- [ ] **Step 1: Teste SQL** (`RESULTADO FECHAMENTO-AJUSTES2`, formato de `scripts/sql-tests/fechamento_agenda_ajustes.sql`, dados `[TESTE FECH2]`, asserções só sobre os próprios ids):
  - `A1` como admin, fechamento inserido com `aplicado_em NULL` → `aplicar_fechamento(id)` cancela e devolve contagens > 0; `aplicado_em` preenchido. Não-admin → `'Sem permissão.'`. `data_fim < hoje` → `'Este fechamento já passou.'`.
  - `A2` segunda chamada `aplicar_fechamento(id)` → `{canceladas:0, criadas:0, professores:0}`, sem nova notificação.
  - `N1` linha religada a um fechamento pendente (simular: inserir ligação manual a um pendente) e aplicar esse pendente → a notificação do professor tem `aulas` só das desmarcadas nesta chamada; se nenhuma, nenhuma notificação.
  - `Q1` reabrir com aluna `ativo = false` → linha continua `cancelado`, `nao_remarcadas` traz `motivo = 'Aluna inativa'` com nome, data, horário e atividade.
  - `Q2` aluna com limite 1 na área, duas avulsas canceladas na mesma semana pelo mesmo fechamento → reabrir remarca a de data mais cedo; a outra fica em `nao_remarcadas` com `'Sem cota na semana'`.
  - `Q3` turma fixa (linha criada pelo fechamento) com cota já cheia por outra avulsa → a linha do fixo é apagada normalmente (fixo não passa pela cota).
  - `Q4` plano pausado no dia → `'Plano pausado nesse dia'`; plano com `data_fim` antes do dia → `'Plano não está ativo nesse dia'`.
- [ ] **Step 2:** Rodar no staging sem a migration (fixtures + teste) — Expected: falha (`aplicar_fechamento` não existe / chave `nao_remarcadas` ausente).
- [ ] **Step 3:** Escrever migration e down.
- [ ] **Step 4:** `BEGIN; migration; fixtures; teste; ROLLBACK;` — Expected: `PASSOU`. Do mesmo jeito, regressões: `fechamento_agenda_estrutura`, `fechamento_agenda_rpcs`, `fechamento_agenda_ajustes`, `ilu78_agendamento_aluno`, `ilu114_pausa_plano` — Expected: todos `PASSOU`.
- [ ] **Step 5:** Down em transação: definições de `_aplicar_fechamento` e `reabrir_fechamento` voltam iguais às de antes (md5 de `pg_get_functiondef`), `aplicar_fechamento` some.
- [ ] **Step 6: Commit** (`feat(db): aplicar fechamento pela tela e reabrir só quem pode voltar`).

---

### Task 2: Aplicar a migration no staging

- [ ] **Step 1:** Mesmo método das anteriores (sem Docker): arquivo `BEGIN; <migration>; INSERT INTO supabase_migrations.schema_migrations (version, name, statements) …; COMMIT;` rodado com `supabase db query --linked --project-ref mytmreoqysbxisszludl -f`. Expected: versão `20261201120000` registrada no staging; `supabase/.temp/project-ref` continua `spmvrzftyqxalprpceqn`.
- [ ] **Step 2:** Rodar os 6 testes SQL da Task 1 Step 4 sem migration no arquivo — Expected: todos `PASSOU`.

---

### Task 3: Lib — horário de São Paulo e clique de dia inteiro

**Files:**
- Modify: `gestao_web/src/lib/fechamentoAgenda.js` (troca `criadoAntesDe`/comparações por relógio de SP; `slotFechado` com opção de dia inteiro)
- Test: `gestao_web/src/lib/fechamentoAgenda.test.js`

**Interfaces:**
- Produces:
  - `relogioSaoPaulo(instante: string | Date): string` → `'yyyy-MM-dd HH:mm:ss'` no fuso `America/Sao_Paulo`.
  - `fechamentoDaAula(aula, dataStr, fechamentos)` — mesma assinatura; "começa depois de criado" = `` `${dataStr} ${horario normalizado HH:mm:ss}` > relogioSaoPaulo(f.criado_em) `` (sem `criado_em` → cobre, como hoje).
  - `slotFechado(inicio: Date, fechamentos, { diaInteiro = false } = {})` — `inicio` é o relógio exibido na grade (getters locais = relógio de SP da grade); com `diaInteiro: true` vale `fechamentoDoDiaInteiro(data, fechamentos)` ignorando `criado_em`; sem ela, igual a hoje mas comparando com `relogioSaoPaulo(f.criado_em)`.
- [ ] **Step 1: Testes que falham**:
  - `relogioSaoPaulo('2026-12-01T02:30:00Z') === '2026-11-30 23:30:00'`.
  - Com `process.env.TZ` trocado para `'UTC'` e para `'Europe/Lisbon'` (salvar e restaurar no `afterEach`): fechamento de dia inteiro em `'2026-11-30'` com `criado_em: '2026-12-01T02:30:00Z'` → `fechamentoDaAula({horario:'23:45:00'}, '2026-11-30', [f])` é o fechamento; `{horario:'23:15:00'}` → `null`.
  - `slotFechado(new Date(2026,10,30,0,0), [f criado às 10:00 SP de 30/11], { diaInteiro: true })` → o fechamento; mesma chamada sem `diaInteiro` às 08:00 → `null`; às 11:00 → o fechamento.
- [ ] **Step 2:** `npm --prefix gestao_web test -- src/lib/fechamentoAgenda.test.js` — Expected: FAIL nos novos.
- [ ] **Step 3:** Implementar.
- [ ] **Step 4:** `npm --prefix gestao_web test` — Expected: verde.
- [ ] **Step 5: Commit** (`fix(agenda): fechamento compara no horário de São Paulo e clique de dia inteiro`).

---

### Task 4: Telas — aplicar pendente, não remarcadas, mês, feriados, prévia atrasada (com testes de tela)

**Files:**
- Modify: `gestao_web/package.json` (devDependencies `@testing-library/react`, `jsdom`; nada em dependencies)
- Modify: `gestao_web/src/services/fechamentoService.js` (+ `aplicar(id)` → `rpc('aplicar_fechamento', { p_id })`) e seu teste
- Modify: `gestao_web/src/pages/Agenda/components/ModalFechamentos.jsx`, `gestao_web/src/pages/Agenda/hooks/useFechamentos.js`
- Modify: `gestao_web/src/pages/Agenda/Agenda.jsx` (`handleSelectSlot` passa `{ diaInteiro: currentView === 'month' }`)
- Modify: `gestao_web/src/pages/ConfiguracoesFeriados.jsx` (botão desabilitado com `isFetching`, não só `isSuccess`)
- Create: `gestao_web/src/pages/Agenda/components/ModalFechamentos.test.jsx` (primeira linha `// @vitest-environment jsdom`)

**Interfaces:**
- Consumes: Task 1 (`aplicar_fechamento`, `nao_remarcadas`), Task 3 (`slotFechado(..., { diaInteiro })`).
- Produces (UI):
  - Item da lista com `aplicado_em == null`: selo **Pendente** e botão **Ver prévia e aplicar** → mostra a prévia já vinda de `listarComContagens` (`desmarcacoes`, `alunas`, `leads`) no mesmo texto da prévia do formulário → **Aplicar** abre `ModalConfirmacao` "Aplicar o fechamento de <rótulo>? <N alunas> serão desmarcadas e ficam com a aula em haver." → `fechamentoService.aplicar(id)` (trava com ref + `loading`) → toast `Fechamento aplicado. N aulas desmarcadas.` (singular/plural com `plural`) → invalidações atuais.
  - Após reabrir: se `nao_remarcadas.length > 0`, mostra no modal o bloco "Não voltaram a ficar marcadas:" com uma linha por item `<nome> — <dd/MM HH:mm> <atividade>: <motivo>` e botão "Entendi" para fechar o bloco; toast continua `Agenda reaberta. N aulas remarcadas.` (com `plural`).
  - Fechar/limpar o formulário incrementa `pedidoPreviaRef` (a prévia em andamento é descartada).
- [ ] **Step 1:** Instalar `@testing-library/react` e `jsdom` como devDependencies (`npm --prefix gestao_web i -D …`).
- [ ] **Step 2: Testes de tela que falham** (`ModalFechamentos.test.jsx`, mock de `fechamentoService` com `vi.mock`, `QueryClientProvider` novo por teste):
  - `pendente mostra selo e aplica uma vez só`: lista com 1 item `aplicado_em: null` → texto "Pendente" visível; clicar "Ver prévia e aplicar", depois "Aplicar" duas vezes seguidas na confirmação → `aplicar` chamado 1 vez com o id.
  - `reabrir lista quem não voltou`: `reabrir` resolve `{remarcadas:0, removidas:0, nao_remarcadas:[{nome:'Ana', data_aula:'2026-12-23', horario:'18:00:00', atividade:'Ballet', motivo:'Aluna inativa'}]}` → aparece "Ana — 23/12 18:00 Ballet: Aluna inativa".
  - `prévia atrasada após limpar`: `previa` retorna uma promise controlada; clicar "Ver o que será desmarcado", limpar o formulário, resolver a promise → texto "Vai desmarcar" não aparece.
  - `fechar duas vezes cria um fechamento`: com prévia carregada, dois cliques em "Fechar agenda" → `criar` chamado 1 vez.
- [ ] **Step 3:** `npm --prefix gestao_web test -- src/pages/Agenda/components/ModalFechamentos.test.jsx` — Expected: FAIL.
- [ ] **Step 4:** Implementar serviço, modal, hook, Agenda e Feriados.
- [ ] **Step 5:** `npm --prefix gestao_web test && npm --prefix gestao_web run lint && npm --prefix gestao_web run build` — Expected: verde; o bundle de produção não inclui Testing Library.
- [ ] **Step 6: Commit** (`feat(agenda): aplicar fechamento pendente e mostrar quem não voltou ao reabrir`).

---

### Task 5: Teste de tela do bloqueio de agendamento

**Files:**
- Create: `gestao_web/src/pages/Agenda/hooks/useAgendamento.test.jsx` (`// @vitest-environment jsdom`)

**Interfaces:**
- Consumes: `useAgendamento(onSucesso, fechamentos, { isAdmin, aulas })` atual; `agendamentoService` mockado.
- [ ] **Step 1: Testes** (com `renderHook`):
  - `data fechada bloqueia sem chamar o serviço`: fechamento de dia inteiro em `2026-12-09` criado em `2026-12-01T13:00:00Z`; agendar aula das 18:00 em 09/12 → `showToast.error` com `'Agenda fechada nesta data: <motivo>.'` e `agendarAulaAdmin` não chamado.
  - `mensagem do banco aparece como veio`: `agendarAulaAdmin` rejeita com `new Error('A agenda está fechada nesta data.')` → `showToast.error('A agenda está fechada nesta data.')`.
- [ ] **Step 2:** Rodar — Expected: PASS direto é aceitável aqui **só** se o comportamento já existe; nesse caso, provar que o teste pega o erro alterando temporariamente a mensagem esperada (ver falhar) e voltando.
- [ ] **Step 3:** `npm --prefix gestao_web test` — Expected: verde.
- [ ] **Step 4: Commit** (`test(agenda): bloqueio de agendamento em data fechada`).

---

### Task 6: Conferência na tela (staging), PR e publicação

- [ ] **Step 1:** Dev server do worktree em modo staging (`.env.staging.local`, porta livre, `preview_start {url}`; o usuário entra com o admin de teste). Semear `[TESTE FECH2]`: turma, aluna ativa e aluna inativa com avulsa, fechamento **pendente** (inserido com `aplicado_em NULL`).
- [ ] **Step 2:** Conferir: pendente aparece com selo e prévia; **Aplicar** desmarca (banco: linhas `cancelado`, 1 `agenda_fechada`); **Reabrir** mostra "Não voltaram…" com a inativa; clique em hoje na visão de mês com fechamento de hoje avisa. Limpar os dados no fim.
- [ ] **Step 3:** PR **rascunho**; com confirmação do usuário, aplicar a migration em produção do mesmo jeito do staging; marcar pronto para o merge. Não aplicar o Natal.
