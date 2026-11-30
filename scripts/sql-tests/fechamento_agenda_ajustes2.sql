-- Teste dos ajustes 2 do fechamento da agenda (migration 20261201120000,
-- sobre 20261127120000, 20261127121000 e 20261130120000).
--
-- O que garante:
--   A1: aplicar_fechamento (admin) aplica um fechamento pendente: desmarca,
--       devolve as contagens, grava aplicado_em e avisa o professor uma vez;
--       recusa não-admin ('Sem permissão.'), fechamento que já passou
--       ('Este fechamento já passou.') e inexistente ('Fechamento não
--       encontrado.'); SECURITY DEFINER, search_path vazio, só authenticated.
--   A2: segunda chamada no mesmo fechamento devolve zeros, sem novo aviso.
--   N1: o aviso agenda_fechada conta só as aulas desmarcadas nesta
--       aplicação: a linha religada (ligação manual) a um pendente não entra;
--       se nada foi desmarcado, nenhum aviso.
--   Q1: reabrir não remarca aluna inativa: a linha fica cancelada e vem em
--       nao_remarcadas com nome, data, horário, atividade e 'Aluna inativa'
--       (prioridade sobre o plano terminado).
--   Q2: limite 1 na área e duas avulsas canceladas na mesma semana pelo mesmo
--       fechamento: volta a de data mais cedo; a outra fica em
--       nao_remarcadas com 'Sem cota na semana'.
--   Q3: a linha do fixo (criada pelo fechamento) é apagada mesmo com a cota
--       da semana já cheia por outra avulsa; nao_remarcadas vazio.
--   Q4: plano pausado no dia -> 'Plano pausado nesse dia' (também para a
--       linha do fixo, que é apagada mesmo assim); avulsa com data_fim do
--       plano 5 dias antes do dia -> 'Plano não está ativo nesse dia'
--       (prioridade sobre a pausa), continua cancelada.
--   Q5: fixo já gerado pelo job (agendado, origem 'fixo', ligado como
--       'agendado') não passa pela cota e é avaliado antes das avulsas:
--       limite 1, fixo na terça e avulsa na segunda -> o fixo volta a
--       agendado e a avulsa vem 'Sem cota na semana'.
--   Q6: linha do fixo criada pelo fechamento, aluna com o plano pausado ao
--       reabrir -> linha apagada (o fixo é decidido pelas regras do dia) e
--       listada 'Plano pausado nesse dia'; removidas 0.
--   Q7: o mesmo com a aluna inativa -> apagada, listada 'Aluna inativa'.
--   Q8: fixo gerado pelo job com o plano terminado 1 dia antes (fixo não tem
--       a folga de 5 dias) -> apagado, listado 'Plano não está ativo nesse
--       dia'.
--   Q9: folga de 5 dias do app nas avulsas: data_fim 3 dias antes -> volta;
--       data_fim 5 dias antes -> 'Plano não está ativo nesse dia'.
--   L1: listar_fechamentos traz 'aulas' (aulas distintas): pendente que
--       cobre uma turma com 2 alunas -> aulas 1, desmarcacoes 2, alunas 2;
--       depois de aplicado (contagem pelas ligações), os mesmos números.
--
-- Dados [TESTE FECH2], e-mails teste-fech2-*@iluminus.test; SEMPRE termina
-- em RAISE EXCEPTION, então tudo é desfeito. Cada caso roda num sub-bloco que
-- termina com o erro proposital SQLSTATE 'TR001' (desfaz só aquele caso);
-- qualquer outro erro vira falha do caso.
--
-- Resultado: "RESULTADO FECHAMENTO-AJUSTES2: PASSOU (n/n)" ou
--            "RESULTADO FECHAMENTO-AJUSTES2: FALHOU (k falha(s) em n casos): ...".
--
-- Como rodar (staging, a partir da raiz do repo): concatene
-- scripts/sql-tests/_fixtures.sql e este arquivo num arquivo FORA do repo e
-- rode o resultado (ver scripts/sql-tests/README.md):
--   cat scripts/sql-tests/_fixtures.sql scripts/sql-tests/fechamento_agenda_ajustes2.sql > /tmp/t.sql
--   supabase db query --linked --project-ref mytmreoqysbxisszludl \
--     --output-format text -f /tmp/t.sql
-- Para testar a migration antes de aplicá-la, ponha-a antes das fixtures,
-- tudo entre BEGIN; e ROLLBACK;. O RAISE final desfaz tudo.
--
-- Pré-requisitos: um aluno com role 'admin' e auth_id (a conta E2E de
-- staging). Qualquer hora do dia. Datas: v_seg é a segunda da semana que vem
-- (entre hoje+1 e hoje+7); turmas de 30 min às 05:17 de segunda, terça e
-- quarta; os fechamentos do teste usam a faixa 05:17-05:18. A checagem de
-- dados recusa rodar se outra turma ocorrer nesse minuto nesses dias ou se
-- algum fechamento real cobrir esses dias. As asserções olham só as linhas e
-- o professor do teste.

-- Roda p_sql (devolve um jsonb) como authenticated com o login p_claims.
CREATE FUNCTION pg_temp.f2_como(p_claims text, p_sql text)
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
CREATE FUNCTION pg_temp.f2_erro(p_claims text, p_sql text)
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
  v_hoje  date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  v_seg   date := date_trunc('week', ((now() AT TIME ZONE 'America/Sao_Paulo')::date + 7)::timestamp)::date;
  u_a uuid := gen_random_uuid();
  u_p uuid := gen_random_uuid();
  v_admin uuid;
  c_admin text; c_a text;
  v_prof uuid; v_mod uuid; v_plano int; v_plano1 int;
  a_a bigint; a_b bigint; a_c bigint; a_d bigint;
  pa_a uuid; pa_b uuid;
  v_aula bigint; v_aula_ter bigint; v_aula_qua bigint;
  v_f bigint; v_f2 bigint;
  v_falhas text[] := '{}';
  v_total int := 0;
  v_j jsonb; v_e jsonb;
  v_n int; v_txt text;
  v_id_a bigint; v_id_b bigint; v_id_c bigint;
BEGIN
  SELECT auth_id INTO v_admin FROM alunos WHERE role = 'admin' AND auth_id IS NOT NULL ORDER BY id LIMIT 1;
  IF v_admin IS NULL THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-AJUSTES2: SEM DADOS (precisa de 1 admin com auth_id)';
  END IF;
  IF EXISTS (SELECT 1 FROM agenda_fechamentos WHERE data_inicio <= v_seg + 2 AND data_fim >= v_seg) THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-AJUSTES2: SEM DADOS (há fechamento real entre % e %)', v_seg, v_seg + 2;
  END IF;
  IF EXISTS (SELECT 1 FROM agenda a
              CROSS JOIN generate_series(v_seg::timestamp, (v_seg + 2)::timestamp, interval '1 day') g(d)
              WHERE public._aula_ocorre_base(a.id, g.d::date)
                AND a.horario < '05:18'
                AND a.horario::interval + make_interval(mins => coalesce(a.duracao_minutos, 60)) > '05:17'::interval) THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-AJUSTES2: SEM DADOS (há turma real às 05:17 entre % e %)', v_seg, v_seg + 2;
  END IF;

  c_admin := json_build_object('sub', v_admin, 'role', 'authenticated')::text;
  c_a := json_build_object('sub', u_a, 'role', 'authenticated')::text;

  ---------------------------------------------------------------- dados
  INSERT INTO auth.users (instance_id, id, email, aud, role, created_at, updated_at) VALUES
    ('00000000-0000-0000-0000-000000000000', u_a, 'teste-fech2-a@iluminus.test', 'authenticated', 'authenticated', now(), now()),
    ('00000000-0000-0000-0000-000000000000', u_p, 'teste-fech2-p@iluminus.test', 'authenticated', 'authenticated', now(), now());

  INSERT INTO professores (nome, email, auth_id) VALUES ('Zuleica [TESTE FECH2]', 'teste-fech2-p@iluminus.test', u_p)
  RETURNING id INTO v_prof;

  INSERT INTO modalidades (nome, area, capacidade_padrao, professor_id)
  VALUES ('[TESTE FECH2] Dança', 'Dança', 10, v_prof) RETURNING id INTO v_mod;

  INSERT INTO planos (nome, preco, duracao_meses, frequencia_semanal, regras_acesso)
  VALUES ('[TESTE FECH2] Mensal', 100, 1, 3, '[{"modalidade":"Dança","limite":3}]') RETURNING id INTO v_plano;
  INSERT INTO planos (nome, preco, duracao_meses, frequencia_semanal, regras_acesso)
  VALUES ('[TESTE FECH2] 1x', 100, 1, 1, '[{"modalidade":"Dança","limite":1}]') RETURNING id INTO v_plano1;

  SELECT t.aluno_id, t.plano_aluno_id INTO a_a, pa_a
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECH2] Aluna A', 'teste-fech2-a@iluminus.test', v_plano,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod], p_auth_id => u_a) t;
  SELECT t.aluno_id, t.plano_aluno_id INTO a_b, pa_b
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECH2] Aluna B', 'teste-fech2-b@iluminus.test', v_plano,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod]) t;
  -- C e D: limite 1 aula de Dança por semana.
  SELECT t.aluno_id INTO a_c
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECH2] Aluna C', 'teste-fech2-c@iluminus.test', v_plano1,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod]) t;
  SELECT t.aluno_id INTO a_d
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECH2] Aluna D', 'teste-fech2-d@iluminus.test', v_plano1,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod]) t;

  -- Turmas de 30 min às 05:17: segunda, terça e quarta.
  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECH2] Dança segunda', 'segunda-feira', '05:17', 30, 10, true, v_mod, v_prof) RETURNING id INTO v_aula;
  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECH2] Dança terça', 'terça-feira', '05:17', 30, 10, true, v_mod, v_prof) RETURNING id INTO v_aula_ter;
  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECH2] Dança quarta', 'quarta-feira', '05:17', 30, 10, true, v_mod, v_prof) RETURNING id INTO v_aula_qua;

  ---------------------------------------------------------------- A: aplicar pela tela
  -- A1
  v_total := v_total + 1;
  BEGIN
    IF to_regprocedure('public.aplicar_fechamento(bigint)') IS NULL THEN
      v_falhas := v_falhas || 'A1: não existe public.aplicar_fechamento(bigint)'::text;
    ELSIF NOT (SELECT p.prosecdef AND 'search_path=""' = ANY (coalesce(p.proconfig, '{}'))
                 FROM pg_proc p WHERE p.oid = 'public.aplicar_fechamento(bigint)'::regprocedure)
       OR has_function_privilege('anon', 'public.aplicar_fechamento(bigint)', 'EXECUTE')
       OR has_function_privilege('service_role', 'public.aplicar_fechamento(bigint)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.aplicar_fechamento(bigint)', 'EXECUTE') THEN
      v_falhas := v_falhas || 'A1: aplicar_fechamento sem SECURITY DEFINER/search_path vazio ou com grant errado'::text;
    END IF;

    INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula);
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_b, v_aula, v_seg, 'agendado', 'avulso');
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '05:17', '05:18', 'A1 [TESTE FECH2]') RETURNING id INTO v_f;

    v_txt := pg_temp.f2_erro(c_a, format('SELECT public.aplicar_fechamento(%s)', v_f));
    IF v_txt IS DISTINCT FROM 'Sem permissão.' THEN
      v_falhas := v_falhas || ('A1: não-admin: ' || coalesce(v_txt, 'null'));
    END IF;
    v_txt := pg_temp.f2_erro(c_admin, 'SELECT public.aplicar_fechamento(-1)');
    IF v_txt IS DISTINCT FROM 'Fechamento não encontrado.' THEN
      v_falhas := v_falhas || ('A1: inexistente: ' || coalesce(v_txt, 'null'));
    END IF;
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo)
    VALUES (v_hoje - 3, v_hoje - 2, 'A1 passado [TESTE FECH2]') RETURNING id INTO v_f2;
    v_txt := pg_temp.f2_erro(c_admin, format('SELECT public.aplicar_fechamento(%s)', v_f2));
    IF v_txt IS DISTINCT FROM 'Este fechamento já passou.' THEN
      v_falhas := v_falhas || ('A1: já passou: ' || coalesce(v_txt, 'null'));
    END IF;
    IF (SELECT aplicado_em FROM agenda_fechamentos WHERE id = v_f2) IS NOT NULL THEN
      v_falhas := v_falhas || 'A1: fechamento passado foi aplicado'::text;
    END IF;

    v_j := pg_temp.f2_como(c_admin, format('SELECT public.aplicar_fechamento(%s)', v_f));
    IF (v_j->>'canceladas')::int IS DISTINCT FROM 1 OR (v_j->>'criadas')::int IS DISTINCT FROM 1
       OR (v_j->>'professores')::int IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('A1: resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
    END IF;
    IF (SELECT aplicado_em FROM agenda_fechamentos WHERE id = v_f) IS NULL THEN
      v_falhas := v_falhas || 'A1: aplicado_em não foi preenchido'::text;
    END IF;
    IF (SELECT status FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg) IS DISTINCT FROM 'cancelado'
       OR (SELECT status FROM presencas WHERE aluno_id = a_b AND aula_id = v_aula AND data_aula = v_seg) IS DISTINCT FROM 'cancelado'
       OR (SELECT count(*) FROM agenda_fechamento_presencas WHERE fechamento_id = v_f) <> 2 THEN
      v_falhas := v_falhas || 'A1: aplicar não desmarcou A e B / não ligou ao fechamento'::text;
    END IF;
    IF (SELECT count(*) FROM notificacoes_pendentes WHERE professor_id = v_prof) <> 1
       OR (SELECT count(*) FROM notificacoes_pendentes
            WHERE professor_id = v_prof AND tipo = 'agenda_fechada' AND (payload->>'aulas')::int = 1) <> 1 THEN
      v_falhas := v_falhas || ('A1: notificações do professor: '
        || coalesce((SELECT jsonb_agg(jsonb_build_object('tipo', tipo, 'payload', payload))::text
                       FROM notificacoes_pendentes WHERE professor_id = v_prof), 'nenhuma'));
    END IF;
    IF current_setting('iluminus.fechamento', true) = 'on' THEN
      v_falhas := v_falhas || 'A1: iluminus.fechamento ficou on depois de aplicar'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('A1: ' || SQLERRM);
  END;

  -- A2: segunda chamada
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula);
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_b, v_aula, v_seg, 'agendado', 'avulso');
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '05:17', '05:18', 'A2 [TESTE FECH2]') RETURNING id INTO v_f;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.aplicar_fechamento(%s)', v_f));
    IF (v_j->>'canceladas')::int IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('A2: primeira chamada: ' || coalesce(v_j::text, 'null'));
    END IF;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.aplicar_fechamento(%s)', v_f));
    IF v_j IS DISTINCT FROM '{"canceladas": 0, "criadas": 0, "professores": 0}'::jsonb THEN
      v_falhas := v_falhas || ('A2: segunda chamada: ' || coalesce(v_j::text, 'null'));
    END IF;
    IF (SELECT count(*) FROM notificacoes_pendentes WHERE professor_id = v_prof) <> 1 THEN
      v_falhas := v_falhas || 'A2: segunda chamada gerou outro aviso'::text;
    END IF;
    IF (SELECT count(*) FROM agenda_fechamento_presencas WHERE fechamento_id = v_f) <> 2 THEN
      v_falhas := v_falhas || 'A2: ligações mudaram na segunda chamada'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('A2: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- N: aviso ao professor
  v_total := v_total + 1;
  BEGIN
    -- N1a: pendente segunda+terça; a linha de segunda (A) já está cancelada e
    -- ligada a ele (como o reabrir religa); a de terça (B) é desmarcada agora.
    BEGIN
      INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_b, v_aula_ter, v_seg + 1, 'agendado', 'avulso');
      INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem, cancelado_em, cancelado_motivo)
      VALUES (a_a, v_aula, v_seg, 'cancelado', 'avulso', now(), 'Agenda fechada: outro')
      RETURNING id INTO v_id_a;
      INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
      VALUES (v_seg, v_seg + 1, '05:17', '05:18', 'N1 [TESTE FECH2]') RETURNING id INTO v_f;
      INSERT INTO agenda_fechamento_presencas (fechamento_id, presenca_id, status_anterior) VALUES (v_f, v_id_a, 'agendado');
      v_j := pg_temp.f2_como(c_admin, format('SELECT public.aplicar_fechamento(%s)', v_f));
      IF (v_j->>'canceladas')::int IS DISTINCT FROM 1 OR (v_j->>'criadas')::int IS DISTINCT FROM 0
         OR (v_j->>'professores')::int IS DISTINCT FROM 1 THEN
        v_falhas := v_falhas || ('N1: resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
      END IF;
      IF (SELECT count(*) FROM notificacoes_pendentes WHERE professor_id = v_prof) <> 1
         OR (SELECT count(*) FROM notificacoes_pendentes
              WHERE professor_id = v_prof AND tipo = 'agenda_fechada' AND (payload->>'aulas')::int = 1
                AND aula_id = v_aula_ter) <> 1 THEN
        v_falhas := v_falhas || ('N1: aviso contou a linha religada: '
          || coalesce((SELECT jsonb_agg(jsonb_build_object('tipo', tipo, 'aula_id', aula_id, 'payload', payload))::text
                         FROM notificacoes_pendentes WHERE professor_id = v_prof), 'nenhuma'));
      END IF;
      RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
    EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
    END;
    -- N1b: pendente só com a linha religada: nada desmarcado, nenhum aviso.
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem, cancelado_em, cancelado_motivo)
    VALUES (a_a, v_aula, v_seg, 'cancelado', 'avulso', now(), 'Agenda fechada: outro')
    RETURNING id INTO v_id_a;
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '05:17', '05:18', 'N1b [TESTE FECH2]') RETURNING id INTO v_f;
    INSERT INTO agenda_fechamento_presencas (fechamento_id, presenca_id, status_anterior) VALUES (v_f, v_id_a, 'agendado');
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.aplicar_fechamento(%s)', v_f));
    IF v_j IS DISTINCT FROM '{"canceladas": 0, "criadas": 0, "professores": 0}'::jsonb THEN
      v_falhas := v_falhas || ('N1: sem desmarcação, resposta: ' || coalesce(v_j::text, 'null'));
    END IF;
    IF EXISTS (SELECT 1 FROM notificacoes_pendentes WHERE professor_id = v_prof) THEN
      v_falhas := v_falhas || 'N1: sem desmarcação, o professor recebeu aviso'::text;
    END IF;
    IF (SELECT aplicado_em FROM agenda_fechamentos WHERE id = v_f) IS NULL THEN
      v_falhas := v_falhas || 'N1: sem desmarcação, aplicado_em não foi preenchido'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('N1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- Q: reabrir criterioso
  -- Q1: aluna inativa (com o plano também terminado: inativa vem primeiro)
  v_total := v_total + 1;
  BEGIN
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_b, v_aula, v_seg, 'agendado', 'avulso')
    RETURNING id INTO v_id_b;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_seg, v_seg, '05:17', '05:18', 'Q1'));
    v_f := (v_j->>'id')::bigint;
    UPDATE alunos SET ativo = false WHERE id = a_b;
    UPDATE planos_aluno SET data_fim = v_seg - 1 WHERE id = pa_b;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 0 OR (v_j->>'removidas')::int IS DISTINCT FROM 0
       OR jsonb_typeof(v_j->'nao_remarcadas') IS DISTINCT FROM 'array'
       OR jsonb_array_length(v_j->'nao_remarcadas') <> 1 THEN
      v_falhas := v_falhas || ('Q1: resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
    ELSE
      v_e := v_j->'nao_remarcadas'->0;
      IF (v_e->>'aluno_id')::bigint IS DISTINCT FROM a_b
         OR v_e->>'nome' IS DISTINCT FROM '[TESTE FECH2] Aluna B'
         OR (v_e->>'data_aula')::date IS DISTINCT FROM v_seg
         OR v_e->>'horario' IS DISTINCT FROM '05:17'
         OR v_e->>'atividade' IS DISTINCT FROM '[TESTE FECH2] Dança segunda'
         OR v_e->>'motivo' IS DISTINCT FROM 'Aluna inativa' THEN
        v_falhas := v_falhas || ('Q1: item diferente do esperado: ' || v_e::text);
      END IF;
    END IF;
    IF (SELECT status FROM presencas WHERE id = v_id_b) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || 'Q1: aula da aluna inativa voltou a agendado'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('Q1: ' || SQLERRM);
  END;

  -- Q2: limite 1, duas avulsas na mesma semana
  v_total := v_total + 1;
  BEGIN
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_c, v_aula_ter, v_seg + 1, 'agendado', 'avulso')
    RETURNING id INTO v_id_b;
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_c, v_aula, v_seg, 'agendado', 'avulso')
    RETURNING id INTO v_id_a;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_seg, v_seg + 1, '05:17', '05:18', 'Q2'));
    v_f := (v_j->>'id')::bigint;
    IF (v_j->>'canceladas')::int IS DISTINCT FROM 2 THEN
      v_falhas := v_falhas || ('Q2: fechamento não cancelou as duas: ' || v_j::text);
    END IF;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 1 OR (v_j->>'removidas')::int IS DISTINCT FROM 0
       OR jsonb_typeof(v_j->'nao_remarcadas') IS DISTINCT FROM 'array'
       OR jsonb_array_length(v_j->'nao_remarcadas') <> 1 THEN
      v_falhas := v_falhas || ('Q2: resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
    ELSE
      v_e := v_j->'nao_remarcadas'->0;
      IF (v_e->>'aluno_id')::bigint IS DISTINCT FROM a_c
         OR v_e->>'nome' IS DISTINCT FROM '[TESTE FECH2] Aluna C'
         OR (v_e->>'data_aula')::date IS DISTINCT FROM v_seg + 1
         OR v_e->>'horario' IS DISTINCT FROM '05:17'
         OR v_e->>'atividade' IS DISTINCT FROM '[TESTE FECH2] Dança terça'
         OR v_e->>'motivo' IS DISTINCT FROM 'Sem cota na semana' THEN
        v_falhas := v_falhas || ('Q2: item diferente do esperado: ' || v_e::text);
      END IF;
    END IF;
    IF (SELECT status FROM presencas WHERE id = v_id_a) IS DISTINCT FROM 'agendado'
       OR (SELECT status FROM presencas WHERE id = v_id_b) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || 'Q2: não voltou só a aula de segunda'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('Q2: ' || SQLERRM);
  END;

  -- Q3: fixo não passa pela cota
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_d, v_aula);
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_d, v_aula_qua, v_seg + 2, 'agendado', 'avulso')
    RETURNING id INTO v_id_c;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_seg, v_seg, '05:17', '05:18', 'Q3'));
    v_f := (v_j->>'id')::bigint;
    SELECT id INTO v_id_a FROM presencas WHERE aluno_id = a_d AND aula_id = v_aula AND data_aula = v_seg;
    IF v_id_a IS NULL OR (v_j->>'criadas')::int IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('Q3: fechamento não criou a linha do fixo: ' || v_j::text);
    END IF;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 0 OR (v_j->>'removidas')::int IS DISTINCT FROM 1
       OR v_j->'nao_remarcadas' IS DISTINCT FROM '[]'::jsonb THEN
      v_falhas := v_falhas || ('Q3: resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
    END IF;
    IF EXISTS (SELECT 1 FROM presencas WHERE aluno_id = a_d AND aula_id = v_aula)
       OR (SELECT status FROM presencas WHERE id = v_id_c) IS DISTINCT FROM 'agendado' THEN
      v_falhas := v_falhas || 'Q3: linha do fixo não foi apagada (ou a avulsa mudou)'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('Q3: ' || SQLERRM);
  END;

  -- Q4: A (fixo) com o plano pausado; B (avulsa) com o plano terminado 5
  -- dias antes do dia (fora da folga do app) e também pausado (terminado vem
  -- primeiro).
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula);
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_b, v_aula, v_seg, 'agendado', 'avulso')
    RETURNING id INTO v_id_b;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_seg, v_seg, '05:17', '05:18', 'Q4'));
    v_f := (v_j->>'id')::bigint;
    SELECT id INTO v_id_a FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg;
    INSERT INTO pausas_plano (aluno_id, plano_aluno_id, data_inicio, data_prevista_volta, motivo) VALUES
      (a_a, pa_a, v_hoje + 1, v_seg + 30, '[TESTE FECH2] Pausa'),
      (a_b, pa_b, v_hoje + 1, v_seg + 30, '[TESTE FECH2] Pausa');
    UPDATE planos_aluno SET pausado_desde = v_hoje + 1 WHERE id IN (pa_a, pa_b);
    UPDATE planos_aluno SET data_fim = v_seg - 5 WHERE id = pa_b;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 0 OR (v_j->>'removidas')::int IS DISTINCT FROM 0
       OR jsonb_typeof(v_j->'nao_remarcadas') IS DISTINCT FROM 'array'
       OR jsonb_array_length(v_j->'nao_remarcadas') <> 2 THEN
      v_falhas := v_falhas || ('Q4: resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
    ELSE
      -- mesma data e horário: ordem por nome (A, B)
      v_e := v_j->'nao_remarcadas'->0;
      IF (v_e->>'aluno_id')::bigint IS DISTINCT FROM a_a OR v_e->>'motivo' IS DISTINCT FROM 'Plano pausado nesse dia' THEN
        v_falhas := v_falhas || ('Q4: item da A diferente do esperado: ' || v_e::text);
      END IF;
      v_e := v_j->'nao_remarcadas'->1;
      IF (v_e->>'aluno_id')::bigint IS DISTINCT FROM a_b OR v_e->>'motivo' IS DISTINCT FROM 'Plano não está ativo nesse dia' THEN
        v_falhas := v_falhas || ('Q4: item da B diferente do esperado: ' || v_e::text);
      END IF;
    END IF;
    IF EXISTS (SELECT 1 FROM presencas WHERE id = v_id_a) THEN
      v_falhas := v_falhas || 'Q4: linha do fixo (plano pausado) não foi apagada'::text;
    END IF;
    IF (SELECT status FROM presencas WHERE id = v_id_b) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || 'Q4: avulsa de plano terminado voltou ou foi apagada'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('Q4: ' || SQLERRM);
  END;

  -- Q5: fixo gerado pelo job (agendado, origem 'fixo') x cota da semana
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_c, v_aula_ter);
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_c, v_aula_ter, v_seg + 1, 'agendado', 'fixo')
    RETURNING id INTO v_id_b;
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_c, v_aula, v_seg, 'agendado', 'avulso')
    RETURNING id INTO v_id_a;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_seg, v_seg + 1, '05:17', '05:18', 'Q5'));
    v_f := (v_j->>'id')::bigint;
    IF (v_j->>'canceladas')::int IS DISTINCT FROM 2 OR (v_j->>'criadas')::int IS DISTINCT FROM 0
       OR (SELECT status_anterior FROM agenda_fechamento_presencas
            WHERE fechamento_id = v_f AND presenca_id = v_id_b) IS DISTINCT FROM 'agendado' THEN
      v_falhas := v_falhas || ('Q5: fechamento não cancelou o fixo gerado e a avulsa: ' || v_j::text);
    END IF;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 1 OR (v_j->>'removidas')::int IS DISTINCT FROM 0
       OR jsonb_typeof(v_j->'nao_remarcadas') IS DISTINCT FROM 'array'
       OR jsonb_array_length(v_j->'nao_remarcadas') <> 1 THEN
      v_falhas := v_falhas || ('Q5: resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
    ELSE
      v_e := v_j->'nao_remarcadas'->0;
      IF (v_e->>'aluno_id')::bigint IS DISTINCT FROM a_c
         OR (v_e->>'data_aula')::date IS DISTINCT FROM v_seg
         OR v_e->>'atividade' IS DISTINCT FROM '[TESTE FECH2] Dança segunda'
         OR v_e->>'motivo' IS DISTINCT FROM 'Sem cota na semana' THEN
        v_falhas := v_falhas || ('Q5: item diferente do esperado: ' || v_e::text);
      END IF;
    END IF;
    IF (SELECT status FROM presencas WHERE id = v_id_b) IS DISTINCT FROM 'agendado'
       OR (SELECT status FROM presencas WHERE id = v_id_a) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || 'Q5: não voltou só o fixo gerado'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('Q5: ' || SQLERRM);
  END;

  -- Q6 e Q7: linha do fixo criada pelo fechamento; ao reabrir, plano pausado
  -- (Q6) ou aluna inativa (Q7): a linha é apagada e a aluna listada.
  FOR v_n IN 6..7 LOOP
    v_total := v_total + 1;
    BEGIN
      INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula);
      v_j := pg_temp.f2_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                             v_seg, v_seg, '05:17', '05:18', 'Q' || v_n));
      v_f := (v_j->>'id')::bigint;
      SELECT id INTO v_id_a FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg;
      IF v_id_a IS NULL OR (v_j->>'criadas')::int IS DISTINCT FROM 1 THEN
        v_falhas := v_falhas || ('Q' || v_n || ': fechamento não criou a linha do fixo: ' || v_j::text);
      END IF;
      IF v_n = 6 THEN
        INSERT INTO pausas_plano (aluno_id, plano_aluno_id, data_inicio, data_prevista_volta, motivo)
        VALUES (a_a, pa_a, v_hoje + 1, v_seg + 30, '[TESTE FECH2] Pausa');
        UPDATE planos_aluno SET pausado_desde = v_hoje + 1 WHERE id = pa_a;
        v_txt := 'Plano pausado nesse dia';
      ELSE
        UPDATE alunos SET ativo = false WHERE id = a_a;
        v_txt := 'Aluna inativa';
      END IF;
      v_j := pg_temp.f2_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
      IF (v_j->>'remarcadas')::int IS DISTINCT FROM 0 OR (v_j->>'removidas')::int IS DISTINCT FROM 0
         OR jsonb_typeof(v_j->'nao_remarcadas') IS DISTINCT FROM 'array'
         OR jsonb_array_length(v_j->'nao_remarcadas') <> 1 THEN
        v_falhas := v_falhas || ('Q' || v_n || ': resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
      ELSE
        v_e := v_j->'nao_remarcadas'->0;
        IF (v_e->>'aluno_id')::bigint IS DISTINCT FROM a_a
           OR (v_e->>'data_aula')::date IS DISTINCT FROM v_seg
           OR v_e->>'motivo' IS DISTINCT FROM v_txt THEN
          v_falhas := v_falhas || ('Q' || v_n || ': item diferente do esperado: ' || v_e::text);
        END IF;
      END IF;
      IF EXISTS (SELECT 1 FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg) THEN
        v_falhas := v_falhas || ('Q' || v_n || ': linha do fixo criada pelo fechamento não foi apagada');
      END IF;
      RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
    EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
    WHEN OTHERS THEN v_falhas := v_falhas || ('Q' || v_n || ': ' || SQLERRM);
    END;
  END LOOP;

  -- Q8: fixo gerado pelo job, plano terminado 1 dia antes (fixo: sem folga)
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula);
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_a, v_aula, v_seg, 'agendado', 'fixo')
    RETURNING id INTO v_id_a;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_seg, v_seg, '05:17', '05:18', 'Q8'));
    v_f := (v_j->>'id')::bigint;
    IF (v_j->>'canceladas')::int IS DISTINCT FROM 1 OR (v_j->>'criadas')::int IS DISTINCT FROM 0 THEN
      v_falhas := v_falhas || ('Q8: fechamento não cancelou o fixo gerado: ' || v_j::text);
    END IF;
    UPDATE planos_aluno SET data_fim = v_seg - 1 WHERE id = pa_a;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 0 OR (v_j->>'removidas')::int IS DISTINCT FROM 0
       OR jsonb_typeof(v_j->'nao_remarcadas') IS DISTINCT FROM 'array'
       OR jsonb_array_length(v_j->'nao_remarcadas') <> 1 THEN
      v_falhas := v_falhas || ('Q8: resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
    ELSIF (v_j->'nao_remarcadas'->0->>'aluno_id')::bigint IS DISTINCT FROM a_a
       OR v_j->'nao_remarcadas'->0->>'motivo' IS DISTINCT FROM 'Plano não está ativo nesse dia' THEN
      v_falhas := v_falhas || ('Q8: item diferente do esperado: ' || (v_j->'nao_remarcadas'->0)::text);
    END IF;
    IF EXISTS (SELECT 1 FROM presencas WHERE id = v_id_a) THEN
      v_falhas := v_falhas || 'Q8: linha do fixo gerado não foi apagada'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('Q8: ' || SQLERRM);
  END;

  -- Q9: folga de 5 dias nas avulsas (A: fim 3 dias antes; B: 5 dias antes)
  v_total := v_total + 1;
  BEGIN
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_a, v_aula, v_seg, 'agendado', 'avulso')
    RETURNING id INTO v_id_a;
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_b, v_aula, v_seg, 'agendado', 'avulso')
    RETURNING id INTO v_id_b;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.criar_fechamento(%L, %L, %L, %L, %L)',
                                           v_seg, v_seg, '05:17', '05:18', 'Q9'));
    v_f := (v_j->>'id')::bigint;
    UPDATE planos_aluno SET data_fim = v_seg - 3 WHERE id = pa_a;
    UPDATE planos_aluno SET data_fim = v_seg - 5 WHERE id = pa_b;
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.reabrir_fechamento(%s)', v_f));
    IF (v_j->>'remarcadas')::int IS DISTINCT FROM 1 OR (v_j->>'removidas')::int IS DISTINCT FROM 0
       OR jsonb_typeof(v_j->'nao_remarcadas') IS DISTINCT FROM 'array'
       OR jsonb_array_length(v_j->'nao_remarcadas') <> 1 THEN
      v_falhas := v_falhas || ('Q9: resposta diferente do esperado: ' || coalesce(v_j::text, 'null'));
    ELSIF (v_j->'nao_remarcadas'->0->>'aluno_id')::bigint IS DISTINCT FROM a_b
       OR v_j->'nao_remarcadas'->0->>'motivo' IS DISTINCT FROM 'Plano não está ativo nesse dia' THEN
      v_falhas := v_falhas || ('Q9: item diferente do esperado: ' || (v_j->'nao_remarcadas'->0)::text);
    END IF;
    IF (SELECT status FROM presencas WHERE id = v_id_a) IS DISTINCT FROM 'agendado'
       OR (SELECT status FROM presencas WHERE id = v_id_b) IS DISTINCT FROM 'cancelado' THEN
      v_falhas := v_falhas || 'Q9: folga de 5 dias não aplicada como no app'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('Q9: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- L: lista com aulas
  -- L1: A (fixo) e B (avulsa) na mesma turma; fechamento pendente.
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula);
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_b, v_aula, v_seg, 'agendado', 'avulso');
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '05:17', '05:18', 'L1 [TESTE FECH2]') RETURNING id INTO v_f;

    v_j := pg_temp.f2_como(c_admin, format('SELECT public.listar_fechamentos(%L)', v_seg));
    SELECT e INTO v_e FROM jsonb_array_elements(v_j) e WHERE (e->>'id')::bigint = v_f;
    IF v_e IS NULL OR (v_e->>'aulas')::int IS DISTINCT FROM 1 OR (v_e->>'desmarcacoes')::int IS DISTINCT FROM 2
       OR (v_e->>'alunas')::int IS DISTINCT FROM 2 OR v_e->>'aplicado_em' IS NOT NULL THEN
      v_falhas := v_falhas || ('L1: pendente diferente do esperado: ' || coalesce(v_e::text, 'não listado'));
    END IF;

    PERFORM pg_temp.f2_como(c_admin, format('SELECT public.aplicar_fechamento(%s)', v_f));
    v_j := pg_temp.f2_como(c_admin, format('SELECT public.listar_fechamentos(%L)', v_seg));
    SELECT e INTO v_e FROM jsonb_array_elements(v_j) e WHERE (e->>'id')::bigint = v_f;
    IF v_e IS NULL OR (v_e->>'aulas')::int IS DISTINCT FROM 1 OR (v_e->>'desmarcacoes')::int IS DISTINCT FROM 2
       OR (v_e->>'alunas')::int IS DISTINCT FROM 2 OR v_e->>'aplicado_em' IS NULL THEN
      v_falhas := v_falhas || ('L1: aplicado diferente do esperado: ' || coalesce(v_e::text, 'não listado'));
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('L1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- resultado
  RESET ROLE;
  RAISE EXCEPTION 'RESULTADO FECHAMENTO-AJUSTES2: %',
    CASE WHEN cardinality(v_falhas) = 0 THEN 'PASSOU (' || v_total || '/' || v_total || ')'
         ELSE 'FALHOU (' || cardinality(v_falhas) || ' falha(s) em ' || v_total || ' casos): ' || array_to_string(v_falhas, ' | ') END;
END
$test$;
