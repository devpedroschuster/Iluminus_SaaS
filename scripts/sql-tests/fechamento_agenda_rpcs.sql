-- Teste das RPCs do fechamento da agenda (migration 20261127121000, sobre a
-- 20261127120000).
--
-- O que garante:
--   S1: as RPCs existem, são SECURITY DEFINER com search_path vazio; as
--       públicas só para authenticated, as internas para ninguém.
--   P1: previa_fechamento conta aulas, alunas e desmarcações (fixa com plano
--       pausado fica fora), traz o lead e não grava nada; não-admin recusado.
--   C1: criar_fechamento desmarca (agendado -> cancelado; fixo -> linha
--       cancelado), liga ao fechamento com o status anterior, grava
--       aplicado_em, avisa o professor uma vez (agenda_fechada) e nenhuma
--       notificação por linha; o lead fica intocado.
--   C2: a aula em haver entra em fn_resumo_frequencia_aluno como reposição
--       pendente.
--   C3: validações (sem permissão, fim no passado, motivo, origem).
--   C4: aula de hoje que já começou não é desmarcada.
--   R1..R4: reabrir_fechamento remarca/apaga sem notificar por linha; não
--       desfaz cancelamento usado em reposição; não remarca enquanto outro
--       fechamento cobre a aula (e passa a ligação para ele); recusa
--       fechamento que já passou.
--   A1: aplicar_fechamentos_pendentes — prévia sem gravar, aplica (pelo
--       postgres, sem login), depois lista vazia; não-admin recusado.
--   M1: listar_avisos_fechamento_aluno — a aluna afetada vê o aviso com a
--       aula; a pausada não vê nada.
--   L1: listar_fechamentos — contagens das ligações (aplicado) ou da prévia
--       (não aplicado), e os leads.
--
-- Dados [TESTE FECHR], e-mails teste-fechr-*@iluminus.test; SEMPRE termina em
-- RAISE EXCEPTION, então tudo é desfeito. Cada caso roda num sub-bloco que
-- termina com o erro proposital SQLSTATE 'TR001' (desfaz só aquele caso);
-- qualquer outro erro vira falha do caso.
--
-- Resultado: "RESULTADO FECHAMENTO-RPCS: PASSOU (n/n)" ou
--            "RESULTADO FECHAMENTO-RPCS: FALHOU (k falha(s) em n casos): ...".
--
-- Como rodar (staging, a partir da raiz do repo): concatene
-- scripts/sql-tests/_fixtures.sql e este arquivo num arquivo FORA do repo e
-- rode o resultado (ver scripts/sql-tests/README.md):
--   cat scripts/sql-tests/_fixtures.sql scripts/sql-tests/fechamento_agenda_rpcs.sql > /tmp/t.sql
--   supabase db query --linked --project-ref mytmreoqysbxisszludl \
--     --output-format text -f /tmp/t.sql
-- Para testar as migrations antes de aplicá-las, ponha as duas
-- (20261127120000 e 20261127121000) antes das fixtures, tudo entre BEGIN; e
-- ROLLBACK;. O RAISE final desfaz tudo.
--
-- Pré-requisitos: um aluno com role 'admin' e auth_id (a conta E2E de
-- staging); rodar entre 02:05 e 21:30 de Brasília (C2 e C4 usam turmas de
-- hoje 2 h antes e 2 h depois de agora).
--
-- Datas: v_seg é a segunda-feira da semana que vem (entre hoje+1 e hoje+7).
-- Turma 18:00 (60 min) de segunda; aluna A fixa, aluna B com agendado avulso
-- em v_seg, aluna C fixa com o plano pausado desde ontem, lead pendente na
-- turma em v_seg.

-- Roda p_sql (devolve um jsonb) como authenticated com o login p_claims.
CREATE FUNCTION pg_temp.fr_como(p_claims text, p_sql text)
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

-- Roda p_sql como authenticated com o login p_claims e devolve a mensagem de
-- erro ('aceitou' se não deu erro); desfaz o que a chamada gravou.
CREATE FUNCTION pg_temp.fr_erro(p_claims text, p_sql text)
RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    PERFORM set_config('request.jwt.claims', p_claims, true);
    SET LOCAL ROLE authenticated;
    EXECUTE p_sql;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR002';
  EXCEPTION WHEN SQLSTATE 'TR002' THEN RETURN 'aceitou';
  WHEN OTHERS THEN RETURN SQLERRM;
  END;
END;
$$;

DO $test$
DECLARE
  v_agora timestamp := now() AT TIME ZONE 'America/Sao_Paulo';
  v_hoje  date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  v_seg   date := date_trunc('week', ((now() AT TIME ZONE 'America/Sao_Paulo')::date + 7)::timestamp)::date;
  v_h_fut time := date_trunc('minute', (now() AT TIME ZONE 'America/Sao_Paulo') + interval '2 hours')::time;
  v_h_pas time := date_trunc('minute', (now() AT TIME ZONE 'America/Sao_Paulo') - interval '2 hours')::time;
  u_a uuid := gen_random_uuid();
  u_b uuid := gen_random_uuid();
  u_c uuid := gen_random_uuid();
  u_p uuid := gen_random_uuid();
  v_admin uuid;
  c_admin text; c_a text; c_b text; c_c text;
  v_prof uuid; v_mod uuid; v_plano int;
  a_a bigint; a_b bigint; a_c bigint;
  pa_a uuid; pa_c uuid;
  v_aula bigint; v_aula_ter bigint; v_aula_hoje bigint;
  v_lead bigint;
  v_f bigint; v_f2 bigint;
  v_falhas text[] := '{}';
  v_total int := 0;
  v_j jsonb; v_e jsonb;
  v_n int; v_id bigint; v_txt text;
  v_pr presencas%ROWTYPE;
  v_ff agenda_fechamentos%ROWTYPE;
BEGIN
  SELECT auth_id INTO v_admin FROM alunos WHERE role = 'admin' AND auth_id IS NOT NULL ORDER BY id LIMIT 1;
  IF v_admin IS NULL THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-RPCS: SEM DADOS (precisa de 1 admin com auth_id)';
  END IF;
  IF v_agora::time NOT BETWEEN '02:05' AND '21:30' THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-RPCS: SEM DADOS (rodar entre 02:05 e 21:30 de Brasília)';
  END IF;
  -- A1 lista todos os fechamentos pendentes do banco; P1/L1 contam tudo o
  -- que a segunda v_seg desmarcaria.
  IF EXISTS (SELECT 1 FROM agenda_fechamentos WHERE data_fim >= v_hoje) THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-RPCS: SEM DADOS (há fechamento real de hoje em diante)';
  END IF;
  IF EXISTS (SELECT 1 FROM agenda a
              WHERE (public._aula_ocorre_base(a.id, v_seg) OR public._aula_ocorre_base(a.id, v_seg + 7))
                AND (EXISTS (SELECT 1 FROM agenda_fixa af WHERE af.aula_id = a.id)
                     OR EXISTS (SELECT 1 FROM presencas p WHERE p.aula_id = a.id
                                 AND p.data_aula IN (v_seg, v_seg + 7))))
     OR EXISTS (SELECT 1 FROM leads l WHERE l.data_aula IN (v_seg, v_seg + 7) AND l.status_conversao = 'pendente') THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-RPCS: SEM DADOS (há turma real com aluna ou lead nas segundas do teste)';
  END IF;

  c_admin := json_build_object('sub', v_admin, 'role', 'authenticated')::text;
  c_a := json_build_object('sub', u_a, 'role', 'authenticated')::text;
  c_b := json_build_object('sub', u_b, 'role', 'authenticated')::text;
  c_c := json_build_object('sub', u_c, 'role', 'authenticated')::text;

  ---------------------------------------------------------------- dados
  INSERT INTO auth.users (instance_id, id, email, aud, role, created_at, updated_at) VALUES
    ('00000000-0000-0000-0000-000000000000', u_a, 'teste-fechr-a@iluminus.test', 'authenticated', 'authenticated', now(), now()),
    ('00000000-0000-0000-0000-000000000000', u_b, 'teste-fechr-b@iluminus.test', 'authenticated', 'authenticated', now(), now()),
    ('00000000-0000-0000-0000-000000000000', u_c, 'teste-fechr-c@iluminus.test', 'authenticated', 'authenticated', now(), now()),
    ('00000000-0000-0000-0000-000000000000', u_p, 'teste-fechr-p@iluminus.test', 'authenticated', 'authenticated', now(), now());

  INSERT INTO professores (nome, email, auth_id) VALUES ('Zuleica [TESTE FECHR]', 'teste-fechr-p@iluminus.test', u_p)
  RETURNING id INTO v_prof;

  INSERT INTO modalidades (nome, area, capacidade_padrao, professor_id)
  VALUES ('[TESTE FECHR] Dança', 'Dança', 10, v_prof) RETURNING id INTO v_mod;

  INSERT INTO planos (nome, preco, duracao_meses, frequencia_semanal, regras_acesso)
  VALUES ('[TESTE FECHR] Mensal', 100, 1, 2, '[{"modalidade":"Dança","limite":3}]') RETURNING id INTO v_plano;

  SELECT t.aluno_id, t.plano_aluno_id INTO a_a, pa_a
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECHR] Aluna A', 'teste-fechr-a@iluminus.test', v_plano,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod], p_auth_id => u_a) t;
  SELECT t.aluno_id INTO a_b
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECHR] Aluna B', 'teste-fechr-b@iluminus.test', v_plano,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod], p_auth_id => u_b) t;
  SELECT t.aluno_id, t.plano_aluno_id INTO a_c, pa_c
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECHR] Aluna C', 'teste-fechr-c@iluminus.test', v_plano,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod], p_auth_id => u_c,
                                       p_pausado_desde => v_hoje - 1) t;
  INSERT INTO pausas_plano (aluno_id, plano_aluno_id, data_inicio, data_prevista_volta, motivo)
  VALUES (a_c, pa_c, v_hoje - 1, v_seg + 30, '[TESTE FECHR] Pausa');

  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECHR] Dança 18h', 'segunda-feira', '18:00', 60, 10, true, v_mod, v_prof) RETURNING id INTO v_aula;
  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECHR] Dança terça', 'terça-feira', '18:00', 60, 10, true, v_mod, v_prof) RETURNING id INTO v_aula_ter;
  INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula), (a_c, v_aula);

  INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_b, v_aula, v_seg, 'agendado', 'avulso');

  INSERT INTO leads (nome, aula_id, data_aula, status_conversao, professor_id)
  VALUES ('[TESTE FECHR] Lead', v_aula, v_seg, 'pendente', v_prof) RETURNING id INTO v_lead;

  ---------------------------------------------------------------- S: permissões
  v_total := v_total + 1;
  BEGIN
    FOREACH v_txt IN ARRAY ARRAY[
      'public.previa_fechamento(date,date,time,time)',
      'public.criar_fechamento(date,date,time,time,text,text)',
      'public.reabrir_fechamento(bigint)',
      'public.aplicar_fechamentos_pendentes(boolean)',
      'public.listar_fechamentos(date)',
      'public.listar_avisos_fechamento_aluno()',
      'public._ocorrencias_fechamento(date,date,time,time)',
      'public._leads_fechamento(date,date,time,time)',
      'public._previa_fechamento(date,date,time,time)',
      'public._aplicar_fechamento(bigint)'
    ] LOOP
      IF to_regprocedure(v_txt) IS NULL THEN
        v_falhas := v_falhas || ('S1: não existe ' || v_txt);
        CONTINUE;
      END IF;
      IF NOT (SELECT p.prosecdef AND 'search_path=""' = ANY (coalesce(p.proconfig, '{}'))
                FROM pg_proc p WHERE p.oid = to_regprocedure(v_txt)) THEN
        v_falhas := v_falhas || ('S1: sem SECURITY DEFINER / search_path vazio em ' || v_txt);
      END IF;
      IF has_function_privilege('anon', v_txt, 'EXECUTE') THEN
        v_falhas := v_falhas || ('S1: anon executa ' || v_txt);
      END IF;
      IF v_txt LIKE 'public.\_%' THEN
        IF has_function_privilege('authenticated', v_txt, 'EXECUTE')
           OR has_function_privilege('service_role', v_txt, 'EXECUTE') THEN
          v_falhas := v_falhas || ('S1: interna com grant: ' || v_txt);
        END IF;
      ELSIF NOT has_function_privilege('authenticated', v_txt, 'EXECUTE') THEN
        v_falhas := v_falhas || ('S1: authenticated não executa ' || v_txt);
      END IF;
    END LOOP;
  EXCEPTION WHEN OTHERS THEN v_falhas := v_falhas || ('S1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- P: prévia
  v_total := v_total + 1;
  BEGIN
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.previa_fechamento(%L, %L)', v_seg, v_seg));
    IF (v_j->>'aulas')::int IS DISTINCT FROM 1 OR (v_j->>'alunas')::int IS DISTINCT FROM 2
       OR (v_j->>'desmarcacoes')::int IS DISTINCT FROM 2 THEN
      v_falhas := v_falhas || ('P1: contagens diferentes do esperado: ' || v_j::text);
    END IF;
    IF jsonb_array_length(coalesce(v_j->'leads', '[]')) <> 1
       OR (v_j->'leads'->0->>'lead_id')::bigint IS DISTINCT FROM v_lead
       OR v_j->'leads'->0->>'nome' IS DISTINCT FROM '[TESTE FECHR] Lead'
       OR (v_j->'leads'->0->>'data_aula')::date IS DISTINCT FROM v_seg
       OR v_j->'leads'->0->>'atividade' IS DISTINCT FROM '[TESTE FECHR] Dança 18h'
       OR v_j->'leads'->0->>'horario' IS DISTINCT FROM '18:00' THEN
      v_falhas := v_falhas || ('P1: leads diferentes do esperado: ' || coalesce((v_j->'leads')::text, 'null'));
    END IF;
    IF EXISTS (SELECT 1 FROM agenda_fechamentos WHERE data_fim >= v_hoje)
       OR EXISTS (SELECT 1 FROM presencas WHERE aula_id = v_aula AND data_aula = v_seg AND aluno_id <> a_b)
       OR (SELECT status FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg) <> 'agendado' THEN
      v_falhas := v_falhas || 'P1: a prévia gravou algo'::text;
    END IF;
    v_txt := pg_temp.fr_erro(c_a, format('SELECT public.previa_fechamento(%L, %L)', v_seg, v_seg));
    IF v_txt IS DISTINCT FROM 'Sem permissão.' THEN
      v_falhas := v_falhas || ('P1: não-admin: ' || coalesce(v_txt, 'null'));
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('P1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- C: criar
  -- C1
  v_total := v_total + 1;
  BEGIN
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L)', v_seg, v_seg, 'Recesso'));
    v_f := (v_j->>'id')::bigint;
    IF v_f IS NULL OR (v_j->>'canceladas')::int IS DISTINCT FROM 1 OR (v_j->>'criadas')::int IS DISTINCT FROM 1
       OR (v_j->>'professores')::int IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('C1: resposta diferente do esperado: ' || v_j::text);
    END IF;
    SELECT * INTO v_pr FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg;
    IF v_pr.id IS NULL OR v_pr.status IS DISTINCT FROM 'cancelado' OR v_pr.origem IS DISTINCT FROM 'fixo'
       OR v_pr.cancelado_motivo IS DISTINCT FROM 'Agenda fechada: Recesso' OR v_pr.cancelado_em IS NULL THEN
      v_falhas := v_falhas || ('C1: linha da A diferente do esperado: ' || coalesce(row_to_json(v_pr)::text, 'nenhuma'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM agenda_fechamento_presencas
                    WHERE fechamento_id = v_f AND presenca_id = v_pr.id AND status_anterior IS NULL) THEN
      v_falhas := v_falhas || 'C1: linha da A sem ligação com status_anterior NULL'::text;
    END IF;
    SELECT * INTO v_pr FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg;
    IF v_pr.status IS DISTINCT FROM 'cancelado' OR v_pr.cancelado_motivo IS DISTINCT FROM 'Agenda fechada: Recesso'
       OR v_pr.cancelado_em IS NULL THEN
      v_falhas := v_falhas || ('C1: linha da B diferente do esperado: ' || coalesce(row_to_json(v_pr)::text, 'nenhuma'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM agenda_fechamento_presencas
                    WHERE fechamento_id = v_f AND presenca_id = v_pr.id AND status_anterior = 'agendado') THEN
      v_falhas := v_falhas || 'C1: linha da B sem ligação com status_anterior agendado'::text;
    END IF;
    IF (SELECT count(*) FROM agenda_fechamento_presencas WHERE fechamento_id = v_f) <> 2 THEN
      v_falhas := v_falhas || 'C1: número de ligações diferente de 2'::text;
    END IF;
    IF EXISTS (SELECT 1 FROM presencas WHERE aluno_id = a_c) THEN
      v_falhas := v_falhas || 'C1: aluna com plano pausado ganhou linha'::text;
    END IF;
    SELECT * INTO v_ff FROM agenda_fechamentos WHERE id = v_f;
    IF v_ff.aplicado_em IS NULL OR v_ff.motivo IS DISTINCT FROM 'Recesso' OR v_ff.origem IS DISTINCT FROM 'manual'
       OR v_ff.criado_por IS DISTINCT FROM v_admin THEN
      v_falhas := v_falhas || ('C1: fechamento diferente do esperado: ' || row_to_json(v_ff)::text);
    END IF;
    SELECT count(*) INTO v_n FROM notificacoes_pendentes
     WHERE professor_id = v_prof AND tipo = 'agenda_fechada' AND aula_id = v_aula AND aluno_id IS NULL
       AND payload->>'motivo' = 'Recesso' AND (payload->>'data_inicio')::date = v_seg
       AND (payload->>'data_fim')::date = v_seg AND payload->'hora_inicio' = 'null'::jsonb
       AND (payload->>'aulas')::int = 1;
    IF v_n <> 1 OR (SELECT count(*) FROM notificacoes_pendentes WHERE professor_id = v_prof) <> 1 THEN
      v_falhas := v_falhas || ('C1: notificações do professor: '
        || coalesce((SELECT jsonb_agg(jsonb_build_object('tipo', tipo, 'payload', payload))::text
                       FROM notificacoes_pendentes WHERE professor_id = v_prof), 'nenhuma'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM leads WHERE id = v_lead AND status_conversao = 'pendente'
                    AND aula_id = v_aula AND data_aula = v_seg) THEN
      v_falhas := v_falhas || 'C1: lead foi mexido'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('C1: ' || SQLERRM);
  END;

  -- C2: aula de hoje (2 h depois de agora) fechada vira reposição pendente.
  -- O resumo de frequência só olha até hoje, por isso a turma é de hoje.
  v_total := v_total + 1;
  BEGIN
    DELETE FROM agenda_fixa WHERE aluno_id = a_a AND aula_id = v_aula;
    INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
    VALUES ('[TESTE FECHR] Dança hoje', public._dia_semana_pt(v_hoje), v_h_fut, 60, 10, true, v_mod, v_prof)
    RETURNING id INTO v_aula_hoje;
    INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula_hoje);
    v_j := pg_temp.fr_como(c_admin, format(
      'SELECT to_jsonb(r) FROM public.fn_resumo_frequencia_aluno(%s, %L) r', a_a, pa_a));
    IF (v_j->>'reposicoes_pendentes')::int IS DISTINCT FROM 0 THEN
      v_falhas := v_falhas || ('C2: antes do fechamento, resumo: ' || v_j::text);
    END IF;
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_hoje, v_hoje, v_h_fut, v_h_fut + interval '1 minute', 'Recesso'));
    IF NOT EXISTS (SELECT 1 FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula_hoje AND data_aula = v_hoje
                    AND status = 'cancelado') THEN
      v_falhas := v_falhas || ('C2: aula de hoje não ficou em haver: ' || v_j::text);
    END IF;
    v_j := pg_temp.fr_como(c_admin, format(
      'SELECT to_jsonb(r) FROM public.fn_resumo_frequencia_aluno(%s, %L) r', a_a, pa_a));
    IF (v_j->>'reposicoes_pendentes')::int IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('C2: depois do fechamento, resumo: ' || v_j::text);
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('C2: ' || SQLERRM);
  END;

  -- C3: validações
  v_total := v_total + 1;
  BEGIN
    v_txt := pg_temp.fr_erro(c_a, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L)', v_seg, v_seg, 'X'));
    IF v_txt IS DISTINCT FROM 'Sem permissão.' THEN
      v_falhas := v_falhas || ('C3: não-admin: ' || coalesce(v_txt, 'null'));
    END IF;
    v_txt := pg_temp.fr_erro(c_admin, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L)', v_hoje - 3, v_hoje - 1, 'X'));
    IF v_txt IS DISTINCT FROM 'O fechamento precisa terminar hoje ou depois.' THEN
      v_falhas := v_falhas || ('C3: fim no passado: ' || coalesce(v_txt, 'null'));
    END IF;
    v_txt := pg_temp.fr_erro(c_admin, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L)', v_seg, v_seg, '   '));
    IF v_txt IS DISTINCT FROM 'Informe o motivo.' THEN
      v_falhas := v_falhas || ('C3: motivo vazio: ' || coalesce(v_txt, 'null'));
    END IF;
    v_txt := pg_temp.fr_erro(c_admin, format('SELECT public.criar_fechamento(%L, %L)', v_seg, v_seg));
    IF v_txt IS DISTINCT FROM 'Informe o motivo.' THEN
      v_falhas := v_falhas || ('C3: sem motivo: ' || coalesce(v_txt, 'null'));
    END IF;
    v_txt := pg_temp.fr_erro(c_admin, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L, %L)', v_seg, v_seg, 'X', 'feriado'));
    IF v_txt IS DISTINCT FROM 'Origem inválida.' THEN
      v_falhas := v_falhas || ('C3: origem feriado: ' || coalesce(v_txt, 'null'));
    END IF;
    IF EXISTS (SELECT 1 FROM agenda_fechamentos WHERE motivo = 'X') THEN
      v_falhas := v_falhas || 'C3: alguma chamada recusada gravou fechamento'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('C3: ' || SQLERRM);
  END;

  -- C4: aula de hoje que já começou (2 h atrás) não é desmarcada
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
    VALUES ('[TESTE FECHR] Dança passou', public._dia_semana_pt(v_hoje), v_h_pas, 60, 10, true, v_mod, v_prof)
    RETURNING id INTO v_aula_hoje;
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem)
    VALUES (a_b, v_aula_hoje, v_hoje, 'agendado', 'avulso') RETURNING id INTO v_id;
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_hoje, v_hoje, v_h_pas, v_h_pas + interval '1 minute', 'C4'));
    IF (SELECT status FROM presencas WHERE id = v_id) IS DISTINCT FROM 'agendado'
       OR EXISTS (SELECT 1 FROM agenda_fechamento_presencas WHERE presenca_id = v_id) THEN
      v_falhas := v_falhas || ('C4: aula que já começou foi mexida: ' || v_j::text);
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('C4: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- R: reabrir
  -- R1
  v_total := v_total + 1;
  BEGIN
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L)', v_seg, v_seg, 'Recesso'));
    v_f := (v_j->>'id')::bigint;
    DELETE FROM notificacoes_pendentes WHERE professor_id = v_prof;
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 1 OR (v_j->>'removidas')::int IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('R1: resposta diferente do esperado: ' || v_j::text);
    END IF;
    SELECT * INTO v_pr FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg;
    IF v_pr.status IS DISTINCT FROM 'agendado' OR v_pr.cancelado_em IS NOT NULL OR v_pr.cancelado_motivo IS NOT NULL THEN
      v_falhas := v_falhas || ('R1: linha da B diferente do esperado: ' || coalesce(row_to_json(v_pr)::text, 'nenhuma'));
    END IF;
    IF EXISTS (SELECT 1 FROM presencas WHERE aluno_id = a_a) THEN
      v_falhas := v_falhas || 'R1: linha criada para a A não foi apagada'::text;
    END IF;
    IF EXISTS (SELECT 1 FROM agenda_fechamentos WHERE id = v_f)
       OR EXISTS (SELECT 1 FROM agenda_fechamento_presencas WHERE fechamento_id = v_f) THEN
      v_falhas := v_falhas || 'R1: fechamento ou ligações continuam'::text;
    END IF;
    IF EXISTS (SELECT 1 FROM notificacoes_pendentes WHERE professor_id = v_prof) THEN
      v_falhas := v_falhas || 'R1: reabrir notificou por linha'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('R1: ' || SQLERRM);
  END;

  -- R2: cancelamento usado numa reposição continua cancelado
  v_total := v_total + 1;
  BEGIN
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L)', v_seg, v_seg, 'Recesso'));
    v_f := (v_j->>'id')::bigint;
    SELECT id INTO v_id FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg;
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem, reposicao_de_id)
    VALUES (a_b, v_aula_ter, v_seg + 1, 'agendado', 'avulso', v_id);
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (SELECT status FROM presencas WHERE id = v_id) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || 'R2: cancelamento usado em reposição foi remarcado'::text;
    END IF;
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 0 OR (v_j->>'removidas')::int IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('R2: resposta diferente do esperado: ' || v_j::text);
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('R2: ' || SQLERRM);
  END;

  -- R3: outro fechamento ainda cobre a aula
  v_total := v_total + 1;
  BEGIN
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L)', v_seg, v_seg, 'R3 dia'));
    v_f := (v_j->>'id')::bigint;
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)', v_seg, v_seg, '18:00', '19:00', 'R3 faixa'));
    v_f2 := (v_j->>'id')::bigint;
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 0 OR (v_j->>'removidas')::int IS DISTINCT FROM 0 THEN
      v_falhas := v_falhas || ('R3: primeiro reabrir: ' || v_j::text);
    END IF;
    IF (SELECT status FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg) IS DISTINCT FROM 'cancelado'
       OR (SELECT status FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || 'R3: aula ainda coberta pelo segundo fechamento voltou'::text;
    END IF;
    IF (SELECT count(*) FROM agenda_fechamento_presencas WHERE fechamento_id = v_f2) <> 2 THEN
      v_falhas := v_falhas || 'R3: ligações não passaram para o segundo fechamento'::text;
    END IF;
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f2));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 1 OR (v_j->>'removidas')::int IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('R3: segundo reabrir: ' || v_j::text);
    END IF;
    IF EXISTS (SELECT 1 FROM presencas WHERE aluno_id = a_a)
       OR (SELECT status FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg) IS DISTINCT FROM 'agendado' THEN
      v_falhas := v_falhas || 'R3: depois do segundo reabrir, A e B não voltaram'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('R3: ' || SQLERRM);
  END;

  -- R4: fechamento que já passou, não-admin, inexistente
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo, aplicado_em)
    VALUES (v_hoje - 3, v_hoje - 2, 'R4 [TESTE FECHR]', now()) RETURNING id INTO v_f;
    v_txt := pg_temp.fr_erro(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF v_txt IS DISTINCT FROM 'Este fechamento já passou.' THEN
      v_falhas := v_falhas || ('R4: já passou: ' || coalesce(v_txt, 'null'));
    END IF;
    v_txt := pg_temp.fr_erro(c_a, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF v_txt IS DISTINCT FROM 'Sem permissão.' THEN
      v_falhas := v_falhas || ('R4: não-admin: ' || coalesce(v_txt, 'null'));
    END IF;
    v_txt := pg_temp.fr_erro(c_admin, 'SELECT public.reabrir_fechamento(-1)');
    IF v_txt IS DISTINCT FROM 'Fechamento não encontrado.' THEN
      v_falhas := v_falhas || ('R4: inexistente: ' || coalesce(v_txt, 'null'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM agenda_fechamentos WHERE id = v_f) THEN
      v_falhas := v_falhas || 'R4: fechamento passado foi apagado'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('R4: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- A: aplicar pendentes
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo, origem)
    VALUES (v_seg, v_seg, 'A1 Feriado [TESTE FECHR]', 'feriado') RETURNING id INTO v_f;
    v_j := pg_temp.fr_como(c_admin, 'SELECT public.aplicar_fechamentos_pendentes()');
    IF jsonb_array_length(v_j) <> 1 OR (v_j->0->>'id')::bigint IS DISTINCT FROM v_f
       OR (v_j->0->>'data_inicio')::date IS DISTINCT FROM v_seg
       OR v_j->0->>'motivo' IS DISTINCT FROM 'A1 Feriado [TESTE FECHR]'
       OR (v_j->0->'previa'->>'desmarcacoes')::int IS DISTINCT FROM 2
       OR (v_j->0->'previa'->>'alunas')::int IS DISTINCT FROM 2 THEN
      v_falhas := v_falhas || ('A1: prévia diferente do esperado: ' || v_j::text);
    END IF;
    IF (SELECT aplicado_em FROM agenda_fechamentos WHERE id = v_f) IS NOT NULL
       OR EXISTS (SELECT 1 FROM presencas WHERE aluno_id = a_a)
       OR (SELECT status FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg) <> 'agendado' THEN
      v_falhas := v_falhas || 'A1: a prévia gravou algo'::text;
    END IF;
    v_txt := pg_temp.fr_erro(c_a, 'SELECT public.aplicar_fechamentos_pendentes(false)');
    IF v_txt IS DISTINCT FROM 'Sem permissão.' THEN
      v_falhas := v_falhas || ('A1: não-admin: ' || coalesce(v_txt, 'null'));
    END IF;
    -- como postgres, sem login (é assim que roda em produção)
    PERFORM set_config('request.jwt.claims', '', true);
    v_j := public.aplicar_fechamentos_pendentes(false);
    IF jsonb_array_length(v_j) <> 1 OR (v_j->0->>'id')::bigint IS DISTINCT FROM v_f
       OR (v_j->0->'resultado'->>'canceladas')::int IS DISTINCT FROM 1
       OR (v_j->0->'resultado'->>'criadas')::int IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('A1: aplicar diferente do esperado: ' || v_j::text);
    END IF;
    IF (SELECT aplicado_em FROM agenda_fechamentos WHERE id = v_f) IS NULL
       OR (SELECT status FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg) IS DISTINCT FROM 'cancelado'
       OR (SELECT status FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg) IS DISTINCT FROM 'cancelado'
       OR (SELECT count(*) FROM agenda_fechamento_presencas WHERE fechamento_id = v_f) <> 2 THEN
      v_falhas := v_falhas || 'A1: aplicar não desmarcou / não gravou aplicado_em'::text;
    END IF;
    IF (SELECT count(*) FROM notificacoes_pendentes WHERE professor_id = v_prof AND tipo = 'agenda_fechada') <> 1 THEN
      v_falhas := v_falhas || 'A1: professor sem 1 aviso agenda_fechada'::text;
    END IF;
    IF current_setting('iluminus.fechamento', true) = 'on' THEN
      v_falhas := v_falhas || 'A1: iluminus.fechamento ficou on depois de aplicar'::text;
    END IF;
    v_j := pg_temp.fr_como(c_admin, 'SELECT public.aplicar_fechamentos_pendentes(false)');
    IF v_j IS DISTINCT FROM '[]'::jsonb THEN
      v_falhas := v_falhas || ('A1: segunda chamada: ' || coalesce(v_j::text, 'null'));
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('A1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- M: aviso da aluna
  v_total := v_total + 1;
  BEGIN
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L)', v_seg, v_seg, 'Recesso'));
    v_f := (v_j->>'id')::bigint;
    v_j := pg_temp.fr_como(c_a, 'SELECT public.listar_avisos_fechamento_aluno()');
    IF jsonb_array_length(v_j) <> 1
       OR (v_j->0->>'fechamento_id')::bigint IS DISTINCT FROM v_f
       OR v_j->0->>'motivo' IS DISTINCT FROM 'Recesso'
       OR (v_j->0->>'data_inicio')::date IS DISTINCT FROM v_seg
       OR (v_j->0->>'data_fim')::date IS DISTINCT FROM v_seg
       OR v_j->0->'hora_inicio' IS DISTINCT FROM 'null'::jsonb
       OR jsonb_array_length(v_j->0->'aulas') <> 1
       OR (v_j->0->'aulas'->0->>'data_aula')::date IS DISTINCT FROM v_seg
       OR v_j->0->'aulas'->0->>'horario' IS DISTINCT FROM '18:00'
       OR v_j->0->'aulas'->0->>'atividade' IS DISTINCT FROM '[TESTE FECHR] Dança 18h' THEN
      v_falhas := v_falhas || ('M1: aviso da A diferente do esperado: ' || coalesce(v_j::text, 'null'));
    END IF;
    v_j := pg_temp.fr_como(c_c, 'SELECT public.listar_avisos_fechamento_aluno()');
    IF v_j IS DISTINCT FROM '[]'::jsonb THEN
      v_falhas := v_falhas || ('M1: aluna pausada recebeu aviso: ' || coalesce(v_j::text, 'null'));
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('M1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- L: lista do admin
  v_total := v_total + 1;
  BEGIN
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, NULL, NULL, %L)', v_seg, v_seg, 'Recesso'));
    v_f := (v_j->>'id')::bigint;
    -- não aplicado na semana seguinte: só a A (fixa) seria desmarcada
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo, origem)
    VALUES (v_seg + 7, v_seg + 7, 'L1 Feriado [TESTE FECHR]', 'feriado') RETURNING id INTO v_f2;
    v_j := pg_temp.fr_como(c_admin, format('SELECT public.listar_fechamentos(%L)', v_hoje));
    v_e := v_j->0;
    IF jsonb_array_length(v_j) <> 2 OR (v_e->>'id')::bigint IS DISTINCT FROM v_f
       OR (v_e->>'desmarcacoes')::int IS DISTINCT FROM 2 OR (v_e->>'alunas')::int IS DISTINCT FROM 2
       OR v_e->>'motivo' IS DISTINCT FROM 'Recesso' OR v_e->>'origem' IS DISTINCT FROM 'manual'
       OR v_e->'aplicado_em' = 'null'::jsonb OR v_e->'hora_inicio' IS DISTINCT FROM 'null'::jsonb
       OR jsonb_array_length(coalesce(v_e->'leads', '[]')) <> 1
       OR (v_e->'leads'->0->>'lead_id')::bigint IS DISTINCT FROM v_lead THEN
      v_falhas := v_falhas || ('L1: fechamento aplicado diferente do esperado: ' || coalesce(v_j::text, 'null'));
    END IF;
    v_e := v_j->1;
    IF (v_e->>'id')::bigint IS DISTINCT FROM v_f2
       OR (v_e->>'desmarcacoes')::int IS DISTINCT FROM 1 OR (v_e->>'alunas')::int IS DISTINCT FROM 1
       OR v_e->'aplicado_em' IS DISTINCT FROM 'null'::jsonb THEN
      v_falhas := v_falhas || ('L1: fechamento não aplicado diferente do esperado: ' || coalesce(v_e::text, 'null'));
    END IF;
    v_txt := pg_temp.fr_erro(c_a, format('SELECT public.listar_fechamentos(%L)', v_hoje));
    IF v_txt IS DISTINCT FROM 'Sem permissão.' THEN
      v_falhas := v_falhas || ('L1: não-admin: ' || coalesce(v_txt, 'null'));
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('L1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- resultado
  RESET ROLE;
  RAISE EXCEPTION 'RESULTADO FECHAMENTO-RPCS: %',
    CASE WHEN cardinality(v_falhas) = 0 THEN 'PASSOU (' || v_total || '/' || v_total || ')'
         ELSE 'FALHOU (' || cardinality(v_falhas) || ' falha(s) em ' || v_total || ' casos): ' || array_to_string(v_falhas, ' | ') END;
END
$test$;
