-- Desfaz 20261127120000_fechamento_agenda_estrutura.sql.
--
-- Volta as 8 definições de antes (pg_get_functiondef do staging/produção em
-- 2026-11-27, iguais às de 20261009220000 para _aula_ocorre, 20261119130000
-- para _uso_semanal e listar_aulas_aluno, 20261119131000 para
-- verificar_disponibilidade_v2, 20261125120000 para fn_gerar_presencas_fixos
-- e baseline/ILU-97 para os gatilhos de notificação), o CHECK de tipo de
-- notificacoes_pendentes, e derruba o gatilho, as funções novas e as duas
-- tabelas. CREATE OR REPLACE mantém dono e permissões.
--
-- Perde: os fechamentos criados depois da migration e a ligação deles com as
-- presenças (as presenças em si ficam, inclusive as aulas em haver geradas),
-- e as notificações 'agenda_fechada' (apagadas para o CHECK antigo voltar).
-- A tabela feriados nunca foi alterada (só ganhou um comentário), então os
-- feriados de antes voltam a valer; um feriado cadastrado só como fechamento
-- depois da migration precisa ser recadastrado em feriados.
--
-- Rodar só manualmente, com confirmação (ver supabase/migrations-down/README.md).

-- 1. Gatilho e funções que leem agenda_fechamentos, de volta ao que eram.
DROP TRIGGER IF EXISTS trg_presencas_aula_fechada ON public.presencas;
DROP FUNCTION IF EXISTS public.fn_presencas_aula_fechada();

CREATE OR REPLACE FUNCTION public._aula_ocorre(p_aula_id bigint, p_data date)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1
      FROM public.agenda ag
     WHERE ag.id = p_aula_id
       AND ag.ativa IS NOT FALSE
       AND ag.modalidade_id IS NOT NULL
       AND (ag.data_fim IS NULL OR p_data < ag.data_fim)
       AND (
             (ag.eh_recorrente IS NOT FALSE AND lower(ag.dia_semana) = public._dia_semana_pt(p_data))
          OR (ag.eh_recorrente IS FALSE AND ag.data_especifica = p_data)
       )
       AND NOT EXISTS (SELECT 1 FROM public.feriados f
                        WHERE f.data = p_data AND f.bloqueia_agenda IS TRUE)
  )
$function$;

CREATE OR REPLACE FUNCTION public._uso_semanal(p_aluno_id bigint, p_area text, p_semana date)
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  SELECT (
    (SELECT count(*)
       FROM public.presencas pr
       JOIN public.agenda ag ON ag.id = pr.aula_id
       JOIN public.modalidades m ON m.id = ag.modalidade_id
      WHERE pr.aluno_id = p_aluno_id
        AND m.area = p_area
        AND pr.data_aula BETWEEN p_semana AND p_semana + 6
        AND pr.status IN ('agendado', 'presente', 'falta')
        AND (pr.status <> 'agendado' OR public._aula_ocorre(pr.aula_id, pr.data_aula))
        AND NOT EXISTS (SELECT 1 FROM public.feriados f
                         WHERE f.data = pr.data_aula AND f.bloqueia_agenda IS TRUE))
    +
    (SELECT count(*)
       FROM public.agenda_fixa af
       JOIN public.agenda ag ON ag.id = af.aula_id
       JOIN public.modalidades m ON m.id = ag.modalidade_id
      CROSS JOIN generate_series(0, 6) AS g(i)
      WHERE af.aluno_id = p_aluno_id
        AND m.area = p_area
        AND public._fixo_valido(p_aluno_id, af.aula_id, p_semana + g.i))
  )::integer
$function$;

CREATE OR REPLACE FUNCTION public._uso_semanal(p_aluno_id bigint, p_area text, p_semana date, p_plano_aluno_id uuid)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT (
    (SELECT count(*)
       FROM public.presencas pr
       JOIN public.agenda ag ON ag.id = pr.aula_id
       JOIN public.modalidades m ON m.id = ag.modalidade_id
      WHERE pr.aluno_id = p_aluno_id
        AND m.area = p_area
        AND pr.data_aula BETWEEN p_semana AND p_semana + 6
        AND pr.status IN ('agendado', 'presente', 'falta')
        AND (pr.status <> 'agendado' OR public._aula_ocorre(pr.aula_id, pr.data_aula))
        AND NOT EXISTS (SELECT 1 FROM public.feriados f
                         WHERE f.data = pr.data_aula AND f.bloqueia_agenda IS TRUE)
        AND public._plano_da_aula(p_aluno_id, pr.aula_id) = p_plano_aluno_id)
    +
    (SELECT count(*)
       FROM public.agenda_fixa af
       JOIN public.agenda ag ON ag.id = af.aula_id
       JOIN public.modalidades m ON m.id = ag.modalidade_id
      CROSS JOIN generate_series(0, 6) AS g(i)
      WHERE af.aluno_id = p_aluno_id
        AND m.area = p_area
        AND public._plano_da_aula(p_aluno_id, af.aula_id) = p_plano_aluno_id
        AND public._fixo_valido(p_aluno_id, af.aula_id, p_semana + g.i))
  )::integer
$function$;

CREATE OR REPLACE FUNCTION public.verificar_disponibilidade_v2(p_aula_id bigint, p_data date, p_aluno_id bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_aula RECORD;
  v_capacidade_max int;
  v_mod_id uuid;
  v_mod_nome text;
  v_mod_area text;

  v_ocupacao_atual int;

  v_aviso text := null;
  v_aviso_lotacao text := null;
  v_aviso_plano text := null;

  v_pa uuid;
  v_plano_id integer;
  v_plano RECORD;
  v_regra_area jsonb := NULL;
  v_is_livre boolean := false;
  v_tem_mod_no_plano boolean := true;
  v_limite_semanal int := 0;
  v_uso_semanal int := 0;
BEGIN
  -- SEGURANÇA (ILU-26): apenas admin ou professor (leitura) podem consultar
  -- disponibilidade de turma. Antes desta correção, a função não tinha
  -- nenhuma checagem.
  IF NOT (
    auth.role() = 'service_role'
    OR EXISTS (
      SELECT 1 FROM alunos a
      WHERE a.auth_id = auth.uid() AND a.role = 'admin'
    )
    OR EXISTS (
      SELECT 1 FROM professores p
      WHERE p.auth_id = auth.uid() AND p.ativo IS NOT FALSE
    )
  ) THEN
    RAISE EXCEPTION 'Usuário sem permissão para consultar disponibilidade.';
  END IF;

  -- 1. Buscar Aula e Modalidade
  SELECT a.capacidade, m.id as mod_id, m.nome as mod_nome, m.area as mod_area, m.capacidade_padrao
  INTO v_aula
  FROM agenda a
  LEFT JOIN modalidades m ON m.id = a.modalidade_id
  WHERE a.id = p_aula_id;

  IF v_aula IS NULL THEN
    RAISE EXCEPTION 'Aula não encontrada no banco de dados.';
  END IF;

  v_capacidade_max := COALESCE(v_aula.capacidade_padrao, v_aula.capacidade, 15);
  v_mod_id := v_aula.mod_id;
  v_mod_nome := COALESCE(v_aula.mod_nome, 'Atividade');
  v_mod_area := v_aula.mod_area;

  -- 2. Ocupação: soma presenças avulsas (status agendado/presente) +
  --    matrículas fixas que AINDA NÃO têm uma linha própria em presencas
  --    pra essa data (evita dupla contagem quando o job noturno já gerou
  --    a linha do fixo) e que não foram canceladas/faltaram via exceção.
  --    Isso garante que disponibilidade futura (antes do job gerar a
  --    linha) já considere o fixo corretamente. Fixo em pausa (do plano da
  --    aula) não ocupa vaga.
  SELECT
    (
      SELECT count(*) FROM presencas
      WHERE aula_id = p_aula_id
        AND data_aula = p_data
        AND status IN ('agendado', 'presente')
    )
    +
    (
      SELECT count(*) FROM agenda_fixa af
      WHERE af.aula_id = p_aula_id
        AND NOT public._aula_em_pausa(af.aluno_id, p_aula_id, p_data)
        AND NOT EXISTS (
          SELECT 1 FROM presencas p2
          WHERE p2.aluno_id = af.aluno_id
            AND p2.aula_id = af.aula_id
            AND p2.data_aula = p_data
        )
    )
  INTO v_ocupacao_atual;

  IF v_ocupacao_atual >= v_capacidade_max THEN
    v_aviso_lotacao := 'Esta turma já está lotada! Capacidade máxima: ' || v_capacidade_max || ' vagas. Deseja forçar o agendamento mesmo assim?';
  END IF;

  -- 3. Validação Complexa do Aluno, pelo plano da aula
  IF p_aluno_id IS NOT NULL THEN
    v_pa := public._plano_da_aula(p_aluno_id, p_aula_id);
    SELECT pa.plano_id INTO v_plano_id FROM planos_aluno pa WHERE pa.id = v_pa;

    IF v_plano_id IS NOT NULL THEN
      SELECT regras_acesso INTO v_plano FROM planos WHERE id = v_plano_id;

      IF v_plano.regras_acesso IS NOT NULL AND jsonb_typeof(v_plano.regras_acesso) = 'array' THEN
        SELECT elem INTO v_regra_area
        FROM jsonb_array_elements(v_plano.regras_acesso) AS elem
        WHERE elem->>'modalidade' = v_mod_area
        LIMIT 1;
      END IF;

      IF v_regra_area IS NULL THEN
        v_aviso_plano := 'Atenção: O plano atual do aluno NÃO permite acesso à área de "' || COALESCE(v_mod_area, 'Desconhecida') || '". Deseja forçar a entrada mesmo assim?';
        v_tem_mod_no_plano := false;
      ELSE
        v_limite_semanal := COALESCE((v_regra_area->>'limite')::int, 0);
        v_is_livre := (v_limite_semanal = 999);

        IF NOT v_is_livre AND NOT EXISTS (
             SELECT 1 FROM alunos_modalidades am
              WHERE am.aluno_id = p_aluno_id AND am.modalidade_id = v_mod_id) THEN
          v_aviso_plano := 'Atenção: O aluno não possui a modalidade "' || v_mod_nome || '" ativa no perfil dele. Deseja forçar?';
          v_tem_mod_no_plano := false;
        ELSIF NOT v_is_livre THEN
          SELECT
            (
              SELECT count(*)
              FROM presencas p
              JOIN agenda ag ON ag.id = p.aula_id
              JOIN modalidades mo ON mo.id = ag.modalidade_id
              WHERE p.aluno_id = p_aluno_id
                AND mo.area = v_mod_area
                AND p.status IN ('agendado', 'presente')
                AND date_trunc('week', p.data_aula::timestamp) = date_trunc('week', p_data::timestamp)
                AND public._plano_da_aula(p_aluno_id, p.aula_id) = v_pa
                AND NOT EXISTS (
                  SELECT 1 FROM feriados f
                  WHERE f.data = p.data_aula AND f.bloqueia_agenda = true
                )
            )
            +
            (
              SELECT count(*)
              FROM agenda_fixa af2
              JOIN agenda ag ON ag.id = af2.aula_id
              JOIN modalidades mo ON mo.id = ag.modalidade_id
              WHERE af2.aluno_id = p_aluno_id
                AND mo.area = v_mod_area
                AND public._plano_da_aula(p_aluno_id, af2.aula_id) = v_pa
                AND NOT EXISTS (
                  SELECT 1 FROM feriados f
                  WHERE f.bloqueia_agenda = true
                    AND f.data >= date_trunc('week', p_data::timestamp)::date
                    AND f.data <= (date_trunc('week', p_data::timestamp) + interval '6 days')::date
                    AND EXTRACT(DOW FROM f.data) = CASE LOWER(ag.dia_semana)
                        WHEN 'domingo'       THEN 0
                        WHEN 'segunda-feira' THEN 1
                        WHEN 'terça-feira'   THEN 2
                        WHEN 'quarta-feira'  THEN 3
                        WHEN 'quinta-feira'  THEN 4
                        WHEN 'sexta-feira'   THEN 5
                        WHEN 'sábado'        THEN 6
                    END
                )
                AND NOT EXISTS (
                  SELECT 1 FROM presencas p3
                  WHERE p3.aluno_id = af2.aluno_id
                    AND p3.aula_id = af2.aula_id
                    AND date_trunc('week', p3.data_aula::timestamp) = date_trunc('week', p_data::timestamp)
                )
            )
          INTO v_uso_semanal;

          IF v_uso_semanal >= v_limite_semanal AND v_limite_semanal > 0 THEN
            v_aviso_plano := 'O aluno já atingiu o limite de ' || v_limite_semanal || 'x aulas na semana para a área de ' || COALESCE(v_mod_area, 'Desconhecida') || '. Deseja agendar assim mesmo?';
          END IF;
        END IF;
      END IF;
    ELSE
      v_aviso_plano := 'Este aluno não possui um plano ativo vinculado. Deseja forçar o agendamento?';
      v_tem_mod_no_plano := false;
    END IF;

    -- ILU-114: o aviso mais importante; substitui os anteriores sobre o plano.
    -- Aqui, a pausa do plano da aula.
    IF public._aula_em_pausa(p_aluno_id, p_aula_id, p_data) THEN
      v_aviso_plano := 'Atenção: o plano deste aluno está pausado nesta data. Deseja agendar assim mesmo?';
    END IF;
  END IF;

  -- 4. Consolida e devolve
  IF v_aviso_plano IS NOT NULL AND v_aviso_lotacao IS NOT NULL THEN
    v_aviso := v_aviso_lotacao || ' ' || v_aviso_plano;
  ELSE
    v_aviso := COALESCE(v_aviso_plano, v_aviso_lotacao);
  END IF;

  RETURN jsonb_build_object(
    'podeAgendarLivremente', (v_aviso IS NULL),
    'avisoCritico', v_aviso,
    'capacidadeMax', v_capacidade_max,
    'ocupacaoAtual', v_ocupacao_atual,
    'limiteSemanal', v_limite_semanal,
    'usoSemanal', v_uso_semanal,
    'isLivre', v_is_livre,
    'modNome', v_mod_nome,
    'temModalidadeNoPlano', v_tem_mod_no_plano
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.listar_aulas_aluno(p_de date DEFAULT NULL::date, p_ate date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_agora    timestamptz := now();
  v_hoje     date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  v_aluno_id bigint := public._aluno_do_login();
  v_principal uuid;
  v_aluno    record;
  v_regras   jsonb;
  v_de       date;
  v_ate      date;
  v_plano    jsonb;
  v_planos   jsonb;
  v_feriados jsonb;
  v_consumo  jsonb;
  v_aulas    jsonb;
BEGIN
  v_principal := public._plano_aluno_principal(v_aluno_id);
  SELECT pa.plano_id, pa.data_inicio AS data_inicio_plano, pa.data_fim AS data_fim_plano,
         pa.pausado_desde AS plano_pausado_desde, p.nome AS plano_nome, p.regras_acesso
    INTO v_aluno
    FROM public.planos_aluno pa
    LEFT JOIN public.planos p ON p.id = pa.plano_id
   WHERE pa.id = v_principal;

  v_regras := CASE WHEN v_aluno.plano_id IS NOT NULL AND jsonb_typeof(v_aluno.regras_acesso) = 'array'
                   THEN v_aluno.regras_acesso ELSE '[]'::jsonb END;
  v_de  := greatest(coalesce(p_de, v_hoje), v_hoje);
  v_ate := least(coalesce(p_ate, v_hoje + 13), v_hoje + 13);

  IF v_aluno.plano_id IS NOT NULL THEN
    v_plano := jsonb_build_object(
      'nome', v_aluno.plano_nome,
      'data_inicio', v_aluno.data_inicio_plano,
      'data_fim', v_aluno.data_fim_plano,
      'bloqueia_a_partir_de', v_aluno.data_fim_plano + 5,
      'pausado_desde', v_aluno.plano_pausado_desde,
      'regras', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                          'area', e.regra->>'modalidade', 'limite', (e.regra->>'limite')::int)), '[]'::jsonb)
                   FROM jsonb_array_elements(v_regras) AS e(regra)));
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'plano_aluno_id', pa.id,
           'nome', p.nome,
           'data_inicio', pa.data_inicio,
           'data_fim', pa.data_fim,
           'bloqueia_a_partir_de', CASE WHEN pa.encerrado_em IS NOT NULL THEN pa.encerrado_em + 1
                                        ELSE pa.data_fim + 5 END,
           'pausado_desde', pa.pausado_desde,
           'encerrado_em', pa.encerrado_em,
           'principal', pa.id = v_principal,
           'regras', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                               'area', e.regra->>'modalidade', 'limite', (e.regra->>'limite')::int)), '[]'::jsonb)
                        FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p.regras_acesso) = 'array'
                                                       THEN p.regras_acesso ELSE '[]'::jsonb END) AS e(regra)))
         ORDER BY pa.created_at, pa.id), '[]'::jsonb)
    INTO v_planos
    FROM public.planos_aluno pa
    JOIN public.planos p ON p.id = pa.plano_id
   WHERE pa.aluno_id = v_aluno_id
     AND (pa.encerrado_em IS NULL OR pa.encerrado_em >= v_hoje);

  SELECT coalesce(jsonb_agg(jsonb_build_object('data', f.data, 'descricao', f.descricao) ORDER BY f.data), '[]'::jsonb)
    INTO v_feriados
    FROM public.feriados f
   WHERE f.data BETWEEN v_de AND v_ate AND f.bloqueia_agenda IS TRUE;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'semana_inicio', s.semana,
           'area', r.regra->>'area',
           'limite', (r.regra->>'limite')::int,
           'uso', public._uso_semanal(v_aluno_id, r.regra->>'area', s.semana, (pl.item->>'plano_aluno_id')::uuid),
           'livre', (r.regra->>'limite')::int = 999,
           'plano_aluno_id', pl.item->'plano_aluno_id',
           'plano_nome', pl.item->'nome')
         ORDER BY s.semana, pl.ordem, r.regra->>'area'), '[]'::jsonb)
    INTO v_consumo
    FROM (SELECT DISTINCT date_trunc('week', g.d)::date AS semana
            FROM generate_series(v_de::timestamp, v_ate::timestamp, interval '1 day') AS g(d)) s
   CROSS JOIN jsonb_array_elements(v_planos) WITH ORDINALITY AS pl(item, ordem)
   CROSS JOIN jsonb_array_elements(pl.item->'regras') AS r(regra);

  WITH dias AS (
    SELECT g.d::date AS d
      FROM generate_series(v_de::timestamp, v_ate::timestamp, interval '1 day') AS g(d)
  ),
  ocorrencias AS (
    SELECT ag.id AS aula_id, dias.d AS data, ag.horario, coalesce(ag.duracao_minutos, 60) AS duracao,
           ag.atividade, m.nome AS modalidade, m.area, ag.professor_id
      FROM public.agenda ag
      JOIN public.modalidades m ON m.id = ag.modalidade_id
     CROSS JOIN dias
     WHERE public._aula_ocorre(ag.id, dias.d)
       AND public._inicio_aula(dias.d, ag.horario) > v_agora
       AND (
             EXISTS (SELECT 1
                       FROM public.alunos_modalidades am
                       JOIN public.planos_aluno pa ON pa.id = am.plano_aluno_id
                       JOIN public.planos p ON p.id = pa.plano_id
                      WHERE am.aluno_id = v_aluno_id
                        AND am.modalidade_id = ag.modalidade_id
                        AND jsonb_typeof(p.regras_acesso) = 'array'
                        AND EXISTS (SELECT 1 FROM jsonb_array_elements(p.regras_acesso) AS r(regra)
                                     WHERE r.regra->>'modalidade' = m.area))
          OR EXISTS (SELECT 1 FROM public.presencas pr
                      WHERE pr.aluno_id = v_aluno_id AND pr.aula_id = ag.id AND pr.data_aula = dias.d)
          OR public._fixo_valido(v_aluno_id, ag.id, dias.d)
       )
  ),
  -- MATERIALIZED: sem isso o Postgres embute a CTE na consulta abaixo e roda
  -- _avaliar_agendamento de novo a cada a.av (~11x por aula).
  avaliadas AS MATERIALIZED (
    SELECT o.*,
           public._inicio_aula(o.data, o.horario) AS inicio,
           public._avaliar_agendamento(v_aluno_id, o.aula_id, o.data, v_agora) AS av
      FROM ocorrencias o
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'aula_id', a.aula_id,
           'data', a.data,
           'horario', left(a.horario::text, 5),
           'inicio', a.inicio,
           'duracao_minutos', a.duracao,
           'atividade', a.atividade,
           'modalidade', a.modalidade,
           'area', a.area,
           'professor', nullif(split_part(btrim(pf.nome), ' ', 1), ''),
           'capacidade', (a.av->>'capacidade')::int,
           'ocupacao', (a.av->>'ocupacao')::int,
           'meu_status', a.av->>'meu_status',
           'pode_agendar', coalesce(a.av->>'meu_status', 'cancelado') = 'cancelado' AND (a.av->>'pode')::boolean,
           'pode_cancelar', coalesce(a.av->>'meu_status' IN ('agendado', 'fixo')
                                     AND v_agora <= a.inicio - interval '1 hour', false),
           'codigo', CASE
               WHEN a.av->>'meu_status' IN ('agendado', 'fixo') AND v_agora > a.inicio - interval '1 hour'
                 THEN 'cancelamento_encerrado'
               WHEN a.av->>'meu_status' IN ('agendado', 'presente', 'fixo', 'falta') THEN NULL
               ELSE a.av->>'codigo' END,
           'motivo', CASE
               WHEN a.av->>'meu_status' IN ('agendado', 'fixo') AND v_agora > a.inicio - interval '1 hour'
                 THEN 'Para cancelar agora, fale com a recepção.'
               WHEN a.av->>'meu_status' IN ('agendado', 'presente', 'fixo', 'falta') THEN NULL
               ELSE a.av->>'motivo' END,
           'plano_aluno_id', a.av->>'plano_aluno_id')
         ORDER BY a.data, a.horario, a.atividade), '[]'::jsonb)
    INTO v_aulas
    FROM avaliadas a
    LEFT JOIN public.professores pf ON pf.id = a.professor_id;

  RETURN jsonb_build_object('hoje', v_hoje, 'plano', v_plano, 'planos', v_planos, 'feriados', v_feriados,
                            'consumo', v_consumo, 'aulas', v_aulas);
END;
$function$;

CREATE OR REPLACE FUNCTION public.fn_gerar_presencas_fixos(p_data date DEFAULT (CURRENT_DATE + 1))
 RETURNS TABLE(geradas integer, puladas_feriado integer)
 LANGUAGE plpgsql
AS $function$
declare
  v_dia_semana text;
  v_geradas int := 0;
  v_puladas_feriado int := 0;
  v_eh_feriado boolean;
begin
  -- Mapa inverso de DIAS_MAPA (calendarioParser.js) — extract(dow) do Postgres
  -- já retorna 0=domingo..6=sábado, mapeado para o texto usado em agenda.dia_semana.
  -- ATENÇÃO: 'sábado' não tem sufixo '-feira' (confirmado via select distinct
  -- dia_semana from agenda). Os dados também têm capitalização inconsistente
  -- ('Segunda-feira' vs 'segunda-feira'), por isso a comparação abaixo usa
  -- lower() em ambos os lados.
  v_dia_semana := (array[
    'domingo','segunda-feira','terça-feira','quarta-feira',
    'quinta-feira','sexta-feira','sábado'
  ])[extract(dow from p_data)::int + 1];

  select exists(
    select 1 from feriados where data = p_data and bloqueia_agenda = true
  ) into v_eh_feriado;

  if v_eh_feriado then
    return query select 0, 1;
    return;
  end if;

  insert into presencas (aluno_id, aula_id, data_aula, status, origem)
  select
    af.aluno_id,
    af.aula_id,
    p_data,
    'agendado',
    'fixo'
  from agenda_fixa af
  join agenda a on a.id = af.aula_id
  join alunos al on al.id = af.aluno_id
  left join public.planos_aluno pa on pa.id = public._plano_da_aula(af.aluno_id, af.aula_id)
  where a.eh_recorrente = true
    and lower(a.dia_semana) = lower(v_dia_semana)
    and a.data_fim is null -- aula ainda ativa
    -- Início e fim do plano da aula; sem plano, sem limite (ILU-127 fase 2).
    and (case when pa.id is null then NULL::date else pa.data_inicio end is null
         or case when pa.id is null then NULL::date else pa.data_inicio end <= p_data)
    and (case when pa.id is null then NULL::date else pa.data_fim end is null
         or case when pa.id is null then NULL::date else pa.data_fim end >= p_data)
    and not public._aula_em_pausa(af.aluno_id, af.aula_id, p_data)
  on conflict (aluno_id, aula_id, data_aula) do nothing;

  get diagnostics v_geradas = row_count;

  return query select v_geradas, 0;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fn_notificar_cancelamento_aviso()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_professor_id uuid;
  v_atividade text;
  v_horario text;
begin
  if (old.status != 'agendado' or new.status != 'cancelado') then
    return new;
  end if;

  select a.professor_id, a.atividade, a.horario
    into v_professor_id, v_atividade, v_horario
  from agenda a
  where a.id = new.aula_id;

  if (v_professor_id is null) then
    return new;
  end if;

  insert into notificacoes_pendentes (professor_id, aula_id, aluno_id, tipo, payload)
  values (
    v_professor_id,
    new.aula_id,
    new.aluno_id,
    'aluno_cancelou_aviso',
    jsonb_build_object(
      'atividade', v_atividade,
      'horario', v_horario,
      'data_aula', new.data_aula,
      'motivo', new.cancelado_motivo
    )
  );

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fn_notificar_remocao_avulso()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_professor_id uuid;
  v_atividade text;
  v_horario text;
begin
  -- Só notifica remoção de quem ainda estava 'agendado' (não notifica
  -- quando o que está sendo limpo já é um registro de 'presente' ou
  -- 'falta' antigo, ex: rotina de limpeza de dados — evita ruído).
  if (old.status != 'agendado') then
    return old;
  end if;

  select a.professor_id, a.atividade, a.horario
    into v_professor_id, v_atividade, v_horario
  from agenda a
  where a.id = old.aula_id;

  if (v_professor_id is null) then
    return old;
  end if;

  insert into notificacoes_pendentes (professor_id, aula_id, aluno_id, tipo, payload)
  values (
    v_professor_id,
    old.aula_id,
    old.aluno_id,
    'agendamento_removido',
    jsonb_build_object(
      'atividade', v_atividade,
      'horario', v_horario,
      'data_aula', old.data_aula,
      'origem', old.origem
    )
  );

  return old;
end;
$function$;

-- 2. Funções novas (ninguém mais as chama).
DROP FUNCTION IF EXISTS public._fixo_previsto(bigint, bigint, date);
DROP FUNCTION IF EXISTS public._aula_fechada(bigint, date);
DROP FUNCTION IF EXISTS public._fechamento_da_aula(bigint, date, boolean);
DROP FUNCTION IF EXISTS public._aula_ocorre_base(bigint, date);

-- 3. Tipo de notificação.
DELETE FROM public.notificacoes_pendentes WHERE tipo = 'agenda_fechada';
ALTER TABLE public.notificacoes_pendentes DROP CONSTRAINT notificacoes_pendentes_tipo_check;
ALTER TABLE public.notificacoes_pendentes ADD CONSTRAINT notificacoes_pendentes_tipo_check
  CHECK (tipo = ANY (ARRAY['horario_alterado'::text, 'aula_cancelada'::text, 'professor_alterado'::text,
                           'aluno_falta'::text, 'aluno_agendado'::text, 'agendamento_removido'::text,
                           'aluno_cancelou_aviso'::text, 'checkin_pendente'::text]));

-- 4. Tabelas e comentário de feriados.
DROP TABLE IF EXISTS public.agenda_fechamento_presencas;
DROP TABLE IF EXISTS public.agenda_fechamentos;
COMMENT ON TABLE public.feriados IS NULL;
