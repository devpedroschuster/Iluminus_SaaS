# Fechamento da agenda — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** O admin fecha a agenda por um dia, um período ou uma faixa de horas; quem estava nas aulas afetadas é desmarcado na hora e fica com a aula em haver (reposição pendente), o professor recebe um aviso, a aluna vê o aviso no app, e feriado passa a funcionar igual.

**Architecture:** Uma tabela nova `agenda_fechamentos` substitui `feriados` como fonte de "agenda bloqueada" (os feriados são copiados para ela). Uma função `_aula_fechada(aula, data)` responde se uma ocorrência de aula cai num fechamento (período e, se houver, sobreposição de horário) e entra no lugar de toda checagem de feriado no banco. Criar/reabrir/aplicar são RPCs `SECURITY DEFINER` que gravam numa tabela de ligação `agenda_fechamento_presencas` (fechamento → presença, com o status anterior) para que reabrir saiba exatamente o que desfazer. Um gatilho em `presencas` impede gravar `agendado` numa aula fechada, por qualquer caminho. No front, uma lib pura decide o que está fechado para a grade e o agendamento.

**Tech Stack:** Postgres/Supabase (migrations versionadas + `supabase/migrations-down/`), testes SQL em `scripts/sql-tests/` rodados no staging, Edge Function Deno (`processar-notificacoes`), React + React Query + vitest.

**Spec:** `docs/superpowers/specs/2026-11-26-agenda-busca-aluno-e-fechamento-design.md` (Parte 2). Regras resumidas também na memória `iluminus-regras-fechamento-agenda`.

## Global Constraints

- Banco: toda mudança em `supabase/migrations/<timestamp>_<nome>.sql` com a "down" de mesmo nome em `supabase/migrations-down/` (ver `supabase/migrations-down/README.md` e `docs/DEPLOY.md`). Testar antes/depois/down no **staging** (`mytmreoqysbxisszludl`) com os testes de `scripts/sql-tests/` (convenção do `README.md` de lá: `_fixtures.sql` + teste, termina em `RAISE EXCEPTION 'RESULTADO ...'`). Produção (`spmvrzftyqxalprpceqn`) **só com confirmação explícita do usuário**.
- O merge do PR publica o frontend: abrir o PR como **rascunho** até as migrations estarem em produção.
- Em haver = presença `status = 'cancelado'`, `cancelado_em = now()`, `cancelado_motivo = 'Agenda fechada: ' || motivo`. Ela entra no fluxo de reposição existente sem mudança (`listarFaltasPendentesReposicao`, `fn_resumo_frequencia_aluno`) e vale no período do plano em que a aula caiu.
- Aula afetada: ocorre na data (`_aula_ocorre_base`) **e** a data está em `[data_inicio, data_fim]` **e** (sem faixa **ou** `horario < hora_fim AND horario + duracao_minutos (padrão 60) > hora_inicio`). A faixa vale para todos os dias do período.
- Só aulas que **ainda não começaram** são mexidas: `(data_aula + horario) > (now() AT TIME ZONE 'America/Sao_Paulo')`. Presença `presente`/`falta` nunca é tocada.
- Aluna com o plano da aula pausado no dia (`_aula_em_pausa`) não ganha aula em haver. Fixo só conta se `_fixo_previsto` (abaixo).
- Professor: **uma** notificação `agenda_fechada` por professor por fechamento; os gatilhos por linha (`aluno_cancelou_aviso`, `agendamento_removido`) ficam mudos durante criar/reabrir/gerar.
- Aula experimental de lead (`leads.aula_id`, `leads.data_aula`, `status_conversao = 'pendente'`) **não é mexida**; aparece na prévia e na lista para a recepção remarcar.
- Feriados copiados entram com `aplicado_em IS NULL`: bloqueiam agendar, mas **não** desmarcam ninguém até `aplicar_fechamentos_pendentes(false)` rodar em produção com confirmação do usuário (regra 7 do spec). A geração diária só cria cancelamento para fechamento **aplicado**.
- Só admin cria/reabre/aplica (`public.is_admin()`); todos os autenticados leem `agenda_fechamentos` (grade do professor).
- Datas `yyyy-MM-dd`; "hoje" no front = `hojeBrasilia()`, no banco = `(now() AT TIME ZONE 'America/Sao_Paulo')::date`.

## Review Focus

1. Dois fechamentos que se sobrepõem: reabrir um não remarca aula que o outro ainda cobre — caso `R3` em Task 2.
2. Borda da faixa de horas: aula 18:00 de 60 min é afetada por 18:30–19:00 e **não** por 19:00–20:00 — casos `F2`/`F3` em Task 1.
3. Fechamento de hoje com aula que já começou: não é mexida — caso `C4` em Task 2.
4. Cancelamento já usado como reposição (`reposicao_de_id` aponta para ele): reabrir não o desfaz — caso `R2` em Task 2.
5. Duplo clique em "Fechar agenda"/"Reabrir": um fechamento só, sem erro — botão travado com ref (mesmo padrão do `PainelAlunoAgenda`), verificado na tela em Task 8.

---

### Task 1: Migration de estrutura — fechamentos, `_aula_fechada` e regras que olhavam feriado

**Files:**
- Create: `supabase/migrations/20261127120000_fechamento_agenda_estrutura.sql`
- Create: `supabase/migrations-down/20261127120000_fechamento_agenda_estrutura.sql`
- Create: `scripts/sql-tests/fechamento_agenda_estrutura.sql`

**Interfaces:**
- Produces (banco):
  - `agenda_fechamentos(id bigint identity pk, data_inicio date NOT NULL, data_fim date NOT NULL, hora_inicio time, hora_fim time, motivo text NOT NULL, origem text NOT NULL DEFAULT 'manual' CHECK (origem IN ('manual','feriado','feriado_nacional')), aplicado_em timestamptz, criado_por uuid DEFAULT auth.uid(), criado_em timestamptz NOT NULL DEFAULT now())`, com CHECKs `data_fim >= data_inicio`, `(hora_inicio IS NULL) = (hora_fim IS NULL)`, `hora_fim IS NULL OR hora_fim > hora_inicio`, `length(btrim(motivo)) > 0`. RLS: SELECT para `authenticated`; sem INSERT/UPDATE/DELETE direto (só via RPC).
  - `agenda_fechamento_presencas(fechamento_id bigint REFERENCES agenda_fechamentos ON DELETE CASCADE, presenca_id bigint REFERENCES presencas ON DELETE CASCADE, status_anterior text CHECK (status_anterior IS NULL OR status_anterior = 'agendado'), PRIMARY KEY (fechamento_id, presenca_id))`. `NULL` = linha criada pelo fechamento (fixo); `'agendado'` = linha que existia e foi cancelada. RLS ligado, sem policy (só funções definer).
  - `_aula_ocorre_base(p_aula_id bigint, p_data date) RETURNS boolean` — corpo atual de `_aula_ocorre` **sem** a checagem de feriado.
  - `_fechamento_da_aula(p_aula_id bigint, p_data date, p_so_aplicados boolean DEFAULT false) RETURNS bigint` — menor `id` de fechamento que cobre a ocorrência (regra de "aula afetada"), ou `NULL`.
  - `_aula_fechada(p_aula_id bigint, p_data date) RETURNS boolean` = `_fechamento_da_aula(...) IS NOT NULL`.
  - `_aula_ocorre(p_aula_id, p_data)` passa a ser `_aula_ocorre_base(...) AND NOT _aula_fechada(...)` (mesma assinatura — `_fixo_valido`, `listar_aulas_aluno`, `agendar_aula` continuam funcionando).
  - `_fixo_previsto(p_aluno_id bigint, p_aula_id bigint, p_data date) RETURNS boolean` — aluna está em `agenda_fixa` da aula, `alunos.ativo IS NOT FALSE`, plano da aula (`_plano_da_aula`) começou e não terminou (`data_inicio <= p_data`, `data_fim IS NULL OR data_fim >= p_data`; sem plano = sem limite, igual a `fn_gerar_presencas_fixos`), não está em pausa, `_aula_ocorre_base` e **sem** linha em `presencas` para (aluno, aula, data).
  - `_uso_semanal` (as duas assinaturas) e `verificar_disponibilidade_v2`: trocar cada `NOT EXISTS (… feriados …)` por `NOT public._aula_fechada(<aula>, <data>)`. No bloco de fixos de `verificar_disponibilidade_v2`, a data é a do dia da semana da turma naquela semana: `date_trunc('week', p_data::timestamp)::date + ((<dow da turma> + 6) % 7)`.
  - `verificar_disponibilidade_v2` devolve também `'fechada', public._aula_fechada(p_aula_id, p_data)`; quando `true`: `podeAgendarLivremente = false` e `avisoCritico = 'A agenda está fechada nesta data.'` (substitui os outros avisos).
  - `listar_aulas_aluno`: `v_feriados` passa a ser um item `{data, descricao}` por dia de `[v_de, v_ate]` coberto por fechamento **sem faixa** (`descricao` = `motivo`). A chave do retorno continua `'feriados'` (o `AbaAgendarAulas` lê `dados.feriados`). Faixa de horas some do app pelo `_aula_ocorre`.
  - `fn_gerar_presencas_fixos(p_data)`: mesma assinatura e colunas. Remove o "pula o dia se feriado". Gera `agendado` só onde `NOT _aula_fechada`; onde `_fechamento_da_aula(aula, p_data, true)` existe, insere a presença `cancelado` (motivo do fechamento) para cada `_fixo_previsto` e liga em `agenda_fechamento_presencas` com `status_anterior NULL`; `puladas_feriado` = quantas foram canceladas assim. Fechamento não aplicado: não gera nada (nem agendado, nem cancelado).
  - Gatilho `trg_presencas_aula_fechada` (BEFORE INSERT OR UPDATE OF status ON presencas): se `NEW.status = 'agendado'` e (`TG_OP = 'INSERT'` ou `OLD.status <> 'agendado'`) e `_aula_fechada(NEW.aula_id, NEW.data_aula)` → `RAISE EXCEPTION 'A agenda está fechada nesta data.' USING ERRCODE = 'P0001'`.
  - `fn_notificar_cancelamento_aviso` e `fn_notificar_remocao_avulso`: primeira linha `IF current_setting('iluminus.fechamento', true) = 'on' THEN RETURN <new|old>; END IF;`.
  - `notificacoes_pendentes_tipo_check` ganha `'agenda_fechada'`.
  - Cópia: `INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo, origem, aplicado_em) SELECT data, data, coalesce(nullif(btrim(descricao), ''), 'Feriado'), 'feriado', CASE WHEN data < hoje THEN now() END FROM feriados WHERE bloqueia_agenda IS TRUE` (passados ficam "aplicados" para não aparecerem como pendentes). `COMMENT ON TABLE feriados IS 'Substituída por agenda_fechamentos (2026-11-27). Não usar; remover numa limpeza.'`

- [ ] **Step 1: Escrever o teste SQL** `scripts/sql-tests/fechamento_agenda_estrutura.sql` no formato do `ilu114_pausa_plano.sql` (cada caso num sub-bloco que termina em `SQLSTATE 'TR001'`; resultado `RESULTADO FECHAMENTO-ESTRUTURA: PASSOU (n/n)`). Dados `[TESTE FECH]`, e-mails `teste-fech-*@iluminus.test`; `v_seg` = segunda da semana que vem. Casos:
  - `S1` tabelas existem; `authenticated` não consegue `INSERT` em `agenda_fechamentos` (erro de RLS/permissão); CHECKs recusam `data_fim < data_inicio`, só `hora_inicio`, `hora_fim <= hora_inicio`, motivo `'  '`.
  - `F1` aula 18:00/60 min em `v_seg`, fechamento dia inteiro `v_seg` → `_aula_fechada = true`, `_aula_ocorre = false`, `_aula_ocorre_base = true`.
  - `F2` faixa 18:30–19:00 → `true`. `F3` faixa 19:00–20:00 → `false`. `F4` faixa 17:00–18:00 → `false`. `F5` período `v_seg-1 .. v_seg+1` sem faixa → `true`; período que termina `v_seg-1` → `false`.
  - `G1` fechamento **não aplicado** em `v_seg`, fixa matriculada: `fn_gerar_presencas_fixos(v_seg)` não cria linha nenhuma para a aula.
  - `G2` mesmo cenário com `aplicado_em = now()`: cria 1 linha `cancelado`, `cancelado_motivo = 'Agenda fechada: <motivo>'`, ligada com `status_anterior IS NULL`; retorno `puladas_feriado = 1`; segunda chamada não duplica.
  - `G3` aula de outra hora no mesmo dia, fora da faixa: continua gerando `agendado`.
  - `T1` inserir `agendado` em aula fechada → erro `'A agenda está fechada nesta data.'`; inserir `cancelado` → ok; atualizar uma linha `cancelado` para `agendado` → erro.
  - `N1` com `set_config('iluminus.fechamento','on',true)`, mudar `agendado`→`cancelado` não cria `notificacoes_pendentes`; sem a config, cria (`aluno_cancelou_aviso`).
  - `V1` `verificar_disponibilidade_v2(aula, v_seg)` como admin: `fechada = true`, `podeAgendarLivremente = false`, `avisoCritico = 'A agenda está fechada nesta data.'`.
  - `L1` `listar_aulas_aluno()` como a aluna de teste (com plano e modalidade): fechamento dia inteiro em `v_seg` aparece em `feriados` com a data e o motivo e a aula some de `aulas` nesse dia; faixa 18:30–19:00 não aparece em `feriados`, mas a aula das 18:00 some.

- [ ] **Step 2: Rodar contra o staging sem a migration** (só fixtures + teste) — Expected: falha (funções/tabela não existem).

```sh
cat scripts/sql-tests/_fixtures.sql scripts/sql-tests/fechamento_agenda_estrutura.sql > "$SCRATCH/t.sql"
supabase db query --linked --project-ref mytmreoqysbxisszludl --output-format text -f "$SCRATCH/t.sql"
```

- [ ] **Step 3: Escrever a migration e a down.** A down recria as definições atuais (copiar de `20261009220000_ilu78_agendamento_aluno.sql` para `_aula_ocorre`, de `20261119130000_ilu127_agendamento_por_plano.sql` para `_uso_semanal` e `listar_aulas_aluno`, de `20261119131000_ilu127_gestao_por_plano.sql` para `verificar_disponibilidade_v2`, de `20261125120000_ilu127_f2_leitura_sem_copia.sql` para `fn_gerar_presencas_fixos`, e os gatilhos de notificação da baseline/ILU-97 — conferir contra `pg_get_functiondef` do staging antes), restaura o CHECK de `tipo`, derruba gatilho, funções novas e as duas tabelas.
- [ ] **Step 4: Rodar migration + teste em transação no staging** (padrão do README: `BEGIN; migration; fixtures; teste; ROLLBACK;`) — Expected: `RESULTADO FECHAMENTO-ESTRUTURA: PASSOU (n/n)`. Rodar também, do mesmo jeito, os testes existentes que tocam agenda: `ilu78_agendamento_aluno.sql`, `ilu127_3b_agendamento.sql`, `ilu127_3b_gestao.sql`, `ilu114_pausa_plano.sql`, `ilu127_f2_leitura_sem_copia.sql` — Expected: todos `PASSOU`.
- [ ] **Step 5: Testar a down** em transação: `BEGIN; migration; down; <consulta que compara pg_get_functiondef das 7 funções com o estado anterior>; ROLLBACK;` — Expected: definições iguais às de antes, tabelas novas ausentes.
- [ ] **Step 6: Commit**

```bash
git add supabase/migrations/20261127120000_fechamento_agenda_estrutura.sql supabase/migrations-down/20261127120000_fechamento_agenda_estrutura.sql scripts/sql-tests/fechamento_agenda_estrutura.sql
git commit -m "feat(db): agenda_fechamentos e _aula_fechada no lugar de feriados"
```

---

### Task 2: Migration de RPCs — prévia, criar, reabrir, aplicar pendentes, avisos da aluna

**Files:**
- Create: `supabase/migrations/20261127121000_fechamento_agenda_rpcs.sql`
- Create: `supabase/migrations-down/20261127121000_fechamento_agenda_rpcs.sql`
- Create: `scripts/sql-tests/fechamento_agenda_rpcs.sql`
- Modify: `supabase/functions/processar-notificacoes/index.ts` (mensagem e título de `agenda_fechada`)

**Interfaces:**
- Consumes: Task 1 (`agenda_fechamentos`, `agenda_fechamento_presencas`, `_aula_ocorre_base`, `_fechamento_da_aula`, `_aula_fechada`, `_fixo_previsto`, config `iluminus.fechamento`).
- Produces (todas `SECURITY DEFINER`, `SET search_path = ''`, `GRANT EXECUTE` só a `authenticated`, internas `_…` sem grant):
  - `_ocorrencias_fechamento(p_data_inicio date, p_data_fim date, p_hora_inicio time, p_hora_fim time) RETURNS TABLE(aula_id bigint, data_aula date, professor_id uuid, aluno_id bigint, presenca_id bigint, tipo text)` — para cada ocorrência afetada que ainda não começou: uma linha por presença `agendado` (`tipo = 'agendado'`) e uma por `_fixo_previsto` sem presença (`tipo = 'fixo'`, `presenca_id NULL`).
  - `previa_fechamento(p_data_inicio date, p_data_fim date, p_hora_inicio time DEFAULT NULL, p_hora_fim time DEFAULT NULL) RETURNS jsonb` → `{"aulas": <ocorrências aula×data distintas>, "alunas": <alunas distintas>, "desmarcacoes": <linhas>, "leads": [{"lead_id","nome","data_aula","atividade","horario"}]}`. Admin only (`RAISE EXCEPTION 'Sem permissão.'`).
  - `_aplicar_fechamento(p_id bigint) RETURNS jsonb` → `{"canceladas": n, "criadas": n, "professores": n}`: `set_config('iluminus.fechamento','on',true)`; cancela as `agendado` (liga com `status_anterior = 'agendado'`), insere `cancelado` `origem = 'fixo'` para os fixos (liga com `NULL`), insere uma `notificacoes_pendentes` `tipo = 'agenda_fechada'` por `professor_id` distinto não nulo (`aula_id` = uma das aulas dele, `aluno_id NULL`, `payload = {motivo, data_inicio, data_fim, hora_inicio, hora_fim, aulas: <n do professor>}`), grava `aplicado_em = now()`.
  - `criar_fechamento(p_data_inicio date, p_data_fim date, p_hora_inicio time DEFAULT NULL, p_hora_fim time DEFAULT NULL, p_motivo text DEFAULT NULL, p_origem text DEFAULT 'manual') RETURNS jsonb` → `{"id": …} || _aplicar_fechamento(id)`. Valida admin, `p_origem IN ('manual','feriado_nacional')`, `p_data_fim >= hoje` (`'O fechamento precisa terminar hoje ou depois.'`), motivo obrigatório (`'Informe o motivo.'`); os CHECKs da tabela cobrem o resto.
  - `reabrir_fechamento(p_id bigint) RETURNS jsonb` → `{"remarcadas": n, "removidas": n}`. Admin; recusa se `data_fim < hoje` (`'Este fechamento já passou.'`). Guarda as ligações, apaga o fechamento, depois com `iluminus.fechamento = 'on'`: para cada ligação cuja aula ainda não começou, que **não** é alvo de `presencas.reposicao_de_id` e cuja ocorrência **não** está mais fechada (`NOT _aula_fechada`): `status_anterior = 'agendado'` → volta para `agendado` limpando `cancelado_em`/`cancelado_motivo` (remarcadas); `NULL` → apaga a linha (removidas; o fixo volta a ser presumido/gerado).
  - `aplicar_fechamentos_pendentes(p_somente_previa boolean DEFAULT true) RETURNS jsonb` → lista `[{id, data_inicio, data_fim, motivo, previa | resultado}]` dos fechamentos com `aplicado_em IS NULL` e `data_fim >= hoje`; com `false` aplica cada um. Admin ou `postgres` (`current_user = 'postgres' OR is_admin()`).
  - `listar_fechamentos(p_desde date) RETURNS jsonb` → `[{id, data_inicio, data_fim, hora_inicio, hora_fim, motivo, origem, aplicado_em, desmarcacoes, alunas, leads: [...]}]` com `data_fim >= p_desde`, ordenado por `data_inicio`. Admin.
  - `listar_avisos_fechamento_aluno() RETURNS jsonb` → para a aluna logada (`alunos.auth_id = auth.uid()`): `[{fechamento_id, motivo, data_inicio, data_fim, hora_inicio, hora_fim, aulas: [{data_aula, horario, atividade}]}]` dos fechamentos com `data_fim >= hoje` que têm ligação com presenças dela.
  - Edge Function: `MENSAGENS.agenda_fechada` monta "Agenda fechada em DD/MM" (ou "de DD/MM a DD/MM"), mais " das HH:MM às HH:MM" quando há faixa, mais " (<motivo>). <n> aula(s) suas desmarcadas." com os helpers `dataCurta`/`horaCurta` já existentes; `tituloPara('agenda_fechada') = '⛔ Agenda fechada'`.

- [ ] **Step 1: Escrever o teste SQL** `scripts/sql-tests/fechamento_agenda_rpcs.sql` (mesmo formato; `RESULTADO FECHAMENTO-RPCS`; pré-requisito: admin E2E com `auth_id`). Cenário base: modalidade e professor de teste, turma 18:00/60 min em `v_seg`, aluna A fixa (com plano e modalidade), aluna B com presença `agendado` avulsa, aluna C fixa com plano pausado em `v_seg`, lead pendente com `aula_id`/`data_aula = v_seg`. Casos:
  - `P1` `previa_fechamento(v_seg, v_seg)` → `aulas = 1`, `alunas = 2` (A e B; C pausada fora), `desmarcacoes = 2`, `leads` com o lead; nada gravado.
  - `C1` `criar_fechamento(v_seg, v_seg, NULL, NULL, 'Recesso')` → A ganha linha `cancelado` com motivo `'Agenda fechada: Recesso'`; B `agendado`→`cancelado`; C sem linha; ligações com `status_anterior` `NULL`/`'agendado'`; `aplicado_em` preenchido; **uma** `notificacoes_pendentes` `agenda_fechada` para o professor e **nenhuma** `aluno_cancelou_aviso`; lead intocado.
  - `C2` `fn_resumo_frequencia_aluno(A, <plano>)` passa a contar 1 `reposicoes_pendentes` (a aula de `v_seg` cai no período).
  - `C3` como não-admin: `criar_fechamento` → `'Sem permissão.'`; como admin, `p_data_fim < hoje` → `'O fechamento precisa terminar hoje ou depois.'`; motivo vazio → `'Informe o motivo.'`.
  - `C4` fechamento de **hoje** com uma turma de hoje cujo horário já passou (horário = hora atual de Brasília − 2 h) e uma presença `agendado` nela: não é cancelada.
  - `R1` `reabrir_fechamento(id)` → B volta a `agendado` sem `cancelado_em`/`cancelado_motivo`; a linha de A some; `remarcadas = 1`, `removidas = 1`; nenhuma notificação por linha.
  - `R2` criar de novo; marcar uma presença de reposição de B com `reposicao_de_id` = a linha cancelada; reabrir → a linha de B **continua** `cancelado`.
  - `R3` dois fechamentos cobrindo `v_seg` (dia inteiro e faixa 18:00–19:00); reabrir o primeiro → A e B continuam canceladas (o segundo cobre); reabrir o segundo → voltam.
  - `R4` reabrir fechamento com `data_fim < hoje` → `'Este fechamento já passou.'`.
  - `A1` fechamento inserido com `aplicado_em NULL` (como os feriados copiados): `aplicar_fechamentos_pendentes()` devolve a prévia e não grava; `aplicar_fechamentos_pendentes(false)` cancela e grava `aplicado_em`; segunda chamada devolve `[]`.
  - `M1` `listar_avisos_fechamento_aluno()` como a aluna A: 1 item com `motivo = 'Recesso'` e a aula de `v_seg`; como a aluna C: `[]`.
  - `L1` `listar_fechamentos(hoje)` como admin traz `desmarcacoes = 2`, `alunas = 2` e o lead.

- [ ] **Step 2: Rodar no staging com a migration da Task 1 e sem esta** (`BEGIN; task1; fixtures; teste; ROLLBACK;`) — Expected: falha (RPCs não existem).
- [ ] **Step 3: Escrever a migration, a down (DROP das funções novas) e a mensagem na Edge Function.**
- [ ] **Step 4: Rodar** `BEGIN; task1; task2; fixtures; fechamento_agenda_estrutura; ROLLBACK;` e o mesmo com `fechamento_agenda_rpcs` — Expected: os dois `PASSOU`. `deno check supabase/functions/processar-notificacoes/index.ts` — Expected: sem erros.
- [ ] **Step 5: Testar a down** em transação (task1, task2, down da task2: funções novas ausentes, Task 1 intacta).
- [ ] **Step 6: Commit**

```bash
git add supabase/migrations/20261127121000_fechamento_agenda_rpcs.sql supabase/migrations-down/20261127121000_fechamento_agenda_rpcs.sql scripts/sql-tests/fechamento_agenda_rpcs.sql supabase/functions/processar-notificacoes/index.ts
git commit -m "feat(db): criar, reabrir e aplicar fechamento da agenda com aulas em haver"
```

---

### Task 3: Aplicar as migrations e a Edge Function no staging

- [ ] **Step 1:** `supabase db push --linked` com o CLI ligado ao staging (`supabase link --project-ref mytmreoqysbxisszludl`; Docker Desktop precisa estar rodando) — Expected: as duas migrations aplicadas. **Religar a produção logo depois** (`supabase link --project-ref spmvrzftyqxalprpceqn`) e conferir `supabase/.temp/project-ref`.
- [ ] **Step 2:** `supabase functions deploy processar-notificacoes --project-ref mytmreoqysbxisszludl` — Expected: deploy ok.
- [ ] **Step 3:** Rodar os dois testes SQL (fixtures + teste, sem migration) no staging — Expected: `PASSOU`. Nenhum commit (nada muda no repo).

---

### Task 4: Lib pura de fechamento no front

**Files:**
- Create: `gestao_web/src/lib/fechamentoAgenda.js`
- Create: `gestao_web/src/lib/fechamentoAgenda.test.js`

**Interfaces:**
- Produces:
  - `Fechamento` = linha de `agenda_fechamentos` (`{ id, data_inicio, data_fim, hora_inicio, hora_fim, motivo, origem, aplicado_em }`, horas `'HH:mm:ss'` ou `null`).
  - `fechamentoDaAula(aula: {horario, duracao_minutos}, dataStr: string, fechamentos: Fechamento[]): Fechamento | null` — mesma regra de `_fechamento_da_aula` (período + sobreposição; duração padrão 60; menor `id`).
  - `fechamentoDoDiaInteiro(dataStr, fechamentos): Fechamento | null` — cobre a data e não tem faixa.
  - `slotFechado(inicio: Date, fechamentos): Fechamento | null` — para clique na grade: dia inteiro, ou `inicio` dentro de `[hora_inicio, hora_fim)`.
  - `eventosDeFechamento(fechamentos, inicioVisivel: Date, fimVisivel: Date): Evento[]` — dia inteiro: um evento `allDay` por dia visível (`idUnico: fechamento-<id>-<data>`, `title: '⛔ ' + motivo`, `isFeriado: true`, `dadosOriginais: { ...f, descricao: motivo }`); com faixa: um evento por dia com `start`/`end` na faixa, `allDay: false`, mesmos campos.
  - `rotuloFechamento(f): string` — `'20/12 a 10/01'`, `'25/12'`, `'26/11 das 14:00 às 18:00'`, `'01/12 a 05/12 das 18:00 às 22:00'`.

- [ ] **Step 1: Testes** (fixtures inline; datas fixas de 2026):
  - `fechamentoDaAula`: aula `{horario:'18:00:00', duracao_minutos:60}` em `'2026-12-07'` com dia inteiro `07/12` → o fechamento; faixa `18:30–19:00` → o fechamento; `19:00–20:00` → `null`; `17:00–18:00` → `null`; período `06/12..08/12` → o fechamento; sem `duracao_minutos` usa 60 (faixa `18:59–20:00` → o fechamento); dois fechamentos cobrindo → o de menor `id`.
  - `fechamentoDoDiaInteiro`: faixa não conta; período conta.
  - `slotFechado`: `new Date(2026,11,7,14,30)` com faixa `14:00–18:00` → o fechamento; `18:00` → `null`.
  - `eventosDeFechamento`: período `06/12..08/12` com visível `07/12..13/12` → 2 eventos `allDay` (07 e 08); faixa em `07/12` → 1 evento `allDay:false` com `start` 14:00 e `end` 18:00.
  - `rotuloFechamento`: os quatro exemplos acima.
- [ ] **Step 2:** `npm --prefix gestao_web test -- src/lib/fechamentoAgenda.test.js` — Expected: FAIL (módulo não existe).
- [ ] **Step 3:** Implementar. Horas em minutos do dia; datas comparadas como string `yyyy-MM-dd`.
- [ ] **Step 4:** `npm --prefix gestao_web test` — Expected: tudo verde.
- [ ] **Step 5: Commit** (`feat(agenda): regras de fechamento da agenda no front`).

---

### Task 5: Grade e agendamento usam fechamentos

**Files:**
- Create: `gestao_web/src/services/fechamentoService.js`, `gestao_web/src/services/fechamentoService.test.js`
- Modify: `gestao_web/src/hooks/useAgenda.js` (troca `feriados` por `fechamentos`)
- Modify: `gestao_web/src/utils/calendarioParser.js` (remove `isFeriado`/`gerarEventosFeriados`; `expandirRecorrencia`/`expandirEventoUnico` recebem `fechamentos` e pulam a ocorrência quando `fechamentoDaAula` existe), `gestao_web/src/utils/calendarioParser.test.js`
- Modify: `gestao_web/src/pages/Agenda/hooks/useEventosCalendario.js` (usa `eventosDeFechamento` no intervalo visível)
- Modify: `gestao_web/src/pages/Agenda/Agenda.jsx` (`handleSelectSlot` usa `slotFechado`; clique em evento `isFeriado` mostra `Agenda fechada: <motivo>`; botão "Bloqueios (n)" vira "Fechar agenda (n)" com n = fechamentos futuros)
- Modify: `gestao_web/src/pages/Agenda/hooks/useAgendamento.js` (recebe `fechamentos`; bloqueia com `fechamentoDaAula` → toast `Agenda fechada nesta data: <motivo>.`; também bloqueia se `verificar_disponibilidade_v2` devolver `fechada: true`)

**Interfaces:**
- Consumes: Task 4; Task 2 (`previa_fechamento`, `criar_fechamento`, `reabrir_fechamento`, `listar_fechamentos`, `listar_avisos_fechamento_aluno`).
- Produces: `fechamentoService` = `{ listar(desde): Promise<Fechamento[]>` (select de `agenda_fechamentos` com `data_fim >= desde`, ordem `data_inicio`), `listarComContagens(desde)` (rpc `listar_fechamentos`), `previa({dataInicio, dataFim, horaInicio, horaFim})` (rpc `previa_fechamento`), `criar({dataInicio, dataFim, horaInicio, horaFim, motivo, origem = 'manual'})` (rpc `criar_fechamento`), `reabrir(id)` (rpc `reabrir_fechamento`), `meusAvisos()` (rpc `listar_avisos_fechamento_aluno`) `}`; horas vazias viram `null`; erros do Supabase sobem. `useAgenda()` devolve `{ aulas, fechamentos, loading, isError, refetch }` (queryKey `['fechamentos']`, desde = hoje − 120 dias).

- [ ] **Step 1: Testes que falham:** `fechamentoService.test.js` (com `criarQueryMock`: `listar` filtra `gte('data_fim', desde)`; `criar` chama `rpc('criar_fechamento', { p_data_inicio, p_data_fim, p_hora_inicio: null, p_hora_fim: null, p_motivo, p_origem: 'manual' })` quando as horas vêm `''`; `reabrir` chama `rpc('reabrir_fechamento', { p_id })`; erro sobe). Em `calendarioParser.test.js`: trocar os casos de feriado por fechamento — dia inteiro some a ocorrência; faixa 18:30–19:00 some a aula das 18:00 e mantém a das 20:00.
- [ ] **Step 2:** `npm --prefix gestao_web test` — Expected: FAIL nos casos novos.
- [ ] **Step 3:** Implementar o serviço e trocar as chamadas listadas acima. Remover `gradeService.listarFeriados`/`cadastrarFeriado`/`excluirFeriado` e seus usos (o `cadastrarFeriado` antigo apagava presenças por `data_checkin`; some junto).
- [ ] **Step 4:** `npm --prefix gestao_web test && npm --prefix gestao_web run lint && npm --prefix gestao_web run build` — Expected: verde.
- [ ] **Step 5: Commit** (`feat(agenda): grade e agendamento respeitam fechamentos`).

---

### Task 6: Tela "Fechar agenda"

**Files:**
- Create: `gestao_web/src/pages/Agenda/components/ModalFechamentos.jsx`
- Create: `gestao_web/src/pages/Agenda/hooks/useFechamentos.js`
- Delete: `gestao_web/src/pages/Agenda/components/ModalFeriados.jsx`, `gestao_web/src/pages/Agenda/hooks/useFeriados.js`
- Modify: `gestao_web/src/pages/Agenda/Agenda.jsx` (abre `ModalFechamentos`, título "Fechar agenda")

**Interfaces:**
- Consumes: Task 5 (`fechamentoService`), Task 4 (`rotuloFechamento`).
- Produces: `ModalFechamentos({ onAlterado })`:
  - Formulário: **De** (data, obrigatório), **Até** (data, padrão = De), **Só algumas horas** (checkbox que mostra **Das**/**Às**, `type="time"`), **Motivo** (obrigatório). Validação local: Até ≥ De; Às > Das; Até ≥ hoje.
  - Botão **Ver o que será desmarcado** → `fechamentoService.previa` → mostra "Vai desmarcar **N** alunas em **M** aulas. Elas ficam com a aula em haver." e, se houver, "**K** aulas experimentais neste período (não serão mexidas): <nome> — <dd/MM HH:mm>". Mudar qualquer campo apaga a prévia.
  - **Fechar agenda** (só depois da prévia; travado com ref enquanto grava) → `criar` → toast `Agenda fechada. N aulas desmarcadas.` → `onAlterado()` (invalida `['fechamentos']`, `['agenda','dadosMes']`, `['matriculas-fixas']`, `['fechamentos','contagens']`).
  - Lista **Fechamentos futuros** (`listarComContagens(hoje)`): `rotuloFechamento` + motivo + "N alunas · M desmarcações" + leads, botão **Reabrir** → `ModalConfirmacao` "Reabrir a agenda em <rótulo>? As alunas desmarcadas por este fechamento voltam a ficar marcadas (menos as que já usaram a aula em reposição)." → `reabrir` (travado com ref) → toast `Agenda reaberta. N aulas remarcadas.` → `onAlterado()`.

- [ ] **Step 1:** Implementar o modal e o hook; trocar no `Agenda.jsx`; apagar `ModalFeriados`/`useFeriados`.
- [ ] **Step 2:** `npm --prefix gestao_web test && npm --prefix gestao_web run lint && npm --prefix gestao_web run build` — Expected: verde.
- [ ] **Step 3: Commit** (`feat(agenda): tela para fechar e reabrir a agenda`).

---

### Task 7: Importar feriados nacionais com prévia, e aviso no app da aluna

**Files:**
- Modify: `gestao_web/src/services/feriadosService.js` (`buscarFeriadosNacionais(ano): Promise<{data, nome}[]>` só busca na BrasilAPI; remove a escrita em `feriados`), `gestao_web/src/pages/ConfiguracoesFeriados.jsx`
- Create: `gestao_web/src/components/aluno/AvisoFechamentoAgenda.jsx`
- Modify: `gestao_web/src/pages/AreaAluno.jsx` (mostra o aviso no topo)
- Test: `gestao_web/src/lib/fechamentoAgenda.test.js` (+ `feriadosParaImportar`)

**Interfaces:**
- Consumes: Task 5 (`fechamentoService.listar`, `previa`, `criar`, `meusAvisos`), Task 4.
- Produces:
  - `feriadosParaImportar(feriadosApi: {data, nome}[], fechamentos: Fechamento[], hoje: string): {data, nome}[]` em `lib/fechamentoAgenda.js` — só `data >= hoje` e sem `fechamentoDoDiaInteiro` existente.
  - `ConfiguracoesFeriados`: "Importar feriados de <ano>" busca, filtra com `feriadosParaImportar`, chama `previa` de cada um e mostra lista com checkbox (marcados por padrão) e "N alunas desmarcadas"; **Criar fechamentos selecionados** (travado) → `criar({..., motivo: '<nome> (Feriado Nacional)', origem: 'feriado_nacional'})` em sequência → toast com o total. Os fechamentos existentes aparecem listados (somente leitura; reabrir fica na Agenda).
  - `AvisoFechamentoAgenda()` — `useQuery(['aluno','avisos-fechamento'], fechamentoService.meusAvisos)`; para cada aviso: "O estúdio estará fechado <rotuloFechamento> (<motivo>). Suas aulas de <dd/MM, dd/MM> ficaram em haver."; nada quando a lista é vazia ou dá erro.

- [ ] **Step 1: Teste que falha** para `feriadosParaImportar` (passado sai; dia já coberto por dia inteiro sai; dia só com faixa continua).
- [ ] **Step 2:** `npm --prefix gestao_web test -- src/lib/fechamentoAgenda.test.js` — Expected: FAIL.
- [ ] **Step 3:** Implementar a função, a tela de importação e o aviso.
- [ ] **Step 4:** `npm --prefix gestao_web test && npm --prefix gestao_web run lint && npm --prefix gestao_web run build` — Expected: verde.
- [ ] **Step 5: Commit** (`feat(agenda): importar feriados com prévia e aviso de fechamento no app`).

---

### Task 8: Conferência na tela contra o staging

Dev server do worktree em modo staging (`gestao_web/.env.staging.local` com URL/anon do staging; `npx vite --mode staging --port 5174 --strictPort` em segundo plano + `preview_start {url}`; o usuário entra com o admin de teste). Semear `[TESTE FECH]` (modalidade, turma recorrente, aluna com plano ativo e modalidade, turma fixa, uma presença avulsa, um lead pendente) e apagar no fim.

- [ ] **Step 1:** Prévia de um fechamento de dia inteiro mostra alunas, aulas e o lead; **Fechar agenda** desmarca; a grade mostra o dia fechado; o perfil da aluna mostra +1 reposição pendente; `notificacoes_pendentes` tem 1 `agenda_fechada`.
- [ ] **Step 2:** Faixa 18:00–19:00: a aula das 18:00 some da grade, a das 20:00 continua; clicar num horário dentro da faixa avisa que está fechado.
- [ ] **Step 3:** "Agendar na Turma" numa data fechada é recusado com a mensagem.
- [ ] **Step 4:** Duplo clique em **Fechar agenda** e em **Reabrir** gera um fechamento só / uma reabertura só (conferir no banco).
- [ ] **Step 5:** Reabrir remarca a aluna avulsa e remove a linha do fixo (conferir no banco).
- [ ] **Step 6:** Logar como a aluna de teste (o usuário entra): o aviso aparece na Área da Aluna e o dia fechado aparece como bloqueado em "Agendar aulas".
- [ ] **Step 7:** Importar feriados: só futuros e não cobertos; prévia por feriado; cria os selecionados.

---

### Task 9: PR (rascunho) e publicação

- [ ] **Step 1:** Commitar spec/plano no branch; abrir o PR **como rascunho** com o roteiro de deploy abaixo.
- [ ] **Step 2 (pede confirmação ao usuário):** em produção, `supabase db push --linked` das duas migrations (Docker Desktop rodando), depois `supabase functions deploy processar-notificacoes --project-ref spmvrzftyqxalprpceqn`.
- [ ] **Step 3:** `select public.aplicar_fechamentos_pendentes()` em produção (prévia, só leitura) e mostrar ao usuário quantas alunas/aulas cada feriado futuro desmarca.
- [ ] **Step 4 (pede confirmação ao usuário):** `select public.aplicar_fechamentos_pendentes(false)`.
- [ ] **Step 5:** Marcar o PR como pronto; o merge publica o frontend. Até o merge, o frontend antigo ainda escreve em `feriados` (ignorada) — por isso fazer o merge logo depois do Step 4.
