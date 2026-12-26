-- Desfaz 20261226130000_mensalidades_a_registrar.sql.
--
-- Apaga também os meses dispensados (mensalidades_dispensadas): exporte a
-- tabela antes, se importarem. Nenhuma mensalidade ou comissão é afetada.
-- O frontend que chama listar_mensalidades_a_registrar mostra um aviso de erro
-- sem ela: volte o frontend antes.
--
-- Rodar só manualmente, com confirmação (ver supabase/migrations-down/README.md).

DROP FUNCTION IF EXISTS public.desfazer_dispensa_mensalidade(uuid, date);
DROP FUNCTION IF EXISTS public.dispensar_mensalidade(uuid, date, text);
DROP FUNCTION IF EXISTS public.listar_mensalidades_a_registrar(bigint);
DROP FUNCTION IF EXISTS public._mensalidades_a_registrar(date, bigint);
DROP TABLE IF EXISTS public.mensalidades_dispensadas;
