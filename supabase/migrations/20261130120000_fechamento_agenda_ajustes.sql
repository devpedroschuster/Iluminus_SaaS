-- Fechamento da agenda — ajustes da revisão final (sobre 20261127120000 e
-- 20261127121000).
--
-- Esta migration:
--   1. Aula que já começou não fica fechada: uma ocorrência só é coberta por
--      um fechamento se começa DEPOIS de criado_em, ou seja,
--      (data + horario) > (criado_em AT TIME ZONE 'America/Sao_Paulo').
--      Vale em _fechamento_da_aula, _aula_fechada e _aula_ocorre (e, por
--      elas, no gatilho trg_presencas_aula_fechada, em _uso_semanal etc.).
--   2. Desempenho: _aula_ocorre, _aula_fechada e _fechamento_da_aula viram
--      uma consulta só, sem chamar outras funções internas (funções SQL com
--      SET search_path nunca são embutidas e, chamadas de dentro de outra,
--      replanejam a cada chamada; listar_aulas_aluno chama _aula_ocorre por
--      turma x 14 dias). As condições de _aula_ocorre_base e de
--      _dia_semana_pt estão copiadas aqui: mudar uma exige mudar as outras.
--      Mesmas assinaturas, sem SECURITY DEFINER, search_path vazio;
--      CREATE OR REPLACE mantém dono e permissões.
--   3. reabrir_fechamento só remarca (ou apaga a linha criada pelo
--      fechamento) se o plano da aula ainda cobre a data — sem pausa no dia
--      (_aula_em_pausa) e dentro de data_inicio/data_fim/encerrado_em do
--      plano da aula (sem plano, sem limite, como _fixo_previsto). Senão a
--      linha fica como está (cancelado, em haver) e só perde a ligação com o
--      fechamento apagado; não conta como remarcada/removida. Evita reviver
--      agendado de plano pausado/terminado (que o confirmar-presencas-app
--      marcaria como presente).
--   4. Feriados copiados (origem 'feriado'): criado_em passa para o começo da
--      véspera (Brasília), para continuarem fechando o dia inteiro.
--
-- Plano: docs/superpowers/plans/2026-11-27-fechamento-agenda.md (revisão final)
-- Teste: scripts/sql-tests/fechamento_agenda_ajustes.sql
-- Down:  supabase/migrations-down/20261130120000_fechamento_agenda_ajustes.sql

---------------------------------------------------------------------------
-- 1 e 2. Ocorrência e fechamento de uma aula, planos
---------------------------------------------------------------------------
-- Menor id de fechamento que cobre a ocorrência (aula, data), ou NULL. Com
-- p_so_aplicados, só fechamentos já aplicados. Cobre: a aula ocorre na data
-- (condições de _aula_ocorre_base), a data está no período, o horário se
-- sobrepõe à faixa (se houver; o fim da aula como interval para não "dar a
-- volta" perto da meia-noite) e a aula começa depois de criado_em.
CREATE OR REPLACE FUNCTION public._fechamento_da_aula(p_aula_id bigint, p_data date, p_so_aplicados boolean DEFAULT false)
RETURNS bigint
LANGUAGE sql STABLE
SET search_path TO ''
AS $$
  SELECT min(f.id)
    FROM public.agenda ag
    JOIN public.agenda_fechamentos f
      ON p_data BETWEEN f.data_inicio AND f.data_fim
     AND (f.hora_inicio IS NULL
          OR (ag.horario < f.hora_fim
              AND ag.horario::interval + make_interval(mins => coalesce(ag.duracao_minutos, 60))
                  > f.hora_inicio::interval))
     AND (p_data + ag.horario) > (f.criado_em AT TIME ZONE 'America/Sao_Paulo')
   WHERE ag.id = p_aula_id
     AND (NOT p_so_aplicados OR f.aplicado_em IS NOT NULL)
     AND ag.ativa IS NOT FALSE
     AND ag.modalidade_id IS NOT NULL
     AND (ag.data_fim IS NULL OR p_data < ag.data_fim)
     AND (
           (ag.eh_recorrente IS NOT FALSE
            AND lower(ag.dia_semana) = (ARRAY['segunda-feira','terça-feira','quarta-feira','quinta-feira',
                                              'sexta-feira','sábado','domingo'])[extract(isodow FROM p_data)::int])
        OR (ag.eh_recorrente IS FALSE AND ag.data_especifica = p_data)
     )
$$;

CREATE OR REPLACE FUNCTION public._aula_fechada(p_aula_id bigint, p_data date)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path TO ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.agenda ag
      JOIN public.agenda_fechamentos f
        ON p_data BETWEEN f.data_inicio AND f.data_fim
       AND (f.hora_inicio IS NULL
            OR (ag.horario < f.hora_fim
                AND ag.horario::interval + make_interval(mins => coalesce(ag.duracao_minutos, 60))
                    > f.hora_inicio::interval))
       AND (p_data + ag.horario) > (f.criado_em AT TIME ZONE 'America/Sao_Paulo')
     WHERE ag.id = p_aula_id
       AND ag.ativa IS NOT FALSE
       AND ag.modalidade_id IS NOT NULL
       AND (ag.data_fim IS NULL OR p_data < ag.data_fim)
       AND (
             (ag.eh_recorrente IS NOT FALSE
              AND lower(ag.dia_semana) = (ARRAY['segunda-feira','terça-feira','quarta-feira','quinta-feira',
                                                'sexta-feira','sábado','domingo'])[extract(isodow FROM p_data)::int])
          OR (ag.eh_recorrente IS FALSE AND ag.data_especifica = p_data)
       )
  )
$$;

-- _aula_ocorre_base AND NOT _aula_fechada, numa consulta só.
CREATE OR REPLACE FUNCTION public._aula_ocorre(p_aula_id bigint, p_data date)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path TO ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.agenda ag
     WHERE ag.id = p_aula_id
       AND ag.ativa IS NOT FALSE
       AND ag.modalidade_id IS NOT NULL
       AND (ag.data_fim IS NULL OR p_data < ag.data_fim)
       AND (
             (ag.eh_recorrente IS NOT FALSE
              AND lower(ag.dia_semana) = (ARRAY['segunda-feira','terça-feira','quarta-feira','quinta-feira',
                                                'sexta-feira','sábado','domingo'])[extract(isodow FROM p_data)::int])
          OR (ag.eh_recorrente IS FALSE AND ag.data_especifica = p_data)
       )
       AND NOT EXISTS (
             SELECT 1
               FROM public.agenda_fechamentos f
              WHERE p_data BETWEEN f.data_inicio AND f.data_fim
                AND (f.hora_inicio IS NULL
                     OR (ag.horario < f.hora_fim
                         AND ag.horario::interval + make_interval(mins => coalesce(ag.duracao_minutos, 60))
                             > f.hora_inicio::interval))
                AND (p_data + ag.horario) > (f.criado_em AT TIME ZONE 'America/Sao_Paulo'))
  )
$$;

---------------------------------------------------------------------------
-- 3. Reabrir
---------------------------------------------------------------------------
-- reabrir_fechamento de 20261127121000, com a guarda do plano.
-- Apaga um fechamento que não passou e desfaz o que ele fez:
-- {remarcadas, removidas}. O fechamento é apagado antes (as ligações vão
-- junto), para o gatilho e _aula_fechada só enxergarem os outros. Só volta a
-- presença de aula que ainda não começou, que não foi usada numa reposição
-- (reposicao_de_id), que nenhum outro fechamento cobre e cujo plano da aula
-- ainda cobre a data (sem pausa no dia; dentro de início, fim e encerramento;
-- sem plano, sem limite): 'agendado' volta a agendado; a criada pelo
-- fechamento é apagada (o fixo volta a ser presumido). A que outro fechamento
-- ainda cobre passa a ser ligada a ele, para reabri-lo depois desfazer também.
-- A que falha a guarda do plano fica cancelada (em haver), sem ligação.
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

---------------------------------------------------------------------------
-- 4. Feriados copiados fecham o dia inteiro
---------------------------------------------------------------------------
-- A cópia de 20261127120000 gravou criado_em = hora da migration; com a
-- regra 1, o feriado de hoje não fecharia as aulas que já começaram.
UPDATE public.agenda_fechamentos
   SET criado_em = ((data_inicio - 1)::timestamp AT TIME ZONE 'America/Sao_Paulo')
 WHERE origem = 'feriado';
