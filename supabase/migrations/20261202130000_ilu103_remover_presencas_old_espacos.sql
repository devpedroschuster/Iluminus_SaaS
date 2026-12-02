-- ILU-103 — apaga as tabelas legadas presencas_old e espacos.
--
-- Ficaram de fora da ILU-89 porque tinham dados. Conferido em produção
-- (2026-12-02) antes de escrever:
--   * presencas_old: 235 linhas (aulas de 07/04 a 06/06/2026; última linha
--     criada em 20/06/2026). Das 161 presenças de alunos, 146 já existem em
--     presencas (mesmo aluno, aula e dia do check-in). Dos 74 visitantes, 72
--     já estão em leads pelo nome. A gestão decidiu (2026-12-02) que o resto
--     não tem valor para o estúdio: apagar com backup, sem importar nada.
--   * espacos: 2 linhas. A única referência era a FK agendas.espaco_id, que
--     saiu na ILU-89. O front usa a coluna de texto agenda.espaco.
--   * Nenhuma função, view, política, job do cron, Edge Function ou código do
--     front cita as duas. RLS ligado e sem política: ninguém lê pela API.
--
-- Backup: CSV/JSON das duas tabelas tirados de produção em 2026-12-02 e
-- entregues ao usuário fora do repositório (têm nomes e telefones de
-- visitantes), mais o backup diário do GitHub Actions
-- (.github/workflows/db-backup.yml).
--
-- Down: supabase/migrations-down/20261202130000_ilu103_remover_presencas_old_espacos.sql
-- Teste: scripts/sql-tests/ilu103_presencas_old_espacos_removidas.sql
--
-- Sem CASCADE: se algo inesperado depender destas tabelas, a migration
-- falha em vez de levar junto.

-- Trava: só apaga se as tabelas continuam paradas como na conferência
-- (nada novo foi gravado nelas). Se algo mudou, aborta tudo.
DO $trava$
DECLARE
  v_linhas bigint;
  v_ultima timestamptz;
BEGIN
  IF to_regclass('public.presencas_old') IS NOT NULL THEN
    SELECT count(*), max(created_at) INTO v_linhas, v_ultima FROM public.presencas_old;
    IF v_linhas > 235 OR v_ultima > timestamptz '2026-06-21 00:00:00+00' THEN
      RAISE EXCEPTION 'ILU-103: public.presencas_old mudou desde a conferência (% linha(s), última em %); confira antes de apagar.',
        v_linhas, v_ultima;
    END IF;
  END IF;

  IF to_regclass('public.espacos') IS NOT NULL THEN
    SELECT count(*) INTO v_linhas FROM public.espacos;
    IF v_linhas > 2 THEN
      RAISE EXCEPTION 'ILU-103: public.espacos tem % linha(s) (esperado até 2); confira antes de apagar.', v_linhas;
    END IF;
  END IF;
END
$trava$;

-- DROP TABLE também a tira da publicação supabase_realtime e leva junto a
-- sequência do id (presencas_id_seq / espacos_id_seq, ambas da própria tabela).
DROP TABLE IF EXISTS public.presencas_old;
DROP TABLE IF EXISTS public.espacos;
