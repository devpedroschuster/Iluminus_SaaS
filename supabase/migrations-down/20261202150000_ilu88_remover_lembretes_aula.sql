-- Down de supabase/migrations/20261202150000_ilu88_remover_lembretes_aula.sql
--
-- Recria a coluna `alunos.push_token` (vazia: estava sem nenhum valor em
-- produção quando foi removida) e o job `despertador-lembretes`.
--
-- O job original tinha a URL, a chave anon e o CRON_SECRET escritos no texto.
-- Este down lê a URL e o segredo do Vault (`project_url` e `cron_secret`, os
-- mesmos do job `processar-notificacoes`), então nenhum segredo vai para o git.
--
-- Antes de rodar, restaure a Edge Function a partir do histórico do git
-- (pasta supabase/functions/lembretes-aula e o bloco [functions.lembretes-aula]
-- do supabase/config.toml, como estavam antes do PR do Bloco 5) e publique
-- sem verificação de JWT, porque o job se autentica só pelo `x-cron-secret`
-- (a função confere esse header), como o `processar-notificacoes`:
--   supabase functions deploy lembretes-aula --no-verify-jwt --project-ref <ref>

ALTER TABLE public.alunos ADD COLUMN IF NOT EXISTS push_token text;

SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'despertador-lembretes';
SELECT cron.schedule(
  'despertador-lembretes',
  '0 21 * * *',
  $job$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'project_url')
           || '/functions/v1/lembretes-aula',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret')
    )
  )
  $job$
);
