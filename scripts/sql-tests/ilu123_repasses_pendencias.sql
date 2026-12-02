-- Teste das pendências da ILU-123 (migration 20261202120000).
--
-- O que garante (professor P = o primeiro da tabela; meses de 2030, longe de
-- qualquer dado real):
--   C1: corte_competencia com dia diferente de 1 é recusado (CHECK).
--   C2: comissão regular e de plano livre não entra em mês fechado (gatilho).
--   C3: comissão regular em mês aberto entra normalmente.
--   C4: avulsa em mês fechado continua entrando (comportamento de antes).
--   C5: excluir_comissao de linha em mês fechado continua recusado.
--   C6: listar_comissoes_da_mensalidade devolve a coluna competencia.
--   C7: fechar_comissao_mes com dia no meio do mês fecha o mês inteiro
--       (normaliza para o 1º) e soma as linhas do mês.
--
-- Rode com: supabase db query --linked -f scripts/sql-tests/ilu123_repasses_pendencias.sql
-- SEMPRE termina em RAISE EXCEPTION com o resultado ("RESULTADO: ..."), então
-- tudo é desfeito. Cada caso roda num sub-bloco; OK/FALHA vai no resultado.
DO $teste$
DECLARE
  v_prof uuid;
  v_res  text := '';
  v_id   uuid;
  v_n    int;
  v_tot  numeric;
  v_mes  date;
BEGIN
  SELECT id INTO v_prof FROM professores ORDER BY id LIMIT 1;
  IF v_prof IS NULL THEN
    RAISE EXCEPTION 'SEM DADOS: nenhum professor.';
  END IF;

  -- Agir como a plataforma (service_role) nas funções que checam permissão.
  PERFORM set_config('request.jwt.claim.role', 'service_role', true);
  PERFORM set_config('request.jwt.claims', '{"role":"service_role"}', true);

  INSERT INTO fechamento_comissoes (professor_id, mes_referencia, valor_total, data_pagamento)
  VALUES (v_prof, '2030-01-01', 0, now());

  -- C1
  BEGIN
    UPDATE configuracoes_repasse SET corte_competencia = '2026-11-15';
    v_res := v_res || 'C1 FALHA (aceitou dia 15); ';
  EXCEPTION WHEN check_violation THEN
    v_res := v_res || 'C1 OK; ';
  END;

  -- C2
  BEGIN
    INSERT INTO repasses_lancamentos (professor_id, tipo_aula, modalidade, valor, data_referencia, status, competencia)
    VALUES (v_prof, 'regular', '[TESTE 123]', 100, '2030-01-01', 'pendente', '2030-01-01');
    v_res := v_res || 'C2a FALHA (regular entrou em mês fechado); ';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%já foi fechado%' THEN v_res := v_res || 'C2a OK; ';
    ELSE v_res := v_res || 'C2a FALHA (' || SQLERRM || '); '; END IF;
  END;
  BEGIN
    INSERT INTO repasses_lancamentos (professor_id, tipo_aula, modalidade, valor, data_referencia, status, competencia)
    VALUES (v_prof, 'plano_livre', '[TESTE 123]', 50, '2030-01-20', 'pendente', '2029-12-01');
    v_res := v_res || 'C2b FALHA (plano livre entrou em mês fechado); ';
  EXCEPTION WHEN raise_exception THEN
    v_res := v_res || 'C2b OK; ';
  END;

  -- C3
  BEGIN
    INSERT INTO repasses_lancamentos (professor_id, tipo_aula, modalidade, valor, data_referencia, status, competencia)
    VALUES (v_prof, 'regular', '[TESTE 123]', 100, '2030-02-01', 'pendente', '2030-01-01');
    INSERT INTO repasses_lancamentos (professor_id, tipo_aula, modalidade, valor, data_referencia, status, competencia)
    VALUES (v_prof, 'regular', '[TESTE 123]', 70, '2030-02-01', 'pendente', '2030-02-01');
    v_res := v_res || 'C3 OK; ';
  EXCEPTION WHEN OTHERS THEN
    v_res := v_res || 'C3 FALHA (' || SQLERRM || '); ';
  END;

  -- C4
  BEGIN
    INSERT INTO repasses_lancamentos (professor_id, tipo_aula, modalidade, valor, data_referencia, status)
    VALUES (v_prof, 'avulsa', '[TESTE 123]', 30, '2030-01-01', 'pendente');
    v_res := v_res || 'C4 OK; ';
  EXCEPTION WHEN OTHERS THEN
    v_res := v_res || 'C4 FALHA (' || SQLERRM || '); ';
  END;

  -- C5: linha gravada com o mês aberto, depois o mês fecha.
  BEGIN
    INSERT INTO repasses_lancamentos (professor_id, tipo_aula, modalidade, valor, data_referencia, status, competencia)
    VALUES (v_prof, 'regular', '[TESTE 123]', 100, '2030-03-01', 'pendente', '2030-03-01')
    RETURNING id INTO v_id;
    INSERT INTO fechamento_comissoes (professor_id, mes_referencia, valor_total, data_pagamento)
    VALUES (v_prof, '2030-03-01', 100, now());
    BEGIN
      PERFORM public.excluir_comissao(v_id);
      v_res := v_res || 'C5 FALHA (excluiu em mês fechado); ';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM LIKE '%já foi fechado%' THEN v_res := v_res || 'C5 OK; ';
      ELSE v_res := v_res || 'C5 FALHA (' || SQLERRM || '); '; END IF;
    END;
  END;

  -- C6
  IF pg_get_function_result('public.listar_comissoes_da_mensalidade(bigint)'::regprocedure) LIKE '%competencia date%' THEN
    v_res := v_res || 'C6 OK; ';
  ELSE
    v_res := v_res || 'C6 FALHA (sem coluna competencia); ';
  END IF;

  -- C7: 2030-02 tem 100 + 70 (C3).
  BEGIN
    SELECT f.mes_referencia, f.valor_total INTO v_mes, v_tot
      FROM public.fechar_comissao_mes(v_prof, '2030-02-15') f;
    SELECT count(*) INTO v_n FROM fechamento_comissoes WHERE professor_id = v_prof AND mes_referencia = '2030-02-01';
    IF v_mes = '2030-02-01' AND v_tot = 170 AND v_n = 1 THEN v_res := v_res || 'C7 OK; ';
    ELSE v_res := v_res || format('C7 FALHA (mes %s total %s n %s); ', v_mes, v_tot, v_n); END IF;
  EXCEPTION WHEN OTHERS THEN
    v_res := v_res || 'C7 FALHA (' || SQLERRM || '); ';
  END;

  RAISE EXCEPTION 'RESULTADO: %', v_res;
END;
$teste$;
