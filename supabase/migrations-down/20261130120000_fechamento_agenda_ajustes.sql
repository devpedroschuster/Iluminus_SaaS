-- Desfaz 20261130120000_fechamento_agenda_ajustes.sql.
--
-- Volta _fechamento_da_aula, _aula_fechada e _aula_ocorre às definições de
-- 20261127120000 (aninhadas, sem a regra "só cobre aula que começa depois
-- de criado_em") e reabrir_fechamento à de 20261127121000 (sem a guarda do
-- plano). CREATE OR REPLACE mantém dono e permissões.
--
-- NÃO desfaz a mudança de dados: o criado_em dos feriados copiados
-- (origem 'feriado') continua no começo da véspera. Sem a regra de
-- criado_em ele não é lido por nada, então é inofensivo; o valor antigo (a
-- hora em que 20261127120000 rodou) não foi guardado.
--
-- Rodar só manualmente, com confirmação (ver supabase/migrations-down/README.md).

CREATE OR REPLACE FUNCTION public._fechamento_da_aula(p_aula_id bigint, p_data date, p_so_aplicados boolean DEFAULT false)
RETURNS bigint
LANGUAGE sql STABLE
SET search_path TO ''
AS $$
  SELECT CASE WHEN x.id IS NULL THEN NULL
              WHEN public._aula_ocorre_base(p_aula_id, p_data) THEN x.id END
    FROM (SELECT min(f.id) AS id
            FROM public.agenda ag
            JOIN public.agenda_fechamentos f
              ON p_data BETWEEN f.data_inicio AND f.data_fim
             AND (f.hora_inicio IS NULL
                  OR (ag.horario < f.hora_fim
                      AND ag.horario::interval + make_interval(mins => coalesce(ag.duracao_minutos, 60))
                          > f.hora_inicio::interval))
           WHERE ag.id = p_aula_id
             AND (NOT p_so_aplicados OR f.aplicado_em IS NOT NULL)) x
$$;

CREATE OR REPLACE FUNCTION public._aula_fechada(p_aula_id bigint, p_data date)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path TO ''
AS $$
  SELECT public._fechamento_da_aula(p_aula_id, p_data) IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION public._aula_ocorre(p_aula_id bigint, p_data date)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path TO ''
AS $$
  SELECT public._aula_ocorre_base(p_aula_id, p_data) AND NOT public._aula_fechada(p_aula_id, p_data)
$$;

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
