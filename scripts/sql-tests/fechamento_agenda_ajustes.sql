-- Teste dos ajustes do fechamento da agenda (migration 20261130120000, sobre
-- 20261127120000 e 20261127121000).
--
-- O que garante:
--   S1: _aula_ocorre, _aula_fechada e _fechamento_da_aula são consultas
--       "planas" (não chamam outras funções internas public._*), continuam
--       sem SECURITY DEFINER, com search_path vazio e com as mesmas
--       permissões.
--   E1: _aula_ocorre = _aula_ocorre_base AND NOT _aula_fechada, e
--       _aula_fechada = (_fechamento_da_aula IS NOT NULL), para todas as
--       turmas do banco nos próximos 14 dias.
--   P1: reabrir não remarca a aula de quem teve o plano da aula pausado
--       depois do fechamento: a avulsa fica cancelada (em haver), sem
--       ligação; a linha do fixo criada pelo fechamento é apagada (desde
--       20261201120000: as regras do dia decidem o fixo de novo); nenhuma
--       conta como remarcada/removida.
--   P2: o mesmo quando o fim do plano (data_fim) passou para antes da aula
--       (fixo: 1 dia antes; avulsa: 5 dias antes, fora da folga do app que
--       20261201120000 passou a dar no reabrir).
--   H1: fechamento criado agora não fecha a aula que começou há 30 min
--       (_aula_fechada falso, _aula_ocorre verdadeiro, o gatilho deixa gravar
--       'agendado'); a aula daqui a 2 h fica fechada (o gatilho recusa).
--   H2: feriado copiado (origem 'feriado') com criado_em no começo da
--       véspera fecha o dia inteiro, inclusive a aula que já começou; e
--       nenhum feriado copiado ficou com criado_em depois disso.
--
-- Dados [TESTE FECHAJ], e-mails teste-fechaj-*@iluminus.test; SEMPRE termina
-- em RAISE EXCEPTION, então tudo é desfeito. Cada caso roda num sub-bloco que
-- termina com o erro proposital SQLSTATE 'TR001' (desfaz só aquele caso);
-- qualquer outro erro vira falha do caso.
--
-- Resultado: "RESULTADO FECHAMENTO-AJUSTES: PASSOU (n/n)" ou
--            "RESULTADO FECHAMENTO-AJUSTES: FALHOU (k falha(s) em n casos): ...".
--
-- Como rodar (staging, a partir da raiz do repo): concatene
-- scripts/sql-tests/_fixtures.sql e este arquivo num arquivo FORA do repo e
-- rode o resultado (ver scripts/sql-tests/README.md):
--   cat scripts/sql-tests/_fixtures.sql scripts/sql-tests/fechamento_agenda_ajustes.sql > /tmp/t.sql
--   supabase db query --linked --project-ref mytmreoqysbxisszludl \
--     --output-format text -f /tmp/t.sql
-- Para testar a migration antes de aplicá-la, ponha-a antes das fixtures,
-- tudo entre BEGIN; e ROLLBACK;. O RAISE final desfaz tudo.
--
-- Pré-requisitos: um aluno com role 'admin' e auth_id (a conta E2E de
-- staging); rodar entre 00:35 e 21:30 de Brasília (H1/H2 usam turmas de hoje
-- 30 min antes e 2 h depois de agora). Não depende de não haver outros
-- fechamentos: as asserções olham só as turmas do teste (P1/P2 usam uma
-- turma às 05:17 de 30 min e uma faixa 05:17-05:18; a checagem de dados
-- recusa rodar se outra turma ocorrer nesse minuto em v_seg).

-- Roda p_sql (devolve um jsonb) como authenticated com o login p_claims.
CREATE FUNCTION pg_temp.fa_como(p_claims text, p_sql text)
RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
  v jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims', p_claims, true);
  SET LOCAL ROLE authenticated;
  EXECUTE p_sql INTO v;
  RESET ROLE;
  RETURN v;
END;
$$;

DO $test$
DECLARE
  v_agora timestamp := now() AT TIME ZONE 'America/Sao_Paulo';
  v_hoje  date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  v_seg   date := date_trunc('week', ((now() AT TIME ZONE 'America/Sao_Paulo')::date + 7)::timestamp)::date;
  v_h_30  time := date_trunc('minute', (now() AT TIME ZONE 'America/Sao_Paulo') - interval '30 minutes')::time;
  v_h_fut time := date_trunc('minute', (now() AT TIME ZONE 'America/Sao_Paulo') + interval '2 hours')::time;
  u_a uuid := gen_random_uuid();
  u_b uuid := gen_random_uuid();
  u_p uuid := gen_random_uuid();
  v_admin uuid;
  c_admin text;
  v_prof uuid; v_mod uuid; v_plano int;
  a_a bigint; a_b bigint;
  pa_a uuid; pa_b uuid;
  v_aula bigint; v_aula_pas bigint; v_aula_fut bigint;
  v_f bigint;
  v_falhas text[] := '{}';
  v_total int := 0;
  v_j jsonb;
  v_n int; v_txt text; v_recusado boolean;
  v_id_a bigint; v_id_b bigint;
BEGIN
  SELECT auth_id INTO v_admin FROM alunos WHERE role = 'admin' AND auth_id IS NOT NULL ORDER BY id LIMIT 1;
  IF v_admin IS NULL THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-AJUSTES: SEM DADOS (precisa de 1 admin com auth_id)';
  END IF;
  IF v_agora::time NOT BETWEEN '00:35' AND '21:30' THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-AJUSTES: SEM DADOS (rodar entre 00:35 e 21:30 de Brasília)';
  END IF;
  -- H1 espera que nada além do fechamento do próprio caso cubra hoje.
  IF EXISTS (SELECT 1 FROM agenda_fechamentos WHERE v_hoje BETWEEN data_inicio AND data_fim) THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-AJUSTES: SEM DADOS (há fechamento real cobrindo hoje)';
  END IF;
  -- P1/P2 comparam remarcadas/removidas: nenhuma outra turma no minuto 05:17 de v_seg.
  IF EXISTS (SELECT 1 FROM agenda a
              WHERE public._aula_ocorre_base(a.id, v_seg)
                AND a.horario < '05:18'
                AND a.horario::interval + make_interval(mins => coalesce(a.duracao_minutos, 60)) > '05:17'::interval) THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-AJUSTES: SEM DADOS (há turma real às 05:17 de segunda)';
  END IF;

  c_admin := json_build_object('sub', v_admin, 'role', 'authenticated')::text;

  ---------------------------------------------------------------- dados
  INSERT INTO auth.users (instance_id, id, email, aud, role, created_at, updated_at) VALUES
    ('00000000-0000-0000-0000-000000000000', u_a, 'teste-fechaj-a@iluminus.test', 'authenticated', 'authenticated', now(), now()),
    ('00000000-0000-0000-0000-000000000000', u_b, 'teste-fechaj-b@iluminus.test', 'authenticated', 'authenticated', now(), now()),
    ('00000000-0000-0000-0000-000000000000', u_p, 'teste-fechaj-p@iluminus.test', 'authenticated', 'authenticated', now(), now());

  INSERT INTO professores (nome, email, auth_id) VALUES ('Zuleica [TESTE FECHAJ]', 'teste-fechaj-p@iluminus.test', u_p)
  RETURNING id INTO v_prof;

  INSERT INTO modalidades (nome, area, capacidade_padrao, professor_id)
  VALUES ('[TESTE FECHAJ] Dança', 'Dança', 10, v_prof) RETURNING id INTO v_mod;

  INSERT INTO planos (nome, preco, duracao_meses, frequencia_semanal, regras_acesso)
  VALUES ('[TESTE FECHAJ] Mensal', 100, 1, 2, '[{"modalidade":"Dança","limite":3}]') RETURNING id INTO v_plano;

  SELECT t.aluno_id, t.plano_aluno_id INTO a_a, pa_a
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECHAJ] Aluna A', 'teste-fechaj-a@iluminus.test', v_plano,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod], p_auth_id => u_a) t;
  SELECT t.aluno_id, t.plano_aluno_id INTO a_b, pa_b
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECHAJ] Aluna B', 'teste-fechaj-b@iluminus.test', v_plano,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod], p_auth_id => u_b) t;

  -- Turma de segunda às 05:17 (30 min): A fixa, B com agendado avulso em v_seg.
  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECHAJ] Dança 05h17', 'segunda-feira', '05:17', 30, 10, true, v_mod, v_prof) RETURNING id INTO v_aula;
  INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula);
  INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_b, v_aula, v_seg, 'agendado', 'avulso');

  -- Turmas de hoje: uma começou há 30 min, outra começa daqui a 2 h.
  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECHAJ] Dança começou', public._dia_semana_pt(v_hoje), v_h_30, 60, 10, true, v_mod, v_prof)
  RETURNING id INTO v_aula_pas;
  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECHAJ] Dança depois', public._dia_semana_pt(v_hoje), v_h_fut, 60, 10, true, v_mod, v_prof)
  RETURNING id INTO v_aula_fut;

  ---------------------------------------------------------------- S1: funções planas
  v_total := v_total + 1;
  BEGIN
    FOREACH v_txt IN ARRAY ARRAY[
      'public._aula_ocorre(bigint,date)',
      'public._aula_fechada(bigint,date)',
      'public._fechamento_da_aula(bigint,date,boolean)'
    ] LOOP
      IF (SELECT p.prosrc ~ 'public\._' FROM pg_proc p WHERE p.oid = to_regprocedure(v_txt)) THEN
        v_falhas := v_falhas || ('S1: ' || v_txt || ' ainda chama função interna');
      END IF;
      IF (SELECT p.prosecdef OR NOT ('search_path=""' = ANY (coalesce(p.proconfig, '{}'))) OR p.provolatile <> 's'
            FROM pg_proc p WHERE p.oid = to_regprocedure(v_txt)) THEN
        v_falhas := v_falhas || ('S1: segurança/search_path/volatilidade mudou em ' || v_txt);
      END IF;
      IF has_function_privilege('anon', v_txt, 'EXECUTE') THEN
        v_falhas := v_falhas || ('S1: anon executa ' || v_txt);
      END IF;
    END LOOP;
    IF has_function_privilege('authenticated', 'public._aula_fechada(bigint,date)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public._fechamento_da_aula(bigint,date,boolean)', 'EXECUTE')
       OR NOT has_function_privilege('service_role', 'public._aula_fechada(bigint,date)', 'EXECUTE')
       OR NOT has_function_privilege('service_role', 'public._fechamento_da_aula(bigint,date,boolean)', 'EXECUTE') THEN
      v_falhas := v_falhas || 'S1: permissões de _aula_fechada/_fechamento_da_aula mudaram'::text;
    END IF;
  EXCEPTION WHEN OTHERS THEN v_falhas := v_falhas || ('S1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- E1: equivalência
  v_total := v_total + 1;
  BEGIN
    -- Um fechamento de faixa em v_seg, para haver turma fechada e aberta.
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '05:17', '05:18', '[TESTE FECHAJ] E1');
    SELECT count(*) INTO v_n
      FROM agenda a
     CROSS JOIN generate_series(v_hoje::timestamp, (v_hoje + 13)::timestamp, interval '1 day') g(d)
     WHERE public._aula_ocorre(a.id, g.d::date)
             IS DISTINCT FROM (public._aula_ocorre_base(a.id, g.d::date) AND NOT public._aula_fechada(a.id, g.d::date))
        OR public._aula_fechada(a.id, g.d::date)
             IS DISTINCT FROM (public._fechamento_da_aula(a.id, g.d::date) IS NOT NULL);
    IF v_n <> 0 THEN
      v_falhas := v_falhas || ('E1: ' || v_n || ' ocorrência(s) divergentes');
    END IF;
    IF public._aula_ocorre(v_aula, v_seg) OR NOT public._aula_ocorre(v_aula, v_seg + 7) THEN
      v_falhas := v_falhas || 'E1: turma do teste com _aula_ocorre errado'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('E1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- P: plano mudou antes de reabrir
  -- P1: pausa começa a cobrir a data depois do fechamento
  v_total := v_total + 1;
  BEGIN
    v_j := pg_temp.fa_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_seg, v_seg, '05:17', '05:18', 'P1'));
    v_f := (v_j->>'id')::bigint;
    SELECT id INTO v_id_a FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg;
    SELECT id INTO v_id_b FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg;
    IF v_id_a IS NULL OR (SELECT status FROM presencas WHERE id = v_id_b) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || ('P1: fechamento não desmarcou A e B: ' || v_j::text);
    END IF;
    INSERT INTO pausas_plano (aluno_id, plano_aluno_id, data_inicio, data_prevista_volta, motivo) VALUES
      (a_a, pa_a, v_hoje + 1, v_seg + 30, '[TESTE FECHAJ] Pausa'),
      (a_b, pa_b, v_hoje + 1, v_seg + 30, '[TESTE FECHAJ] Pausa');
    UPDATE planos_aluno SET pausado_desde = v_hoje + 1 WHERE id IN (pa_a, pa_b);
    v_j := pg_temp.fa_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 0 OR (v_j->>'removidas')::int IS DISTINCT FROM 0 THEN
      v_falhas := v_falhas || ('P1: resposta diferente do esperado: ' || v_j::text);
    END IF;
    IF (SELECT status FROM presencas WHERE id = v_id_b) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || 'P1: agendado da aluna pausada voltou a agendado'::text;
    END IF;
    IF EXISTS (SELECT 1 FROM presencas WHERE id = v_id_a) THEN
      v_falhas := v_falhas || 'P1: linha do fixo da aluna pausada não foi apagada'::text;
    END IF;
    IF EXISTS (SELECT 1 FROM agenda_fechamento_presencas WHERE presenca_id IN (v_id_a, v_id_b)) THEN
      v_falhas := v_falhas || 'P1: linha continua ligada a um fechamento'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('P1: ' || SQLERRM);
  END;

  -- P2: data_fim do plano passou para antes da aula
  v_total := v_total + 1;
  BEGIN
    v_j := pg_temp.fa_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_seg, v_seg, '05:17', '05:18', 'P2'));
    v_f := (v_j->>'id')::bigint;
    SELECT id INTO v_id_a FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg;
    SELECT id INTO v_id_b FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg;
    UPDATE planos_aluno SET data_fim = v_seg - 1 WHERE id = pa_a;
    UPDATE planos_aluno SET data_fim = v_seg - 5 WHERE id = pa_b;
    v_j := pg_temp.fa_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 0 OR (v_j->>'removidas')::int IS DISTINCT FROM 0 THEN
      v_falhas := v_falhas || ('P2: resposta diferente do esperado: ' || v_j::text);
    END IF;
    IF (SELECT status FROM presencas WHERE id = v_id_b) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || 'P2: agendado depois do fim do plano voltou a agendado'::text;
    END IF;
    IF EXISTS (SELECT 1 FROM presencas WHERE id = v_id_a) THEN
      v_falhas := v_falhas || 'P2: linha do fixo depois do fim do plano não foi apagada'::text;
    END IF;
    IF EXISTS (SELECT 1 FROM agenda_fechamento_presencas WHERE presenca_id IN (v_id_a, v_id_b)) THEN
      v_falhas := v_falhas || 'P2: linha continua ligada a um fechamento'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('P2: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- H: aula que já começou
  -- H1
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_hoje, v_hoje, '[TESTE FECHAJ] H1')
    RETURNING id INTO v_f;
    IF public._aula_fechada(v_aula_pas, v_hoje) OR public._fechamento_da_aula(v_aula_pas, v_hoje) IS NOT NULL
       OR NOT public._aula_ocorre(v_aula_pas, v_hoje) THEN
      v_falhas := v_falhas || 'H1: aula que começou há 30 min ficou fechada'::text;
    END IF;
    v_recusado := false;
    BEGIN
      INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_a, v_aula_pas, v_hoje, 'agendado', 'avulso');
    EXCEPTION WHEN OTHERS THEN v_recusado := true;
    END;
    IF v_recusado THEN
      v_falhas := v_falhas || 'H1: gatilho recusou agendado na aula que já começou'::text;
    END IF;
    IF NOT public._aula_fechada(v_aula_fut, v_hoje) OR public._fechamento_da_aula(v_aula_fut, v_hoje) IS DISTINCT FROM v_f
       OR public._aula_ocorre(v_aula_fut, v_hoje) THEN
      v_falhas := v_falhas || 'H1: aula daqui a 2 h não ficou fechada'::text;
    END IF;
    v_recusado := false;
    BEGIN
      INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_a, v_aula_fut, v_hoje, 'agendado', 'avulso');
    EXCEPTION WHEN OTHERS THEN v_recusado := true;
    END;
    IF NOT v_recusado THEN
      v_falhas := v_falhas || 'H1: gatilho aceitou agendado na aula fechada daqui a 2 h'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('H1: ' || SQLERRM);
  END;

  -- H2
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo, origem, criado_em)
    VALUES (v_hoje, v_hoje, '[TESTE FECHAJ] H2', 'feriado', ((v_hoje - 1)::timestamp AT TIME ZONE 'America/Sao_Paulo'));
    IF NOT public._aula_fechada(v_aula_pas, v_hoje) OR NOT public._aula_fechada(v_aula_fut, v_hoje) THEN
      v_falhas := v_falhas || 'H2: feriado copiado não fecha o dia inteiro'::text;
    END IF;
    SELECT count(*) INTO v_n FROM agenda_fechamentos
     WHERE origem = 'feriado'
       AND criado_em > ((data_inicio - 1)::timestamp AT TIME ZONE 'America/Sao_Paulo');
    IF v_n <> 0 THEN
      v_falhas := v_falhas || ('H2: ' || v_n || ' feriado(s) copiado(s) com criado_em depois da véspera');
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('H2: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- resultado
  RESET ROLE;
  RAISE EXCEPTION 'RESULTADO FECHAMENTO-AJUSTES: %',
    CASE WHEN cardinality(v_falhas) = 0 THEN 'PASSOU (' || v_total || '/' || v_total || ')'
         ELSE 'FALHOU (' || cardinality(v_falhas) || ' falha(s) em ' || v_total || ' casos): ' || array_to_string(v_falhas, ' | ') END;
END
$test$;
