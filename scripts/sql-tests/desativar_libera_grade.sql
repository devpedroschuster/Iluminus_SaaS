-- Teste de "desativar aluno libera a grade fixa" (20261226120000).
--
--   A1: desativar apaga os fixos do aluno e cancela as reservas 'agendado' de
--       hoje em diante (motivo 'Aluno desativado'); presença passada, reserva
--       passada, plano, modalidade, cobrança e outro aluno não mudam.
--   A2: reativar não devolve nada.
--   A3: editar outro campo, ou gravar ativo = true de novo, não dispara.
--   A4: o mesmo de A1 como admin autenticado (caminho da tela).
--
-- Dados [TESTE DG], e-mails teste-dg-*@iluminus.test; SEMPRE termina em RAISE.
-- Como rodar: ver scripts/sql-tests/README.md (com _fixtures.sql antes).
-- Pré-requisito: um aluno com role 'admin' e auth_id (a conta E2E de staging).

DO $test$
DECLARE
  v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  v_admin uuid; v_prof uuid; m_x uuid; a_x bigint; v_p int;
  v_al bigint; v_pa uuid; v_outro bigint; v_pb uuid;
  r_fut bigint; r_hoje bigint; r_pas bigint; r_ontem bigint;
  v_falhas text[] := '{}';
  v_total int := 4;
BEGIN
  SELECT auth_id INTO v_admin FROM alunos WHERE role = 'admin' AND auth_id IS NOT NULL ORDER BY id LIMIT 1;
  IF v_admin IS NULL THEN
    RAISE EXCEPTION 'RESULTADO DESATIVAR-GRADE: SEM DADOS (precisa de 1 admin com auth_id)';
  END IF;

  INSERT INTO professores (nome, email) VALUES ('Ana [TESTE DG]', 'teste-dg-ana@iluminus.test') RETURNING id INTO v_prof;
  INSERT INTO modalidades (nome, area, capacidade_padrao, professor_id) VALUES ('[TESTE DG] X', 'Dança', 10, v_prof) RETURNING id INTO m_x;
  INSERT INTO agenda (atividade, dia_semana, horario, capacidade, eh_recorrente, modalidade_id, professor_id)
  VALUES ('[TESTE DG] X', 'segunda-feira', '19:00', 10, true, m_x, v_prof) RETURNING id INTO a_x;
  INSERT INTO planos (nome, preco, duracao_meses, frequencia_semanal) VALUES ('[TESTE DG] P', 200, 1, 1) RETURNING id INTO v_p;

  SELECT t.aluno_id, t.plano_aluno_id INTO v_al, v_pa
    FROM pg_temp.teste_aluno_com_plano('[TESTE DG] T', 'teste-dg-t@iluminus.test', v_p, v_hoje - 10, v_hoje + 20, ARRAY[m_x]) t;
  SELECT t.aluno_id, t.plano_aluno_id INTO v_outro, v_pb
    FROM pg_temp.teste_aluno_com_plano('[TESTE DG] U', 'teste-dg-u@iluminus.test', v_p, v_hoje - 10, v_hoje + 20, ARRAY[m_x]) t;
  INSERT INTO agenda_fixa (aluno_id, aula_id) VALUES (v_al, a_x), (v_outro, a_x);
  INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (v_al, a_x, v_hoje + 3, 'agendado', 'avulso') RETURNING id INTO r_fut;
  INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (v_al, a_x, v_hoje, 'agendado', 'avulso') RETURNING id INTO r_hoje;
  INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (v_al, a_x, v_hoje - 7, 'presente', 'avulso') RETURNING id INTO r_pas;
  INSERT INTO presencas (aluno_id, aula_id, data_aula, status, origem) VALUES (v_al, a_x, v_hoje - 1, 'agendado', 'avulso') RETURNING id INTO r_ontem;
  INSERT INTO mensalidades (aluno_id, plano_id, plano_aluno_id, data_vencimento, status, tipo_aula, valor_esperado)
  VALUES (v_al, v_p, v_pa, v_hoje + 5, 'pendente', 'regular', 200);

  ---------------------------------------------------------------- A3 (antes de desativar)
  BEGIN
    UPDATE alunos SET telefone = '51999990000' WHERE id = v_al;
    UPDATE alunos SET ativo = true WHERE id = v_al;
    IF (SELECT count(*) FROM agenda_fixa WHERE aluno_id = v_al) <> 1
       OR (SELECT status FROM presencas WHERE id = r_fut) <> 'agendado' THEN
      v_falhas := v_falhas || 'A3: editar outro campo mexeu na grade'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('A3: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- A1 e A2
  BEGIN
    UPDATE alunos SET ativo = false WHERE id = v_al;
    IF EXISTS (SELECT 1 FROM agenda_fixa WHERE aluno_id = v_al)
       OR (SELECT count(*) FROM presencas WHERE id IN (r_fut, r_hoje) AND status = 'cancelado'
              AND cancelado_motivo = 'Aluno desativado' AND cancelado_em IS NOT NULL) <> 2
       OR (SELECT status FROM presencas WHERE id = r_pas) <> 'presente'
       OR (SELECT status FROM presencas WHERE id = r_ontem) <> 'agendado'
       OR NOT EXISTS (SELECT 1 FROM agenda_fixa WHERE aluno_id = v_outro)
       OR NOT EXISTS (SELECT 1 FROM planos_aluno WHERE id = v_pa AND encerrado_em IS NULL)
       OR NOT EXISTS (SELECT 1 FROM alunos_modalidades WHERE aluno_id = v_al)
       OR (SELECT count(*) FROM mensalidades WHERE aluno_id = v_al AND status = 'pendente') <> 1 THEN
      v_falhas := v_falhas || format('A1: fixos=%s; presenças=%s',
        (SELECT count(*) FROM agenda_fixa WHERE aluno_id = v_al),
        (SELECT array_agg(status || '/' || coalesce(cancelado_motivo, '-') ORDER BY id) FROM presencas WHERE aluno_id = v_al));
    END IF;

    UPDATE alunos SET ativo = true WHERE id = v_al;
    IF EXISTS (SELECT 1 FROM agenda_fixa WHERE aluno_id = v_al)
       OR EXISTS (SELECT 1 FROM presencas WHERE id IN (r_fut, r_hoje) AND status <> 'cancelado') THEN
      v_falhas := v_falhas || 'A2: reativar devolveu horário ou reserva'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('A1/A2: ' || SQLERRM);
  END;

  ---------------------------------------------------------------- A4
  BEGIN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
    SET LOCAL ROLE authenticated;
    UPDATE alunos SET ativo = false WHERE id = v_al;
    RESET ROLE;
    IF (SELECT ativo FROM alunos WHERE id = v_al) IS NOT FALSE
       OR EXISTS (SELECT 1 FROM agenda_fixa WHERE aluno_id = v_al)
       OR (SELECT status FROM presencas WHERE id = r_fut) <> 'cancelado' THEN
      v_falhas := v_falhas || 'A4: como admin, a grade não foi liberada'::text;
    END IF;
    RAISE EXCEPTION 'desfaz' USING ERRCODE = 'TR001';
  EXCEPTION WHEN SQLSTATE 'TR001' THEN NULL;
  WHEN OTHERS THEN v_falhas := v_falhas || ('A4: ' || SQLERRM);
  END;
  RESET ROLE;

  IF cardinality(v_falhas) = 0 THEN
    RAISE EXCEPTION 'RESULTADO DESATIVAR-GRADE: PASSOU (%/%)', v_total, v_total;
  END IF;
  RAISE EXCEPTION 'RESULTADO DESATIVAR-GRADE: FALHOU (% falha(s) em % casos): %',
    cardinality(v_falhas), v_total, array_to_string(v_falhas, ' | ');
END;
$test$;
