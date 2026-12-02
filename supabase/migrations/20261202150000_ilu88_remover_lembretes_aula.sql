-- ILU-88: desliga os lembretes de aula para alunos, que nunca foram enviados.
--
-- O job `despertador-lembretes` (21h) chamava a Edge Function `lembretes-aula`,
-- que só enviava para `alunos.push_token` pela API da Expo, um app mobile
-- antigo. Nada no app web grava esse token: 0 de 125 alunos com token em
-- produção (2026-12-02). Decisão de 2026-12-02: remover até haver demanda.
-- Quando os alunos passarem a usar o app, o lembrete volta como web push
-- (`push_subscriptions` + `sw.js`, o mesmo fluxo dos professores).
--
-- A função `lembretes-aula` sai do repositório no mesmo PR e é apagada do
-- projeto com `supabase functions delete lembretes-aula`.
--
-- O job dos professores (`processar-notificacoes`, ILU-97) lê a URL e o
-- segredo do Vault, não deste job, então não é afetado. Down em
-- supabase/migrations-down/20261202150000_ilu88_remover_lembretes_aula.sql.

SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'despertador-lembretes';

ALTER TABLE public.alunos DROP COLUMN IF EXISTS push_token;
