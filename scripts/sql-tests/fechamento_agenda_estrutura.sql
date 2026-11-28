-- Teste da estrutura do fechamento da agenda (migration 20261127120000).
--
-- O que garante:
--   S1: tabelas agenda_fechamentos e agenda_fechamento_presencas existem;
--       authenticated não grava em agenda_fechamentos; os CHECKs recusam
--       período invertido, faixa pela metade, faixa invertida e motivo vazio;
--       funções internas só para service_role.
--   F1..F5: _aula_fechada pela regra de "aula afetada" (dia inteiro, borda da
--       faixa de horas, período); _aula_ocorre deixa de valer e
--       _aula_ocorre_base continua valendo.
--   G1..G3: fn_gerar_presencas_fixos — fechamento não aplicado não gera nada;
--       aplicado gera o cancelado (aula em haver) ligado ao fechamento, sem
--       duplicar; aula fora da faixa continua gerando agendado.
--   T1: o gatilho recusa gravar 'agendado' em aula fechada (insert e
--       cancelado -> agendado); 'cancelado' passa.
--   N1: com iluminus.fechamento = 'on', desmarcar/remover não notifica o
--       professor; sem a config, notifica.
--   V1: verificar_disponibilidade_v2 devolve fechada = true e o aviso.
--   L1: listar_aulas_aluno — fechamento de dia inteiro vai em "feriados" e a
--       aula some; faixa de horas não vai em "feriados", mas a aula some.
--
-- Dados [TESTE FECH], e-mails teste-fech-*@iluminus.test; SEMPRE termina em
-- RAISE EXCEPTION, então tudo é desfeito. Cada caso roda num sub-bloco que
-- termina com o erro proposital SQLSTATE 'TR001' (desfaz só aquele caso);
-- qualquer outro erro vira falha do caso.
--
-- Resultado: "RESULTADO FECHAMENTO-ESTRUTURA: PASSOU (n/n)" ou
--            "RESULTADO FECHAMENTO-ESTRUTURA: FALHOU (k falha(s) em n casos): ...".
--
-- Como rodar (staging, a partir da raiz do repo): concatene
-- scripts/sql-tests/_fixtures.sql e este arquivo num arquivo FORA do repo e
-- rode o resultado (ver scripts/sql-tests/README.md):
--   cat scripts/sql-tests/_fixtures.sql scripts/sql-tests/fechamento_agenda_estrutura.sql > /tmp/t.sql
--   supabase db query --linked --project-ref mytmreoqysbxisszludl \
--     --output-format text -f /tmp/t.sql
-- Para testar a migration antes de aplicá-la, ponha a migration antes das
-- fixtures, tudo entre BEGIN; e ROLLBACK;. O RAISE final desfaz tudo.
--
-- Pré-requisito: um aluno com role 'admin' e auth_id (a conta E2E de staging).
--
-- Datas: v_seg é a segunda-feira da semana que vem (entre hoje+1 e hoje+7),
-- dentro da janela de 14 dias do app. As turmas do teste são de segunda:
-- 18:00 (60 min) e 20:00.

DO $test$
DECLARE
  v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  v_seg  date := date_trunc('week', ((now() AT TIME ZONE 'America/Sao_Paulo')::date + 7)::timestamp)::date;
  u_a uuid := gen_random_uuid();
  u_p uuid := gen_random_uuid();
  v_admin uuid;
  c_admin text; c_aluno text;
  v_prof uuid; v_mod uuid; v_plano int;
  a_a bigint;
  v_aula bigint; v_aula2 bigint;
  v_f bigint; v_f2 bigint;
  v_falhas text[] := '{}';
  v_total int := 0;
  v_j jsonb;
  v_n int; v_g int; v_p int; v_id bigint; v_txt text; v_recusado boolean;
  v_pr presencas%ROWTYPE;
BEGIN
  SELECT auth_id INTO v_admin FROM alunos WHERE role = 'admin' AND auth_id IS NOT NULL ORDER BY id LIMIT 1;
  IF v_admin IS NULL THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-ESTRUTURA: SEM DADOS (precisa de 1 admin com auth_id)';
  END IF;
  IF EXISTS (SELECT 1 FROM agenda_fechamentos WHERE data_inicio <= v_seg + 7 AND data_fim >= v_hoje) THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-ESTRUTURA: SEM DADOS (há fechamento real perto das datas do teste)';
  END IF;
  -- G2 conta as aulas em haver geradas pelo job no staging inteiro: nenhuma
  -- outra turma de segunda com fixo pode cair na faixa 18:30-19:00.
  IF EXISTS (SELECT 1 FROM agenda_fixa af JOIN agenda a ON a.id = af.aula_id
              WHERE public._aula_ocorre_base(a.id, v_seg)
                AND a.horario < '19:00'
                AND a.horario::interval + make_interval(mins => coalesce(a.duracao_minutos, 60)) > '18:30'::interval) THEN
    RAISE EXCEPTION 'RESULTADO FECHAMENTO-ESTRUTURA: SEM DADOS (há turma real com fixo na segunda 18:30-19:00)';
  END IF;

  c_admin := json_build_object('sub', v_admin, 'role', 'authenticated')::text;
  c_aluno := json_build_object('sub', u_a, 'role', 'authenticated')::text;

  ---------------------------------------------------------------- dados
  INSERT INTO auth.users (instance_id, id, email, aud, role, created_at, updated_at) VALUES
    ('00000000-0000-0000-0000-000000000000', u_a, 'teste-fech-a@iluminus.test', 'authenticated', 'authenticated', now(), now()),
    ('00000000-0000-0000-0000-000000000000', u_p, 'teste-fech-p@iluminus.test', 'authenticated', 'authenticated', now(), now());

  INSERT INTO professores (nome, email, auth_id) VALUES ('Zuleica [TESTE FECH]', 'teste-fech-p@iluminus.test', u_p)
  RETURNING id INTO v_prof;

  INSERT INTO modalidades (nome, area, capacidade_padrao, professor_id)
  VALUES ('[TESTE FECH] Dança', 'Dança', 10, v_prof) RETURNING id INTO v_mod;

  INSERT INTO planos (nome, preco, duracao_meses, frequencia_semanal, regras_acesso)
  VALUES ('[TESTE FECH] Mensal', 100, 1, 2, '[{"modalidade":"Dança","limite":3}]') RETURNING id INTO v_plano;

  SELECT t.aluno_id INTO a_a
    FROM pg_temp.teste_aluno_com_plano('[TESTE FECH] Aluna A', 'teste-fech-a@iluminus.test', v_plano,
                                       v_hoje - 30, v_hoje + 60, ARRAY[v_mod], p_auth_id => u_a) t;

  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECH] Dança 18h', 'segunda-feira', '18:00', 60, 10, true, v_mod, v_prof) RETURNING id INTO v_aula;
  INSERT INTO agenda (atividade, dia_semana, horario, duracao_minutos, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE FECH] Dança 20h', 'segunda-feira', '20:00', 60, 10, true, v_mod, v_prof) RETURNING id INTO v_aula2;
  INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (a_a, v_aula), (a_a, v_aula2);

  ---------------------------------------------------------------- S: estrutura e permissões
  -- S1
  v_total := v_total + 1;
  BEGIN
    IF to_regclass('public.agenda_fechamentos') IS NULL OR to_regclass('public.agenda_fechamento_presencas') IS NULL THEN
      v_falhas := v_falhas || 'S1: tabelas não existem'::text;
    END IF;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.agenda_fechamentos'::regclass)
       OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.agenda_fechamento_presencas'::regclass) THEN
      v_falhas := v_falhas || 'S1: tabela sem RLS'::text;
    END IF;
    IF has_table_privilege('anon', 'public.agenda_fechamentos', 'SELECT')
       OR NOT has_table_privilege('authenticated', 'public.agenda_fechamentos', 'SELECT')
       OR has_table_privilege('authenticated', 'public.agenda_fechamento_presencas', 'SELECT') THEN
      v_falhas := v_falhas || 'S1: permissões de leitura erradas'::text;
    END IF;
    FOREACH v_txt IN ARRAY ARRAY[
      'public._aula_ocorre_base(bigint,date)',
      'public._fechamento_da_aula(bigint,date,boolean)',
      'public._aula_fechada(bigint,date)',
      'public._fixo_previsto(bigint,bigint,date)'
    ] LOOP
      IF to_regprocedure(v_txt) IS NULL THEN
        v_falhas := v_falhas || ('S1: não existe ' || v_txt);
      ELSIF has_function_privilege('anon', v_txt, 'EXECUTE')
         OR has_function_privilege('authenticated', v_txt, 'EXECUTE')
         OR NOT has_function_privilege('service_role', v_txt, 'EXECUTE') THEN
        v_falhas := v_falhas || ('S1: permissões erradas em ' || v_txt);
      END IF;
    END LOOP;
    -- authenticated (mesmo admin) não grava direto
    v_recusado := false;
    BEGIN
      PERFORM set_config('request.jwt.claims', c_admin, true);
      SET LOCAL ROLE authenticated;
      INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg, v_seg, 'Direto [TESTE FECH]');
      RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR002';
    EXCEPTION WHEN SQLSTATE 'TR002' THEN NULL;
    WHEN insufficient_privilege THEN v_recusado := true;
    END;
    RESET ROLE;
    IF NOT v_recusado THEN
      v_falhas := v_falhas || 'S1: authenticated gravou em agenda_fechamentos'::text;
    END IF;
    -- CHECKs
    FOREACH v_txt IN ARRAY ARRAY['inverso', 'so_inicio', 'faixa_invertida', 'motivo_vazio'] LOOP
      v_recusado := false;
      BEGIN
        IF v_txt = 'inverso' THEN
          INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg, v_seg - 1, 'X');
        ELSIF v_txt = 'so_inicio' THEN
          INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, motivo) VALUES (v_seg, v_seg, '18:00', 'X');
        ELSIF v_txt = 'faixa_invertida' THEN
          INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
          VALUES (v_seg, v_seg, '18:00', '18:00', 'X');
        ELSE
          INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg, v_seg, '  ');
        END IF;
        RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR002';
      EXCEPTION WHEN SQLSTATE 'TR002' THEN NULL;
      WHEN check_violation THEN v_recusado := true;
      END;
      IF NOT v_recusado THEN
        v_falhas := v_falhas || ('S1: CHECK aceitou ' || v_txt);
      END IF;
    END LOOP;
  EXCEPTION WHEN OTHERS THEN v_falhas := v_falhas || ('S1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- F: regra de aula afetada
  -- F1: dia inteiro
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg, v_seg, 'F1 [TESTE FECH]');
    IF public._aula_fechada(v_aula, v_seg) IS DISTINCT FROM true THEN
      v_falhas := v_falhas || 'F1: _aula_fechada deveria ser true'::text;
    END IF;
    IF public._aula_ocorre(v_aula, v_seg) IS DISTINCT FROM false THEN
      v_falhas := v_falhas || 'F1: _aula_ocorre deveria ser false'::text;
    END IF;
    IF public._aula_ocorre_base(v_aula, v_seg) IS DISTINCT FROM true THEN
      v_falhas := v_falhas || 'F1: _aula_ocorre_base deveria ser true'::text;
    END IF;
    -- dia em que a turma não ocorre (terça) não é "fechada"
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg + 1, v_seg + 1, 'F1b [TESTE FECH]');
    IF public._aula_fechada(v_aula, v_seg + 1) IS DISTINCT FROM false THEN
      v_falhas := v_falhas || 'F1: aula que não ocorre no dia apareceu fechada'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('F1: ' || SQLERRM);
  END;

  -- F2: faixa 18:30-19:00 pega a aula das 18:00 (60 min)
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '18:30', '19:00', 'F2 [TESTE FECH]');
    IF public._aula_fechada(v_aula, v_seg) IS DISTINCT FROM true THEN
      v_falhas := v_falhas || 'F2: faixa 18:30-19:00 deveria fechar a aula das 18:00'::text;
    END IF;
    IF public._aula_fechada(v_aula2, v_seg) IS DISTINCT FROM false THEN
      v_falhas := v_falhas || 'F2: faixa 18:30-19:00 fechou a aula das 20:00'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('F2: ' || SQLERRM);
  END;

  -- F3: faixa 19:00-20:00 começa quando a aula termina
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '19:00', '20:00', 'F3 [TESTE FECH]');
    IF public._aula_fechada(v_aula, v_seg) IS DISTINCT FROM false THEN
      v_falhas := v_falhas || 'F3: faixa 19:00-20:00 não deveria fechar a aula das 18:00'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('F3: ' || SQLERRM);
  END;

  -- F4: faixa 17:00-18:00 termina quando a aula começa
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '17:00', '18:00', 'F4 [TESTE FECH]');
    IF public._aula_fechada(v_aula, v_seg) IS DISTINCT FROM false THEN
      v_falhas := v_falhas || 'F4: faixa 17:00-18:00 não deveria fechar a aula das 18:00'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('F4: ' || SQLERRM);
  END;

  -- F5: período
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg - 1, v_seg + 1, 'F5 [TESTE FECH]')
    RETURNING id INTO v_f;
    IF public._aula_fechada(v_aula, v_seg) IS DISTINCT FROM true THEN
      v_falhas := v_falhas || 'F5: período v_seg-1..v_seg+1 deveria fechar'::text;
    END IF;
    DELETE FROM agenda_fechamentos WHERE id = v_f;
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg - 3, v_seg - 1, 'F5b [TESTE FECH]');
    IF public._aula_fechada(v_aula, v_seg) IS DISTINCT FROM false THEN
      v_falhas := v_falhas || 'F5: período que termina em v_seg-1 não deveria fechar'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('F5: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- G: geração diária dos fixos
  -- G1: fechamento não aplicado não gera nada para a aula
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '18:30', '19:00', 'G1 [TESTE FECH]');
    SELECT r.geradas, r.puladas_feriado INTO v_g, v_p FROM public.fn_gerar_presencas_fixos(v_seg) r;
    IF EXISTS (SELECT 1 FROM presencas WHERE aula_id = v_aula AND data_aula = v_seg) THEN
      v_falhas := v_falhas || 'G1: gerou linha para aula de fechamento não aplicado'::text;
    END IF;
    IF v_p IS DISTINCT FROM 0 THEN
      v_falhas := v_falhas || ('G1: puladas_feriado = ' || coalesce(v_p::text, 'null'));
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('G1: ' || SQLERRM);
  END;

  -- G2: aplicado gera o cancelado ligado ao fechamento, sem duplicar
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo, aplicado_em)
    VALUES (v_seg, v_seg, '18:30', '19:00', 'G2 [TESTE FECH]', now()) RETURNING id INTO v_f;
    SELECT r.geradas, r.puladas_feriado INTO v_g, v_p FROM public.fn_gerar_presencas_fixos(v_seg) r;
    SELECT * INTO v_pr FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg;
    IF v_pr.id IS NULL OR v_pr.status IS DISTINCT FROM 'cancelado'
       OR v_pr.cancelado_motivo IS DISTINCT FROM 'Agenda fechada: G2 [TESTE FECH]'
       OR v_pr.cancelado_em IS NULL OR v_pr.origem IS DISTINCT FROM 'fixo' THEN
      v_falhas := v_falhas || ('G2: presença diferente do esperado: ' || coalesce(row_to_json(v_pr)::text, 'nenhuma'));
    END IF;
    IF (SELECT count(*) FROM presencas WHERE aula_id = v_aula AND data_aula = v_seg) <> 1 THEN
      v_falhas := v_falhas || 'G2: número de linhas da aula diferente de 1'::text;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM agenda_fechamento_presencas
                    WHERE fechamento_id = v_f AND presenca_id = v_pr.id AND status_anterior IS NULL) THEN
      v_falhas := v_falhas || 'G2: presença não ligada ao fechamento com status_anterior NULL'::text;
    END IF;
    IF v_p IS DISTINCT FROM 1 THEN
      v_falhas := v_falhas || ('G2: puladas_feriado = ' || coalesce(v_p::text, 'null'));
    END IF;
    SELECT r.geradas, r.puladas_feriado INTO v_g, v_p FROM public.fn_gerar_presencas_fixos(v_seg) r;
    IF v_p IS DISTINCT FROM 0
       OR (SELECT count(*) FROM presencas WHERE aula_id = v_aula AND data_aula = v_seg) <> 1
       OR (SELECT count(*) FROM agenda_fechamento_presencas WHERE fechamento_id = v_f) <> 1 THEN
      v_falhas := v_falhas || ('G2: segunda chamada duplicou (puladas_feriado = ' || coalesce(v_p::text, 'null') || ')');
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('G2: ' || SQLERRM);
  END;

  -- G3: aula de outra hora no mesmo dia, fora da faixa, continua gerando agendado
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo, aplicado_em)
    VALUES (v_seg, v_seg, '18:30', '19:00', 'G3 [TESTE FECH]', now());
    PERFORM public.fn_gerar_presencas_fixos(v_seg);
    IF (SELECT status FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula2 AND data_aula = v_seg)
       IS DISTINCT FROM 'agendado' THEN
      v_falhas := v_falhas || 'G3: aula das 20:00 não gerou agendado'::text;
    END IF;
    IF EXISTS (SELECT 1 FROM presencas WHERE aula_id = v_aula AND data_aula = v_seg AND status = 'agendado') THEN
      v_falhas := v_falhas || 'G3: aula das 18:00 gerou agendado'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('G3: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- T: gatilho em presencas
  v_total := v_total + 1;
  BEGIN
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg, v_seg, 'T1 [TESTE FECH]');
    -- insert de agendado (como o admin, pela API) é recusado
    v_txt := NULL;
    BEGIN
      PERFORM set_config('request.jwt.claims', c_admin, true);
      SET LOCAL ROLE authenticated;
      INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (a_a, v_aula, v_seg, 'agendado', 'avulso');
      RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR002';
    EXCEPTION WHEN SQLSTATE 'TR002' THEN v_txt := 'aceitou';
    WHEN OTHERS THEN v_txt := SQLERRM;
    END;
    RESET ROLE;
    IF v_txt IS DISTINCT FROM 'A agenda está fechada nesta data.' THEN
      v_falhas := v_falhas || ('T1: insert agendado: ' || coalesce(v_txt, 'null'));
    END IF;
    -- cancelado passa
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem, cancelado_em)
    VALUES (a_a, v_aula, v_seg, 'cancelado', 'fixo', now()) RETURNING id INTO v_id;
    -- cancelado -> agendado é recusado
    v_txt := NULL;
    BEGIN
      UPDATE presencas SET status = 'agendado', cancelado_em = NULL WHERE id = v_id;
      RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR002';
    EXCEPTION WHEN SQLSTATE 'TR002' THEN v_txt := 'aceitou';
    WHEN OTHERS THEN v_txt := SQLERRM;
    END;
    IF v_txt IS DISTINCT FROM 'A agenda está fechada nesta data.' THEN
      v_falhas := v_falhas || ('T1: update cancelado->agendado: ' || coalesce(v_txt, 'null'));
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('T1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- N: notificações mudas
  v_total := v_total + 1;
  BEGIN
    INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES
      (a_a, v_aula, v_seg, 'agendado', 'avulso'),
      (a_a, v_aula2, v_seg, 'agendado', 'avulso'),
      (a_a, v_aula, v_seg + 7, 'agendado', 'avulso');
    PERFORM set_config('iluminus.fechamento', 'on', true);
    UPDATE presencas SET status = 'cancelado', cancelado_em = now(), cancelado_motivo = 'N1 [TESTE FECH]'
     WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg;
    DELETE FROM presencas WHERE aluno_id = a_a AND aula_id = v_aula AND data_aula = v_seg + 7;
    IF EXISTS (SELECT 1 FROM notificacoes_pendentes WHERE aluno_id = a_a) THEN
      v_falhas := v_falhas || 'N1: notificou com iluminus.fechamento = on'::text;
    END IF;
    PERFORM set_config('iluminus.fechamento', '', true);
    UPDATE presencas SET status = 'cancelado', cancelado_em = now(), cancelado_motivo = 'N1 [TESTE FECH]'
     WHERE aluno_id = a_a AND aula_id = v_aula2 AND data_aula = v_seg;
    IF (SELECT count(*) FROM notificacoes_pendentes
         WHERE aluno_id = a_a AND aula_id = v_aula2 AND tipo = 'aluno_cancelou_aviso') <> 1 THEN
      v_falhas := v_falhas || 'N1: sem a config, não notificou aluno_cancelou_aviso'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('N1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- V: verificação do admin
  v_total := v_total + 1;
  BEGIN
    PERFORM set_config('request.jwt.claims', c_admin, true);
    SET LOCAL ROLE authenticated;
    v_j := public.verificar_disponibilidade_v2(v_aula, v_seg);
    RESET ROLE;
    IF (v_j->>'fechada')::boolean IS DISTINCT FROM false THEN
      v_falhas := v_falhas || ('V1: sem fechamento, fechada deveria ser false: ' || v_j::text);
    END IF;
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg, v_seg, 'V1 [TESTE FECH]');
    SET LOCAL ROLE authenticated;
    v_j := public.verificar_disponibilidade_v2(v_aula, v_seg, a_a);
    RESET ROLE;
    IF (v_j->>'fechada')::boolean IS DISTINCT FROM true
       OR (v_j->>'podeAgendarLivremente')::boolean IS DISTINCT FROM false
       OR v_j->>'avisoCritico' IS DISTINCT FROM 'A agenda está fechada nesta data.' THEN
      v_falhas := v_falhas || ('V1: resposta diferente do esperado: ' || v_j::text);
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('V1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- L: lista do app
  v_total := v_total + 1;
  BEGIN
    PERFORM set_config('request.jwt.claims', c_aluno, true);
    SET LOCAL ROLE authenticated;
    v_j := public.listar_aulas_aluno();
    RESET ROLE;
    IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_j->'aulas') e(a)
                    WHERE (e.a->>'aula_id')::bigint = v_aula AND (e.a->>'data')::date = v_seg) THEN
      v_falhas := v_falhas || 'L1: sem fechamento, a aula das 18:00 não aparece (teste sem efeito)'::text;
    END IF;

    -- dia inteiro: vai em feriados e a aula some
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, motivo) VALUES (v_seg, v_seg, 'L1 Feriado [TESTE FECH]')
    RETURNING id INTO v_f;
    SET LOCAL ROLE authenticated;
    v_j := public.listar_aulas_aluno();
    RESET ROLE;
    IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_j->'feriados') e(f)
                    WHERE (e.f->>'data')::date = v_seg AND e.f->>'descricao' = 'L1 Feriado [TESTE FECH]') THEN
      v_falhas := v_falhas || ('L1: dia inteiro não aparece em feriados: ' || coalesce((v_j->'feriados')::text, 'null'));
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_j->'aulas') e(a)
                WHERE (e.a->>'aula_id')::bigint IN (v_aula, v_aula2) AND (e.a->>'data')::date = v_seg) THEN
      v_falhas := v_falhas || 'L1: aula de dia fechado continua na lista'::text;
    END IF;

    -- faixa: não vai em feriados, mas a aula das 18:00 some (a das 20:00 fica)
    DELETE FROM agenda_fechamentos WHERE id = v_f;
    INSERT INTO agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo)
    VALUES (v_seg, v_seg, '18:30', '19:00', 'L1 Faixa [TESTE FECH]');
    SET LOCAL ROLE authenticated;
    v_j := public.listar_aulas_aluno();
    RESET ROLE;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_j->'feriados') e(f) WHERE (e.f->>'data')::date = v_seg) THEN
      v_falhas := v_falhas || 'L1: faixa de horas apareceu em feriados'::text;
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_j->'aulas') e(a)
                WHERE (e.a->>'aula_id')::bigint = v_aula AND (e.a->>'data')::date = v_seg) THEN
      v_falhas := v_falhas || 'L1: aula das 18:00 dentro da faixa continua na lista'::text;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_j->'aulas') e(a)
                    WHERE (e.a->>'aula_id')::bigint = v_aula2 AND (e.a->>'data')::date = v_seg) THEN
      v_falhas := v_falhas || 'L1: aula das 20:00 fora da faixa sumiu da lista'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('L1: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- resultado
  RESET ROLE;
  RAISE EXCEPTION 'RESULTADO FECHAMENTO-ESTRUTURA: %',
    CASE WHEN cardinality(v_falhas) = 0 THEN 'PASSOU (' || v_total || '/' || v_total || ')'
         ELSE 'FALHOU (' || cardinality(v_falhas) || ' falha(s) em ' || v_total || ' casos): ' || array_to_string(v_falhas, ' | ') END;
END
$test$;
