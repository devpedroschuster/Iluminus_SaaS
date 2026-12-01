-- ILU-119: endurecer a checagem de permissão das RPCs.
--
-- As funções checam `IF NOT (auth.role() = 'service_role' OR public.is_admin())`.
-- Com auth.role() NULL (um papel do banco sem claims de JWT) e is_admin()
-- falso, a expressão vira NOT (NULL OR false) = NULL e o IF não dispara —
-- a função seguiria como se a pessoa tivesse permissão. Hoje não é
-- explorável (anon não tem EXECUTE e o PostgREST sempre manda os claims),
-- mas a checagem não pode depender disso.
--
-- Troca, em toda função do schema public, `auth.role() = 'service_role'`
-- por `coalesce(auth.role(), '') = 'service_role'` (nunca NULL). O corpo de
-- cada função é lido do próprio banco (pg_get_functiondef) e recriado com
-- CREATE OR REPLACE, que mantém dono, grants, SECURITY DEFINER e search_path.
-- Em produção, em 2026-12-01, eram 22 funções (pausa/retomada/encerramento
-- do plano, mensalidades, comissões/repasses, frequência, disponibilidade).
--
-- Funções novas: escrever já com `coalesce(auth.role(), '') = 'service_role'`.
-- Uma migration futura que recriar uma destas funções a partir de um texto
-- antigo traria o padrão de volta — o último bloco abaixo é a checagem a
-- repetir nesse caso.
--
-- Down: supabase/migrations-down/20261201130000_ilu119_coalesce_auth_role.sql

DO $$
DECLARE
  f          record;
  v_def      text;
  v_novo     text;
  v_trocadas int := 0;
BEGIN
  FOR f IN
    SELECT p.oid, p.oid::regprocedure::text AS assinatura
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.prokind = 'f'
       AND p.prosrc ~ 'auth\.role\(\)\s*=\s*''service_role'''
     ORDER BY 2
  LOOP
    v_def  := pg_get_functiondef(f.oid);
    v_novo := regexp_replace(
      v_def,
      'auth\.role\(\)\s*=\s*''service_role''',
      'coalesce(auth.role(), '''') = ''service_role''',
      'g'
    );
    IF v_novo = v_def THEN
      RAISE EXCEPTION 'ILU-119: % deveria mudar e não mudou', f.assinatura;
    END IF;
    EXECUTE v_novo;
    v_trocadas := v_trocadas + 1;
    RAISE NOTICE 'ILU-119: % atualizada', f.assinatura;
  END LOOP;

  RAISE NOTICE 'ILU-119: % funções atualizadas', v_trocadas;
END;
$$;

-- Nenhuma função do schema public pode ter sobrado com o padrão antigo.
DO $$
DECLARE
  v_restantes text;
BEGIN
  SELECT string_agg(p.oid::regprocedure::text, ', ')
    INTO v_restantes
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.prosrc ~ 'auth\.role\(\)\s*=\s*''service_role''';
  IF v_restantes IS NOT NULL THEN
    RAISE EXCEPTION 'ILU-119: ainda com auth.role() = ''service_role'': %', v_restantes;
  END IF;
END;
$$;
