-- Desfaz supabase/migrations/20261201130000_ilu119_coalesce_auth_role.sql:
-- volta `coalesce(auth.role(), '') = 'service_role'` para
-- `auth.role() = 'service_role'` em toda função do schema public.
-- Antes da "up" nenhuma função usava `coalesce(auth.role(), '')`, então a
-- troca inversa devolve exatamente o texto anterior. Só mexe no corpo das
-- funções (CREATE OR REPLACE mantém dono e grants); não há dados envolvidos.
--
-- ATENÇÃO: reabre a brecha da ILU-119 (auth.role() nulo passa pelo IF).

DO $$
DECLARE
  f      record;
  v_def  text;
  v_novo text;
  v_n    int := 0;
BEGIN
  FOR f IN
    SELECT p.oid, p.oid::regprocedure::text AS assinatura
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.prokind = 'f'
       AND p.prosrc ~ 'coalesce\(auth\.role\(\), ''''\) = ''service_role'''
     ORDER BY 2
  LOOP
    v_def  := pg_get_functiondef(f.oid);
    v_novo := regexp_replace(
      v_def,
      'coalesce\(auth\.role\(\), ''''\) = ''service_role''',
      'auth.role() = ''service_role''',
      'g'
    );
    EXECUTE v_novo;
    v_n := v_n + 1;
    RAISE NOTICE 'ILU-119 down: % revertida', f.assinatura;
  END LOOP;
  RAISE NOTICE 'ILU-119 down: % funções revertidas', v_n;
END;
$$;
