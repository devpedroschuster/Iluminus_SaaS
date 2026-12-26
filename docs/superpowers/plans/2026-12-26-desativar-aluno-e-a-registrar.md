# Desativar aluno libera a grade e recorrente "a registrar" — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Desativar um aluno o tira da grade fixa na hora, e todo mês recorrente sem pagamento registrado aparece para a gestão como "A registrar".

**Architecture:** A limpeza da grade é um gatilho em `alunos`. A regra do "a registrar" é uma função SQL só (`_mensalidades_a_registrar`), exposta à gestão por uma RPC; as telas leem a mesma consulta e uma lib pura decide selo e filtros. Nenhuma cobrança nasce sozinha.

**Tech Stack:** Postgres/Supabase (migrations + `supabase/migrations-down/`), testes em `scripts/sql-tests/`, React 19 + React Query + vitest.

**Spec:** `docs/superpowers/specs/2026-12-26-desativar-aluno-e-recorrente-a-registrar-design.md`

## Global Constraints

- Migrations testadas no staging (`mytmreoqysbxisszludl`) com a "down". Produção (`spmvrzftyqxalprpceqn`) só com ok explícito do usuário.
- O merge publica o frontend: PR em **rascunho** até as migrations estarem em produção.
- Nunca criar mensalidade sozinho (ILU-116). Nunca mudar regra ou valor de comissão.
- "Hoje" no banco = `(now() AT TIME ZONE 'America/Sao_Paulo')::date`; no front = `hojeBrasilia()`.
- Meses de `configuracoes_repasse.corte_competencia` (11/2026) até o mês atual.
- Aluno não vê "a registrar" no portal.

## Review Focus

1. Ciclo que começa no dia 31: novembro vence dia 30, sem pular mês — caso R6.
2. Renovação antes do fim: o ciclo antigo não cobra meses depois do início do novo — caso R5.
3. Aluno com dois planos: pagar um não esconde o outro — caso R9.
4. Registrar um mês com outra cobrança em aberto: o formulário não quita a cobrança errada — Task 4, conferido na tela.
5. Falha ao carregar o "a registrar": a tela avisa, não mostra "tudo em dia" — Task 5.

---

### Task 1: Desativar libera a grade (banco)

**Files:** `supabase/migrations/20261226120000_desativar_libera_grade.sql`, a down de mesmo nome, `scripts/sql-tests/desativar_libera_grade.sql`

**Produces:** gatilho `trg_alunos_desativar_libera_grade` e `public._liberar_grade_aluno(bigint) returns void`.

- [ ] Teste: A1 desativar apaga `agenda_fixa` e cancela `agendado` de hoje em diante com motivo `Aluno desativado`; histórico, plano, modalidades, cobranças e outro aluno intactos. A2 reativar não devolve. A3 editar outro campo não dispara. A4 funciona como admin autenticado.
- [ ] Rodar no staging sem a migration: A1 e A4 falham.
- [ ] Escrever a migration (gatilho `AFTER UPDATE OF ativo`, `WHEN OLD.ativo IS TRUE AND NEW.ativo IS NOT TRUE`), com a limpeza dos já inativos, e a down.
- [ ] Rodar dentro de `BEGIN; ... ROLLBACK;`: PASSOU (4/4). Commit.

### Task 2: Regra "a registrar" e dispensa (banco)

**Files:** `supabase/migrations/20261226130000_mensalidades_a_registrar.sql`, a down, `scripts/sql-tests/mensalidades_a_registrar.sql`

**Produces:**
- `listar_mensalidades_a_registrar(p_aluno_id bigint DEFAULT NULL)` → `aluno_id, aluno_nome, telefone, plano_aluno_id, plano_id, plano_nome, competencia, data_vencimento, valor, dispensada, dispensa_motivo`
- `dispensar_mensalidade(p_plano_aluno_id uuid, p_competencia date, p_motivo text) returns void`
- `desfazer_dispensa_mensalidade(p_plano_aluno_id uuid, p_competencia date) returns void`
- `_mensalidades_a_registrar(p_hoje date, p_aluno_id bigint)`: a regra, com a data como parâmetro para o teste.

- [ ] Teste: casos R1 a R13 descritos no cabeçalho do arquivo.
- [ ] Rodar sem a migration: falha. Escrever migration e down. Rodar: PASSOU (13/13). Commit.

### Task 3: Lib pura, serviço e hook

**Files:** `gestao_web/src/lib/aRegistrar.js` (+ teste), `gestao_web/src/services/financeiroService.js` (+ teste), `gestao_web/src/hooks/useARegistrar.js`, `gestao_web/src/lib/mensalidades.js` (`CONSULTAS_FINANCEIRAS`)

**Produces:**
- `rotuloMesCurto(data)` → `'dez/2026'`; `pendentes(linhas)`; `vencidasARegistrar(linhas, hoje)` (vencimento `<=` hoje); `separarPorMes(linhas, mes, ano)` → `{ doMes, anteriores }`; `totalARegistrar(linhas)`; `seloPagamento({ linhas, atrasadas, alunoId, planoAlunoId, hoje })` → `null | { codigo: 'atrasado'|'a_registrar', rotulo, tone }`, atraso primeiro.
- `financeiroService.listarARegistrar(alunoId?)`, `.dispensarMes(planoAlunoId, competencia, motivo)`, `.desfazerDispensa(planoAlunoId, competencia)`, `.listarPlanosAtrasados(hoje)`.
- `useARegistrar(alunoId?)` → `{ linhas, loading, erro }`; `useSelosPagamento()` → `{ seloDo(alunoId, planoAlunoId?), erro }`.

- [ ] Testes da lib e do serviço, ver falhar, implementar, ver passar. Commit.

### Task 4: Quadro e registro do pagamento

**Files:** `gestao_web/src/components/financeiro/QuadroARegistrar.jsx` (+ teste), `gestao_web/src/components/ModalAdicionarPagamentoManual.jsx`, `gestao_web/src/pages/Financeiro.jsx`, `gestao_web/src/components/financeiro/AbaFinanceiroAluno.jsx`

- `QuadroARegistrar({ titulo, linhas, mostrarAluno, hoje })`: lista, total, "Registrar pagamento", "Dispensar" (pede motivo) e dispensados com "Desfazer".
- `ModalAdicionarPagamentoManual` ganha `inicial = { planoAlunoId, planoId, vencimento, valor, competencia }`: plano fixo nesse, sem escolher cobrança em aberto sozinho.

- [ ] Teste do quadro com `renderToStaticMarkup`; implementar; ligar nas duas telas. Commit.

### Task 5: Selos na lista, no perfil e no Dashboard

**Files:** `gestao_web/src/pages/Alunos.jsx`, `gestao_web/src/components/aluno/PlanosDoAluno.jsx`, `gestao_web/src/pages/Dashboard.jsx`

- "Em dia" sai quando há selo de pagamento; vencido, vencendo e pausado ficam, com o selo ao lado.
- Lista: a data verde vira neutra quando há selo. Textos novos de desativar e reativar.
- Dashboard: aviso "N mensalidades a registrar" com link; "Todos em dia" só sem atraso, sem mês a registrar e sem erro.

- [ ] Implementar, rodar `npm test`, `npm run lint`, `npm run build`. Commit.

### Task 6: Staging, navegador, revisão e PR

- [ ] Aplicar as duas migrations no staging, rodar os testes SQL e a down em transação desfeita.
- [ ] Conferir as telas no navegador com dados `[TESTE]` e apagá-los no fim.
- [ ] Revisar o diff, prévia só leitura em produção, PR em rascunho.
