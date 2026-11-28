-- Desfaz 20261127121000_fechamento_agenda_rpcs.sql.
--
-- Derruba as 10 funções criadas por ela (só funções novas; nenhuma definição
-- anterior foi trocada). A estrutura de 20261127120000 fica intacta: os
-- fechamentos, as ligações e as aulas em haver já gravados continuam, só não
-- dá mais para criar/reabrir/aplicar pelas RPCs. Para desfazer também a
-- estrutura, rode depois a down de 20261127120000.
--
-- Não desfaz a mensagem 'agenda_fechada' da Edge Function
-- processar-notificacoes (inofensiva sem as RPCs).
--
-- Rodar só manualmente, com confirmação (ver supabase/migrations-down/README.md).

DROP FUNCTION IF EXISTS public.listar_avisos_fechamento_aluno();
DROP FUNCTION IF EXISTS public.listar_fechamentos(date);
DROP FUNCTION IF EXISTS public.aplicar_fechamentos_pendentes(boolean);
DROP FUNCTION IF EXISTS public.reabrir_fechamento(bigint);
DROP FUNCTION IF EXISTS public.criar_fechamento(date, date, time, time, text, text);
DROP FUNCTION IF EXISTS public.previa_fechamento(date, date, time, time);
DROP FUNCTION IF EXISTS public._aplicar_fechamento(bigint);
DROP FUNCTION IF EXISTS public._previa_fechamento(date, date, time, time);
DROP FUNCTION IF EXISTS public._leads_fechamento(date, date, time, time);
DROP FUNCTION IF EXISTS public._ocorrencias_fechamento(date, date, time, time);
