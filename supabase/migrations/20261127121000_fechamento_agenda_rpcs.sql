-- Fechamento da agenda — RPCs (migration 2 de 2).
--
-- Sobre a estrutura de 20261127120000 (agenda_fechamentos,
-- agenda_fechamento_presencas, _aula_ocorre_base, _fechamento_da_aula,
-- _aula_fechada, _fixo_previsto, gatilhos mudos com iluminus.fechamento).
--
-- Esta migration:
--   1. internas: _ocorrencias_fechamento (quem um período/faixa desmarcaria),
--      _leads_fechamento (aulas experimentais no período), _previa_fechamento
--      (contagens + leads) e _aplicar_fechamento (desmarca, liga ao
--      fechamento, avisa cada professor uma vez, grava aplicado_em);
--   2. RPCs do admin: previa_fechamento, criar_fechamento,
--      reabrir_fechamento, aplicar_fechamentos_pendentes (também pelo
--      postgres, sem login: é assim que os feriados copiados são aplicados em
--      produção) e listar_fechamentos;
--   3. RPC da aluna: listar_avisos_fechamento_aluno.
--
-- Regras (plano, "Global Constraints"): só aulas que ainda não começaram;
-- presente/falta nunca são tocadas; agendado -> cancelado e fixo previsto ->
-- linha cancelado, com cancelado_motivo = 'Agenda fechada: ' || motivo (a aula
-- em haver); aluna com o plano da aula pausado não ganha aula em haver; o
-- lead não é mexido (só aparece na prévia e na lista).
--
-- Tudo SECURITY DEFINER com search_path vazio; as públicas só para
-- authenticated, as internas para ninguém (só o dono).
--
-- Plano: docs/superpowers/plans/2026-11-27-fechamento-agenda.md (Task 2)
-- Teste: scripts/sql-tests/fechamento_agenda_rpcs.sql
-- Down:  supabase/migrations-down/20261127121000_fechamento_agenda_rpcs.sql

---------------------------------------------------------------------------
-- 1. Internas
---------------------------------------------------------------------------
-- Uma linha por desmarcação que um fechamento [p_data_inicio, p_data_fim]
-- (com a faixa p_hora_inicio-p_hora_fim, se houver) faria agora: presença
-- 'agendado' (tipo 'agendado') ou fixo previsto sem linha (tipo 'fixo',
-- presenca_id NULL), só em ocorrências que ainda não começaram. A regra de
-- sobreposição é a de _fechamento_da_aula. Os dias passados nem são gerados.
CREATE FUNCTION public._ocorrencias_fechamento(p_data_inicio date, p_data_fim date, p_hora_inicio time, p_hora_fim time)
RETURNS TABLE(aula_id bigint, data_aula date, professor_id uuid, aluno_id bigint, presenca_id bigint, tipo text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
  WITH ocorrencias AS MATERIALIZED (
    SELECT ag.id AS aula_id, g.d::date AS data_aula, ag.professor_id
      FROM generate_series(greatest(p_data_inicio, (now() AT TIME ZONE 'America/Sao_Paulo')::date)::timestamp,
                           p_data_fim::timestamp, interval '1 day') AS g(d)
      JOIN public.agenda ag
        ON p_hora_inicio IS NULL
        OR (ag.horario < p_hora_fim
            AND ag.horario::interval + make_interval(mins => coalesce(ag.duracao_minutos, 60))
                > p_hora_inicio::interval)
     WHERE public._aula_ocorre_base(ag.id, g.d::date)
       AND (g.d::date + ag.horario) > (now() AT TIME ZONE 'America/Sao_Paulo')
  )
  SELECT o.aula_id, o.data_aula, o.professor_id, pr.aluno_id, pr.id, 'agendado'::text
    FROM ocorrencias o
    JOIN public.presencas pr
      ON pr.aula_id = o.aula_id AND pr.data_aula = o.data_aula AND pr.status = 'agendado'
  UNION ALL
  SELECT o.aula_id, o.data_aula, o.professor_id, af.aluno_id, NULL::bigint, 'fixo'::text
    FROM ocorrencias o
    JOIN public.agenda_fixa af ON af.aula_id = o.aula_id
   WHERE public._fixo_previsto(af.aluno_id, o.aula_id, o.data_aula)
$$;

-- Aulas experimentais de lead pendente no período/faixa, que ainda não
-- começaram (o fechamento não mexe nelas; a recepção remarca).
CREATE FUNCTION public._leads_fechamento(p_data_inicio date, p_data_fim date, p_hora_inicio time, p_hora_fim time)
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'lead_id', l.id,
           'nome', l.nome,
           'data_aula', l.data_aula,
           'atividade', ag.atividade,
           'horario', left(ag.horario::text, 5))
         ORDER BY l.data_aula, ag.horario, l.id), '[]'::jsonb)
    FROM public.leads l
    JOIN public.agenda ag ON ag.id = l.aula_id
   WHERE l.status_conversao = 'pendente'
     AND l.data_aula BETWEEN p_data_inicio AND p_data_fim
     AND (p_hora_inicio IS NULL
          OR (ag.horario < p_hora_fim
              AND ag.horario::interval + make_interval(mins => coalesce(ag.duracao_minutos, 60))
                  > p_hora_inicio::interval))
     AND (l.data_aula + ag.horario) > (now() AT TIME ZONE 'America/Sao_Paulo')
$$;

-- {aulas, alunas, desmarcacoes, leads} do que o fechamento desmarcaria agora.
CREATE FUNCTION public._previa_fechamento(p_data_inicio date, p_data_fim date, p_hora_inicio time, p_hora_fim time)
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
           'aulas', count(DISTINCT (o.aula_id, o.data_aula)),
           'alunas', count(DISTINCT o.aluno_id),
           'desmarcacoes', count(*),
           'leads', public._leads_fechamento(p_data_inicio, p_data_fim, p_hora_inicio, p_hora_fim))
    FROM public._ocorrencias_fechamento(p_data_inicio, p_data_fim, p_hora_inicio, p_hora_fim) o
$$;

-- Aplica o fechamento p_id: desmarca quem estava nas aulas afetadas (a aula
-- em haver), liga cada presença ao fechamento com o status anterior, avisa
-- cada professor uma vez e grava aplicado_em. Os gatilhos de notificação por
-- linha ficam mudos (iluminus.fechamento = 'on') e a config volta ao que era
-- no fim. Fechamento já aplicado: não faz nada.
CREATE FUNCTION public._aplicar_fechamento(p_id bigint)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  f             public.agenda_fechamentos%ROWTYPE;
  v_motivo      text;
  v_config      text := current_setting('iluminus.fechamento', true);
  v_canceladas  int := 0;
  v_criadas     int := 0;
  v_professores int := 0;
BEGIN
  SELECT * INTO f FROM public.agenda_fechamentos WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fechamento não encontrado.';
  END IF;
  IF f.aplicado_em IS NOT NULL THEN
    RETURN jsonb_build_object('canceladas', 0, 'criadas', 0, 'professores', 0);
  END IF;

  PERFORM set_config('iluminus.fechamento', 'on', true);
  v_motivo := 'Agenda fechada: ' || f.motivo;

  WITH alvo AS MATERIALIZED (
    SELECT * FROM public._ocorrencias_fechamento(f.data_inicio, f.data_fim, f.hora_inicio, f.hora_fim)
  ),
  canceladas AS (
    UPDATE public.presencas pr
       SET status = 'cancelado', cancelado_em = now(), cancelado_motivo = v_motivo
      FROM alvo a
     WHERE a.tipo = 'agendado' AND pr.id = a.presenca_id AND pr.status = 'agendado'
    RETURNING pr.id
  ),
  criadas AS (
    INSERT INTO public.presencas (aluno_id, aula_id, data_aula, status, origem, cancelado_em, cancelado_motivo)
    SELECT a.aluno_id, a.aula_id, a.data_aula, 'cancelado', 'fixo', now(), v_motivo
      FROM alvo a
     WHERE a.tipo = 'fixo'
    ON CONFLICT (aluno_id, aula_id, data_aula) DO NOTHING
    RETURNING id
  ),
  ligadas AS (
    INSERT INTO public.agenda_fechamento_presencas (fechamento_id, presenca_id, status_anterior)
    SELECT p_id, c.id, 'agendado' FROM canceladas c
    UNION ALL
    SELECT p_id, n.id, NULL FROM criadas n
    RETURNING status_anterior
  )
  SELECT count(*) FILTER (WHERE status_anterior = 'agendado'),
         count(*) FILTER (WHERE status_anterior IS NULL)
    INTO v_canceladas, v_criadas
    FROM ligadas;

  -- Um aviso por professor (não um por aula x dia).
  INSERT INTO public.notificacoes_pendentes (professor_id, aula_id, aluno_id, tipo, payload)
  SELECT ag.professor_id, min(ag.id), NULL, 'agenda_fechada',
         jsonb_build_object('motivo', f.motivo,
                            'data_inicio', f.data_inicio,
                            'data_fim', f.data_fim,
                            'hora_inicio', f.hora_inicio,
                            'hora_fim', f.hora_fim,
                            'aulas', count(DISTINCT (pr.aula_id, pr.data_aula)))
    FROM public.agenda_fechamento_presencas l
    JOIN public.presencas pr ON pr.id = l.presenca_id
    JOIN public.agenda ag ON ag.id = pr.aula_id
   WHERE l.fechamento_id = p_id
     AND ag.professor_id IS NOT NULL
   GROUP BY ag.professor_id;
  GET DIAGNOSTICS v_professores = ROW_COUNT;

  UPDATE public.agenda_fechamentos SET aplicado_em = now() WHERE id = p_id;

  PERFORM set_config('iluminus.fechamento', coalesce(v_config, ''), true);
  RETURN jsonb_build_object('canceladas', v_canceladas, 'criadas', v_criadas, 'professores', v_professores);
END;
$$;

---------------------------------------------------------------------------
-- 2. RPCs do admin
---------------------------------------------------------------------------
CREATE FUNCTION public.previa_fechamento(p_data_inicio date, p_data_fim date,
                                         p_hora_inicio time DEFAULT NULL, p_hora_fim time DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Sem permissão.';
  END IF;
  RETURN public._previa_fechamento(p_data_inicio, p_data_fim, p_hora_inicio, p_hora_fim);
END;
$$;

-- Cria o fechamento e já o aplica: {id, canceladas, criadas, professores}.
-- Período/faixa inválidos caem nos CHECKs da tabela.
CREATE FUNCTION public.criar_fechamento(p_data_inicio date, p_data_fim date,
                                        p_hora_inicio time DEFAULT NULL, p_hora_fim time DEFAULT NULL,
                                        p_motivo text DEFAULT NULL, p_origem text DEFAULT 'manual')
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_id bigint;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Sem permissão.';
  END IF;
  IF p_origem IS NULL OR p_origem NOT IN ('manual', 'feriado_nacional') THEN
    RAISE EXCEPTION 'Origem inválida.';
  END IF;
  IF p_data_fim IS NULL OR p_data_fim < (now() AT TIME ZONE 'America/Sao_Paulo')::date THEN
    RAISE EXCEPTION 'O fechamento precisa terminar hoje ou depois.';
  END IF;
  IF p_motivo IS NULL OR btrim(p_motivo) = '' THEN
    RAISE EXCEPTION 'Informe o motivo.';
  END IF;

  INSERT INTO public.agenda_fechamentos (data_inicio, data_fim, hora_inicio, hora_fim, motivo, origem)
  VALUES (p_data_inicio, p_data_fim, p_hora_inicio, p_hora_fim, btrim(p_motivo), p_origem)
  RETURNING id INTO v_id;

  RETURN jsonb_build_object('id', v_id) || public._aplicar_fechamento(v_id);
END;
$$;

-- Apaga um fechamento que não passou e desfaz o que ele fez:
-- {remarcadas, removidas}. O fechamento é apagado antes (as ligações vão
-- junto), para o gatilho e _aula_fechada só enxergarem os outros. Só volta a
-- presença de aula que ainda não começou, que não foi usada numa reposição
-- (reposicao_de_id) e que nenhum outro fechamento cobre: 'agendado' volta a
-- agendado; a criada pelo fechamento é apagada (o fixo volta a ser
-- presumido). A que outro fechamento ainda cobre passa a ser ligada a ele,
-- para reabri-lo depois desfazer também.
CREATE FUNCTION public.reabrir_fechamento(p_id bigint)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  f            public.agenda_fechamentos%ROWTYPE;
  v_agora      timestamp := now() AT TIME ZONE 'America/Sao_Paulo';
  v_config     text := current_setting('iluminus.fechamento', true);
  v_canceladas bigint[];
  v_criadas    bigint[];
  v_remarcadas int := 0;
  v_removidas  int := 0;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Sem permissão.';
  END IF;
  SELECT * INTO f FROM public.agenda_fechamentos WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fechamento não encontrado.';
  END IF;
  IF f.data_fim < v_agora::date THEN
    RAISE EXCEPTION 'Este fechamento já passou.';
  END IF;

  SELECT coalesce(array_agg(l.presenca_id) FILTER (WHERE l.status_anterior = 'agendado'), '{}'),
         coalesce(array_agg(l.presenca_id) FILTER (WHERE l.status_anterior IS NULL), '{}')
    INTO v_canceladas, v_criadas
    FROM public.agenda_fechamento_presencas l
   WHERE l.fechamento_id = p_id;

  DELETE FROM public.agenda_fechamentos WHERE id = p_id;

  PERFORM set_config('iluminus.fechamento', 'on', true);

  UPDATE public.presencas pr
     SET status = 'agendado', cancelado_em = NULL, cancelado_motivo = NULL
    FROM public.agenda ag
   WHERE pr.id = ANY (v_canceladas)
     AND ag.id = pr.aula_id
     AND pr.status = 'cancelado'
     AND (pr.data_aula + ag.horario) > v_agora
     AND NOT EXISTS (SELECT 1 FROM public.presencas r WHERE r.reposicao_de_id = pr.id)
     AND NOT public._aula_fechada(pr.aula_id, pr.data_aula);
  GET DIAGNOSTICS v_remarcadas = ROW_COUNT;

  DELETE FROM public.presencas pr
   USING public.agenda ag
   WHERE pr.id = ANY (v_criadas)
     AND ag.id = pr.aula_id
     AND pr.status = 'cancelado'
     AND (pr.data_aula + ag.horario) > v_agora
     AND NOT EXISTS (SELECT 1 FROM public.presencas r WHERE r.reposicao_de_id = pr.id)
     AND NOT public._aula_fechada(pr.aula_id, pr.data_aula);
  GET DIAGNOSTICS v_removidas = ROW_COUNT;

  INSERT INTO public.agenda_fechamento_presencas (fechamento_id, presenca_id, status_anterior)
  SELECT x.fechamento_id, pr.id, CASE WHEN pr.id = ANY (v_canceladas) THEN 'agendado' END
    FROM public.presencas pr
   CROSS JOIN LATERAL (SELECT public._fechamento_da_aula(pr.aula_id, pr.data_aula) AS fechamento_id) x
   WHERE pr.id = ANY (v_canceladas || v_criadas)
     AND pr.status = 'cancelado'
     AND x.fechamento_id IS NOT NULL
  ON CONFLICT (fechamento_id, presenca_id) DO NOTHING;

  PERFORM set_config('iluminus.fechamento', coalesce(v_config, ''), true);
  RETURN jsonb_build_object('remarcadas', v_remarcadas, 'removidas', v_removidas);
END;
$$;

-- Fechamentos ainda não aplicados que não terminaram (os feriados copiados):
-- [{id, data_inicio, data_fim, motivo, previa | resultado}]. Com
-- p_somente_previa (padrão) só mostra o que cada um desmarcaria; com false,
-- aplica cada um. Admin, ou o postgres numa conexão direta (sem login de
-- API), que é como roda em produção. Dentro de SECURITY DEFINER o
-- current_user é sempre o dono, por isso a conexão direta é reconhecida por
-- não ter JWT (auth.role() nulo) e session_user = 'postgres'.
CREATE FUNCTION public.aplicar_fechamentos_pendentes(p_somente_previa boolean DEFAULT true)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  f       public.agenda_fechamentos%ROWTYPE;
  v_item  jsonb;
  v_lista jsonb := '[]'::jsonb;
BEGIN
  IF NOT (public.is_admin() OR (auth.role() IS NULL AND session_user = 'postgres')) THEN
    RAISE EXCEPTION 'Sem permissão.';
  END IF;

  FOR f IN
    SELECT * FROM public.agenda_fechamentos
     WHERE aplicado_em IS NULL
       AND data_fim >= (now() AT TIME ZONE 'America/Sao_Paulo')::date
     ORDER BY data_inicio, id
  LOOP
    v_item := jsonb_build_object('id', f.id, 'data_inicio', f.data_inicio, 'data_fim', f.data_fim,
                                 'motivo', f.motivo);
    IF coalesce(p_somente_previa, true) THEN
      v_item := v_item || jsonb_build_object(
        'previa', public._previa_fechamento(f.data_inicio, f.data_fim, f.hora_inicio, f.hora_fim));
    ELSE
      v_item := v_item || jsonb_build_object('resultado', public._aplicar_fechamento(f.id));
    END IF;
    v_lista := v_lista || jsonb_build_array(v_item);
  END LOOP;

  RETURN v_lista;
END;
$$;

-- Fechamentos que terminam em p_desde ou depois, com quantas desmarcações e
-- alunas (aplicado: as ligações; não aplicado: a prévia) e os leads.
CREATE FUNCTION public.listar_fechamentos(p_desde date)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Sem permissão.';
  END IF;

  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'id', f.id,
             'data_inicio', f.data_inicio,
             'data_fim', f.data_fim,
             'hora_inicio', f.hora_inicio,
             'hora_fim', f.hora_fim,
             'motivo', f.motivo,
             'origem', f.origem,
             'aplicado_em', f.aplicado_em,
             'desmarcacoes', (c.contagem->>'desmarcacoes')::int,
             'alunas', (c.contagem->>'alunas')::int,
             'leads', public._leads_fechamento(f.data_inicio, f.data_fim, f.hora_inicio, f.hora_fim))
           ORDER BY f.data_inicio, f.id), '[]'::jsonb)
      FROM public.agenda_fechamentos f
     CROSS JOIN LATERAL (
       SELECT CASE
                WHEN f.aplicado_em IS NULL
                  THEN public._previa_fechamento(f.data_inicio, f.data_fim, f.hora_inicio, f.hora_fim)
                ELSE (SELECT jsonb_build_object('desmarcacoes', count(*), 'alunas', count(DISTINCT pr.aluno_id))
                        FROM public.agenda_fechamento_presencas l
                        JOIN public.presencas pr ON pr.id = l.presenca_id
                       WHERE l.fechamento_id = f.id)
              END AS contagem
     ) c
     WHERE f.data_fim >= coalesce(p_desde, (now() AT TIME ZONE 'America/Sao_Paulo')::date)
  );
END;
$$;

---------------------------------------------------------------------------
-- 3. Aviso no app da aluna
---------------------------------------------------------------------------
-- Fechamentos que não terminaram e desmarcaram aulas da aluna logada:
-- [{fechamento_id, motivo, data_inicio, data_fim, hora_inicio, hora_fim,
--   aulas: [{data_aula, horario, atividade}]}]. Sem login ou sem cadastro: [].
CREATE FUNCTION public.listar_avisos_fechamento_aluno()
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'fechamento_id', x.id,
           'motivo', x.motivo,
           'data_inicio', x.data_inicio,
           'data_fim', x.data_fim,
           'hora_inicio', x.hora_inicio,
           'hora_fim', x.hora_fim,
           'aulas', x.aulas)
         ORDER BY x.data_inicio, x.id), '[]'::jsonb)
    FROM (SELECT f.id, f.motivo, f.data_inicio, f.data_fim, f.hora_inicio, f.hora_fim,
                 jsonb_agg(jsonb_build_object(
                   'data_aula', pr.data_aula,
                   'horario', left(ag.horario::text, 5),
                   'atividade', ag.atividade)
                 ORDER BY pr.data_aula, ag.horario, pr.id) AS aulas
            FROM public.agenda_fechamentos f
            JOIN public.agenda_fechamento_presencas l ON l.fechamento_id = f.id
            JOIN public.presencas pr ON pr.id = l.presenca_id
            JOIN public.agenda ag ON ag.id = pr.aula_id
           WHERE f.data_fim >= (now() AT TIME ZONE 'America/Sao_Paulo')::date
             AND pr.status = 'cancelado'
             AND pr.aluno_id IN (SELECT a.id FROM public.alunos a WHERE a.auth_id = auth.uid())
           GROUP BY f.id) x
$$;

---------------------------------------------------------------------------
-- 4. Permissões
---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public._ocorrencias_fechamento(date, date, time, time) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public._leads_fechamento(date, date, time, time) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public._previa_fechamento(date, date, time, time) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public._aplicar_fechamento(bigint) FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.previa_fechamento(date, date, time, time) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.criar_fechamento(date, date, time, time, text, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.reabrir_fechamento(bigint) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.aplicar_fechamentos_pendentes(boolean) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.listar_fechamentos(date) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.listar_avisos_fechamento_aluno() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.previa_fechamento(date, date, time, time) TO authenticated;
GRANT EXECUTE ON FUNCTION public.criar_fechamento(date, date, time, time, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.reabrir_fechamento(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.aplicar_fechamentos_pendentes(boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.listar_fechamentos(date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.listar_avisos_fechamento_aluno() TO authenticated;
