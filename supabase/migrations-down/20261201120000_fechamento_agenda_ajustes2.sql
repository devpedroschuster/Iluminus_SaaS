-- Desfaz 20261201120000_fechamento_agenda_ajustes2.sql.
--
-- Derruba aplicar_fechamento e _sem_cota_na_semana e volta
-- _aplicar_fechamento à definição de 20261127121000 (aviso conta todas as
-- ligações do fechamento), reabrir_fechamento à de 20261130120000 (sem
-- aluna ativa, sem cota, sem nao_remarcadas) e listar_fechamentos à de
-- 20261127121000 (sem 'aulas'). CREATE OR REPLACE mantém dono e permissões.
-- Não mexe em dados.
--
-- Antes de rodar: a tela que chama aplicar_fechamento / lê nao_remarcadas /
-- lê 'aulas' da lista precisa ter voltado também (rollback do frontend na Vercel).
--
-- Rodar só manualmente, com confirmação (ver supabase/migrations-down/README.md).

DROP FUNCTION IF EXISTS public.aplicar_fechamento(bigint);

-- _aplicar_fechamento de 20261127121000 (igual, letra por letra).
CREATE OR REPLACE FUNCTION public._aplicar_fechamento(p_id bigint)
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

-- reabrir_fechamento de 20261130120000 (igual, letra por letra).
CREATE OR REPLACE FUNCTION public.reabrir_fechamento(p_id bigint)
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
     AND NOT public._aula_fechada(pr.aula_id, pr.data_aula)
     AND NOT public._aula_em_pausa(pr.aluno_id, pr.aula_id, pr.data_aula)
     AND NOT EXISTS (SELECT 1 FROM public.planos_aluno pa
                      WHERE pa.id = public._plano_da_aula(pr.aluno_id, pr.aula_id)
                        AND (pa.data_inicio > pr.data_aula OR pa.data_fim < pr.data_aula
                             OR pa.encerrado_em < pr.data_aula));
  GET DIAGNOSTICS v_remarcadas = ROW_COUNT;

  DELETE FROM public.presencas pr
   USING public.agenda ag
   WHERE pr.id = ANY (v_criadas)
     AND ag.id = pr.aula_id
     AND pr.status = 'cancelado'
     AND (pr.data_aula + ag.horario) > v_agora
     AND NOT EXISTS (SELECT 1 FROM public.presencas r WHERE r.reposicao_de_id = pr.id)
     AND NOT public._aula_fechada(pr.aula_id, pr.data_aula)
     AND NOT public._aula_em_pausa(pr.aluno_id, pr.aula_id, pr.data_aula)
     AND NOT EXISTS (SELECT 1 FROM public.planos_aluno pa
                      WHERE pa.id = public._plano_da_aula(pr.aluno_id, pr.aula_id)
                        AND (pa.data_inicio > pr.data_aula OR pa.data_fim < pr.data_aula
                             OR pa.encerrado_em < pr.data_aula));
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

-- listar_fechamentos de 20261127121000 (igual, letra por letra).
CREATE OR REPLACE FUNCTION public.listar_fechamentos(p_desde date)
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

DROP FUNCTION IF EXISTS public._sem_cota_na_semana(bigint, bigint, date);
