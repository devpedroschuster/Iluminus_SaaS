-- Teste da remoção das tabelas legadas presencas_old e espacos (ILU-103).
--
-- O que garante:
--   1. nenhuma das duas tabelas existe;
--   2. as sequências delas (presencas_id_seq, espacos_id_seq) foram junto;
--   3. a publicação supabase_realtime não cita mais presencas_old;
--   4. nenhuma função, view ou política do schema public cita as duas;
--   5. o que fica está intacto: presencas e leads existem; o id de presencas
--      continua identity na sequência presencas_novo_id_seq (que apesar do
--      nome é dela) — o nome presencas_id_seq era da presencas_old.
--
-- Só lê o catálogo; mesmo assim termina em RAISE EXCEPTION, como os outros.
-- Resultado: "RESULTADO ILU-103: PASSOU (5/5)" ou "RESULTADO ILU-103: FALHOU: ...".
--
-- Como rodar (staging):
--   supabase db query --linked --project-ref mytmreoqysbxisszludl \
--     -f scripts/sql-tests/ilu103_presencas_old_espacos_removidas.sql

DO $test$
DECLARE
  v_falhas text[] := '{}';
  v_lista  text;
  v_nomes  text := '\m(presencas_old|espacos)\M';
BEGIN
  -- 1. tabelas removidas
  SELECT string_agg(n, ', ') INTO v_lista
  FROM unnest(ARRAY['presencas_old', 'espacos']) AS n
  WHERE to_regclass('public.' || n) IS NOT NULL;
  IF v_lista IS NOT NULL THEN
    v_falhas := v_falhas || ('1: ainda existem ' || v_lista);
  END IF;

  -- 2. sequências removidas junto
  SELECT string_agg(n, ', ') INTO v_lista
  FROM unnest(ARRAY['presencas_id_seq', 'espacos_id_seq']) AS n
  WHERE to_regclass('public.' || n) IS NOT NULL;
  IF v_lista IS NOT NULL THEN
    v_falhas := v_falhas || ('2: ainda existem ' || v_lista);
  END IF;

  -- 3. realtime
  IF EXISTS (SELECT 1 FROM pg_publication_tables
             WHERE pubname = 'supabase_realtime' AND schemaname = 'public'
               AND tablename IN ('presencas_old', 'espacos')) THEN
    v_falhas := v_falhas || '3: supabase_realtime ainda cita presencas_old/espacos'::text;
  END IF;

  -- 4. ninguém mais cita o que saiu
  SELECT string_agg(o, ', ') INTO v_lista FROM (
    SELECT p.oid::regprocedure::text AS o FROM pg_proc p
    WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc ~ v_nomes
    UNION ALL
    SELECT 'view ' || schemaname || '.' || viewname FROM pg_views
    WHERE schemaname = 'public' AND definition ~ v_nomes
    UNION ALL
    SELECT 'política ' || pol.polrelid::regclass::text || '.' || pol.polname FROM pg_policy pol
    WHERE (coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') || ' ' || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), '')) ~ v_nomes
  ) s;
  IF v_lista IS NOT NULL THEN
    v_falhas := v_falhas || ('4: ainda citam o que saiu: ' || v_lista);
  END IF;

  -- 5. o que fica está intacto
  IF to_regclass('public.presencas') IS NULL OR to_regclass('public.leads') IS NULL THEN
    v_falhas := v_falhas || '5: presencas ou leads sumiu'::text;
  END IF;
  IF pg_get_serial_sequence('public.presencas', 'id') IS DISTINCT FROM 'public.presencas_novo_id_seq' THEN
    v_falhas := v_falhas || ('5: id de presencas mudou (' || coalesce(pg_get_serial_sequence('public.presencas', 'id'), 'sem sequência') || ')');
  END IF;

  RAISE EXCEPTION 'RESULTADO ILU-103: %',
    CASE WHEN cardinality(v_falhas) = 0 THEN 'PASSOU (5/5)'
         ELSE 'FALHOU: ' || array_to_string(v_falhas, ' | ') END;
END
$test$;
