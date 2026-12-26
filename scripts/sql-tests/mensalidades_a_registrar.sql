-- Teste do recorrente "a registrar" (20261226130000).
--
-- R1 a R9, R12 e R13 usam a regra com "hoje" fixo em 2026-12-26 e corte 2026-11-01:
--   R1:  semestral desde 06/10, novembro pago: só dezembro (06/12, valor do ciclo).
--   R2:  ciclo à vista: nada.
--   R3:  cobrança em aberto no mês: nada.
--   R4:  bolsista e inativo: nada.
--   R5:  renovado no meio: o ciclo antigo não conta depois do início do novo.
--   R6:  início no dia 31: novembro vence 30/11, dezembro 31/12.
--   R7:  pausa aberta tira os meses; com volta em 01/12, só dezembro.
--   R8:  encerrado em 30/11: só novembro.
--   R9:  dois planos: pagar um não cobre o outro.
--   R12: ciclo antigo sem pagamento: só a partir do corte.
--   R13: mesmo início, recorrente finalizado + à vista ativo: nada.
-- Com "hoje" de verdade, como admin autenticado:
--   R10: dispensar marca o mês e não cria mensalidade nem comissão; desfazer
--        volta; motivo vazio e mês que não está a registrar são recusados.
--   R11: quem não é admin não lista nem dispensa; a regra interna e a tabela
--        não são acessíveis a authenticated.
--
-- Dados [TESTE AR], e-mails teste-ar-*@iluminus.test; SEMPRE termina em RAISE.
-- Como rodar: ver scripts/sql-tests/README.md (com _fixtures.sql antes).
-- Pré-requisito: um aluno com role 'admin' e auth_id (a conta E2E de staging).

CREATE FUNCTION pg_temp.ar_aluno(p_plano int, p_inicio date, p_fim date, p_forma text, p_valor numeric,
                                 p_status text DEFAULT 'ativo', p_ativo boolean DEFAULT true, p_bolsista boolean DEFAULT false)
RETURNS TABLE(aluno_id bigint, plano_aluno_id uuid)
LANGUAGE plpgsql AS $$
#variable_conflict use_column
DECLARE v_al bigint; v_pa uuid;
BEGIN
  SELECT t.aluno_id, t.plano_aluno_id INTO v_al, v_pa
    FROM pg_temp.teste_aluno_com_plano('[TESTE AR] T', 'teste-ar-t@iluminus.test', p_plano, p_inicio, p_fim,
                                       p_ativo => p_ativo, p_bolsista => p_bolsista) t;
  INSERT INTO public.historico_planos (aluno_id, plano_id, data_inicio, data_fim, valor_pago, status, forma_recebimento, plano_aluno_id)
  VALUES (v_al, p_plano, p_inicio, p_fim, p_valor, p_status, p_forma, v_pa);
  RETURN QUERY SELECT v_al, v_pa;
END;
$$;

CREATE FUNCTION pg_temp.ar_vencimentos(p_aluno bigint, p_hoje date DEFAULT '2026-12-26')
RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(r.data_vencimento::text, ',' ORDER BY r.data_vencimento, r.plano_nome), '-')
    FROM public._mensalidades_a_registrar(p_hoje, p_aluno) r WHERE NOT r.dispensada
$$;

CREATE FUNCTION pg_temp.ar_cobranca(p_aluno bigint, p_plano int, p_pa uuid, p_venc date, p_status text)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO public.mensalidades (aluno_id, plano_id, plano_aluno_id, data_vencimento, data_pagamento, status, tipo_aula, valor_pago, valor_esperado)
  VALUES (p_aluno, p_plano, p_pa, p_venc, CASE WHEN p_status = 'pago' THEN p_venc END, p_status, 'regular',
          CASE WHEN p_status = 'pago' THEN 200 END, 200)
$$;

DO $test$
DECLARE
  v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  v_mes  date := date_trunc('month', (now() AT TIME ZONE 'America/Sao_Paulo'))::date;
  v_admin uuid; c_admin text; c_aluno text;
  v_p int; v_p2 int; v_al bigint; v_pa uuid; v_pb uuid;
  v_r text; v_r2 text; v_n int; v_n2 int;
  v_falhas text[] := '{}';
  v_total int := 13;
BEGIN
  SELECT auth_id INTO v_admin FROM alunos WHERE role = 'admin' AND auth_id IS NOT NULL ORDER BY id LIMIT 1;
  IF v_admin IS NULL THEN
    RAISE EXCEPTION 'RESULTADO A-REGISTRAR: SEM DADOS (precisa de 1 admin com auth_id)';
  END IF;
  c_admin := json_build_object('sub', v_admin, 'role', 'authenticated')::text;
  c_aluno := json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text;

  UPDATE configuracoes_repasse SET corte_competencia = '2026-11-01' WHERE corte_competencia IS DISTINCT FROM '2026-11-01';
  INSERT INTO planos (nome, preco, duracao_meses, frequencia_semanal) VALUES ('[TESTE AR] P1', 250, 6, 1) RETURNING id INTO v_p;
  INSERT INTO planos (nome, preco, duracao_meses, frequencia_semanal) VALUES ('[TESTE AR] P2', 300, 6, 1) RETURNING id INTO v_p2;

  -- R1
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-10-06', '2027-04-05', 'recorrente', 225);
    PERFORM pg_temp.ar_cobranca(v_al, v_p, v_pa, '2026-11-10', 'pago');
    v_r := pg_temp.ar_vencimentos(v_al);
    SELECT r.valor::text || '/' || r.competencia || '/' || r.plano_nome INTO v_r2
      FROM public._mensalidades_a_registrar('2026-12-26', v_al) r;
    IF v_r <> '2026-12-06' OR v_r2 NOT LIKE '225%/2026-12-01/[TESTE AR] P1' THEN
      v_falhas := v_falhas || format('R1: %s (%s)', v_r, v_r2);
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R1: ' || SQLERRM);
  END;

  -- R2
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-10-06', '2027-04-05', 'a_vista', 1350);
    v_r := pg_temp.ar_vencimentos(v_al);
    IF v_r <> '-' THEN v_falhas := v_falhas || ('R2: ' || v_r); END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R2: ' || SQLERRM);
  END;

  -- R3
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-12-18', '2027-06-17', 'recorrente', 225);
    PERFORM pg_temp.ar_cobranca(v_al, v_p, v_pa, '2026-12-18', 'pendente');
    v_r := pg_temp.ar_vencimentos(v_al);
    IF v_r <> '-' THEN v_falhas := v_falhas || ('R3: ' || v_r); END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R3: ' || SQLERRM);
  END;

  -- R4
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-10-06', '2027-04-05', 'recorrente', 225, p_bolsista => true);
    v_r := pg_temp.ar_vencimentos(v_al);
    UPDATE alunos SET bolsista = false, ativo = false WHERE id = v_al;
    v_r2 := pg_temp.ar_vencimentos(v_al);
    IF v_r <> '-' OR v_r2 <> '-' THEN v_falhas := v_falhas || format('R4: bolsista %s, inativo %s', v_r, v_r2); END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R4: ' || SQLERRM);
  END;

  -- R5
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-11-08', '2027-05-07', 'recorrente', 225, 'finalizado');
    INSERT INTO historico_planos (aluno_id, plano_id, data_inicio, data_fim, valor_pago, status, forma_recebimento, plano_aluno_id)
    VALUES (v_al, v_p2, '2026-12-08', '2027-01-08', 300, 'ativo', 'recorrente', v_pa);
    v_r := pg_temp.ar_vencimentos(v_al);
    SELECT string_agg(r.plano_nome, ',' ORDER BY r.data_vencimento) INTO v_r2 FROM public._mensalidades_a_registrar('2026-12-26', v_al) r;
    IF v_r <> '2026-11-08,2026-12-08' OR v_r2 <> '[TESTE AR] P1,[TESTE AR] P2'
       OR pg_temp.ar_vencimentos(v_al, '2027-02-20') <> '2026-11-08,2026-12-08' THEN
      v_falhas := v_falhas || format('R5: %s (%s); em fev %s', v_r, v_r2, pg_temp.ar_vencimentos(v_al, '2027-02-20'));
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R5: ' || SQLERRM);
  END;

  -- R6
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-10-31', '2027-04-29', 'recorrente', 225);
    v_r := pg_temp.ar_vencimentos(v_al);
    IF v_r <> '2026-11-30,2026-12-31' THEN v_falhas := v_falhas || ('R6: ' || v_r); END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R6: ' || SQLERRM);
  END;

  -- R7
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-10-06', '2027-04-05', 'recorrente', 225);
    INSERT INTO pausas_plano (aluno_id, plano_aluno_id, data_inicio, data_prevista_volta, motivo)
    VALUES (v_al, v_pa, '2026-11-01', '2026-12-01', '[TESTE AR]');
    v_r := pg_temp.ar_vencimentos(v_al);
    UPDATE pausas_plano SET data_retorno = '2026-12-01', dias_devolvidos = 30 WHERE plano_aluno_id = v_pa;
    v_r2 := pg_temp.ar_vencimentos(v_al);
    IF v_r <> '-' OR v_r2 <> '2026-12-06' THEN v_falhas := v_falhas || format('R7: aberta %s, retomada %s', v_r, v_r2); END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R7: ' || SQLERRM);
  END;

  -- R8
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-10-06', '2027-04-05', 'recorrente', 225);
    UPDATE planos_aluno SET encerrado_em = '2026-11-30' WHERE id = v_pa;
    v_r := pg_temp.ar_vencimentos(v_al);
    IF v_r <> '2026-11-06' THEN v_falhas := v_falhas || ('R8: ' || v_r); END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R8: ' || SQLERRM);
  END;

  -- R9
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-12-06', '2027-06-05', 'recorrente', 225);
    INSERT INTO planos_aluno (aluno_id, plano_id, data_inicio, data_fim) VALUES (v_al, v_p2, '2026-12-10', '2027-06-09') RETURNING id INTO v_pb;
    INSERT INTO historico_planos (aluno_id, plano_id, data_inicio, data_fim, valor_pago, status, forma_recebimento, plano_aluno_id)
    VALUES (v_al, v_p2, '2026-12-10', '2027-06-09', 300, 'ativo', 'recorrente', v_pb);
    PERFORM pg_temp.ar_cobranca(v_al, v_p, v_pa, '2026-12-06', 'pago');
    v_r := pg_temp.ar_vencimentos(v_al);
    IF v_r <> '2026-12-10' THEN v_falhas := v_falhas || ('R9: ' || v_r); END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R9: ' || SQLERRM);
  END;

  -- R12
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-08-15', '2027-08-14', 'recorrente', 225);
    v_r := pg_temp.ar_vencimentos(v_al);
    IF v_r <> '2026-11-15,2026-12-15' THEN v_falhas := v_falhas || ('R12: ' || v_r); END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R12: ' || SQLERRM);
  END;

  -- R13
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, '2026-10-06', '2027-04-05', 'recorrente', 225, 'finalizado');
    INSERT INTO historico_planos (aluno_id, plano_id, data_inicio, data_fim, valor_pago, status, forma_recebimento, plano_aluno_id)
    VALUES (v_al, v_p, '2026-10-06', '2027-04-05', 1350, 'ativo', 'a_vista', v_pa);
    v_r := pg_temp.ar_vencimentos(v_al);
    IF v_r <> '-' THEN v_falhas := v_falhas || ('R13: ' || v_r); END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R13: ' || SQLERRM);
  END;

  -- R10
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, v_mes, (v_mes + interval '6 months')::date - 1, 'recorrente', 225);
    v_n := (SELECT count(*) FROM mensalidades) + (SELECT count(*) FROM repasses_lancamentos);
    PERFORM set_config('request.jwt.claims', c_admin, true);
    SET LOCAL ROLE authenticated;
    BEGIN
      PERFORM public.dispensar_mensalidade(v_pa, v_mes, '  ');
      v_falhas := v_falhas || 'R10: aceitou motivo vazio'::text;
    EXCEPTION WHEN raise_exception THEN NULL;
    END;
    BEGIN
      PERFORM public.dispensar_mensalidade(v_pa, (v_mes + interval '1 month')::date, 'mês futuro');
      v_falhas := v_falhas || 'R10: aceitou mês que não está a registrar'::text;
    EXCEPTION WHEN raise_exception THEN NULL;
    END;
    -- O dia do mês não importa, e repetir não dá erro.
    PERFORM public.dispensar_mensalidade(v_pa, v_mes + 4, ' combinado ');
    PERFORM public.dispensar_mensalidade(v_pa, v_mes, 'de novo');
    SELECT string_agg(r.competencia || '/' || r.dispensada || '/' || coalesce(r.dispensa_motivo, '-'), ',') INTO v_r
      FROM public.listar_mensalidades_a_registrar(v_al) r;
    PERFORM public.desfazer_dispensa_mensalidade(v_pa, v_mes);
    SELECT string_agg(r.competencia || '/' || r.dispensada, ',') INTO v_r2 FROM public.listar_mensalidades_a_registrar(v_al) r;
    RESET ROLE;
    v_n2 := (SELECT count(*) FROM mensalidades) + (SELECT count(*) FROM repasses_lancamentos);
    IF v_r IS DISTINCT FROM v_mes || '/true/combinado' OR v_r2 IS DISTINCT FROM v_mes || '/false' OR v_n <> v_n2 THEN
      v_falhas := v_falhas || format('R10: dispensado %s; desfeito %s; linhas %s para %s', v_r, v_r2, v_n, v_n2);
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R10: ' || SQLERRM);
  END;
  RESET ROLE;

  -- R11
  BEGIN
    SELECT * INTO v_al, v_pa FROM pg_temp.ar_aluno(v_p, v_mes, (v_mes + interval '6 months')::date - 1, 'recorrente', 225);
    PERFORM set_config('request.jwt.claims', c_aluno, true);
    SET LOCAL ROLE authenticated;
    BEGIN
      PERFORM * FROM public.listar_mensalidades_a_registrar();
      v_falhas := v_falhas || 'R11: não admin listou'::text;
    EXCEPTION WHEN raise_exception THEN NULL;
    END;
    BEGIN
      PERFORM public.dispensar_mensalidade(v_pa, v_mes, 'x');
      v_falhas := v_falhas || 'R11: não admin dispensou'::text;
    EXCEPTION WHEN raise_exception THEN NULL;
    END;
    BEGIN
      PERFORM public.desfazer_dispensa_mensalidade(v_pa, v_mes);
      v_falhas := v_falhas || 'R11: não admin desfez'::text;
    EXCEPTION WHEN raise_exception THEN NULL;
    END;
    RESET ROLE;
    IF has_function_privilege('authenticated', 'public._mensalidades_a_registrar(date, bigint)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.listar_mensalidades_a_registrar(bigint)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.dispensar_mensalidade(uuid, date, text)', 'EXECUTE')
       OR has_table_privilege('authenticated', 'public.mensalidades_dispensadas', 'SELECT')
       OR has_table_privilege('anon', 'public.mensalidades_dispensadas', 'SELECT') THEN
      v_falhas := v_falhas || 'R11: permissão a mais'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL; WHEN OTHERS THEN v_falhas := v_falhas || ('R11: ' || SQLERRM);
  END;
  RESET ROLE;

  IF cardinality(v_falhas) = 0 THEN
    RAISE EXCEPTION 'RESULTADO A-REGISTRAR: PASSOU (%/%)', v_total, v_total;
  END IF;
  RAISE EXCEPTION 'RESULTADO A-REGISTRAR: FALHOU (% falha(s) em % casos): %',
    cardinality(v_falhas), v_total, array_to_string(v_falhas, ' | ');
END;
$test$;
