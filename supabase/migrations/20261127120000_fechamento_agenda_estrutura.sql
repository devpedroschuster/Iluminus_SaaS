-- Fechamento da agenda — estrutura (migration 1 de 2).
--
-- O admin fecha a agenda por um dia, um período ou uma faixa de horas
-- (agenda_fechamentos). Uma ocorrência de aula está "fechada" quando ocorre
-- na data (_aula_ocorre_base) e a data está no período e, se o fechamento tem
-- faixa, o horário da aula se sobrepõe a ela (horario < hora_fim e
-- horario + duracao_minutos (padrão 60) > hora_inicio). _aula_fechada entra
-- no lugar de toda checagem de feriado do banco; os feriados são copiados
-- para agenda_fechamentos (os passados já como aplicados).
--
-- Esta migration:
--   1. tabelas agenda_fechamentos e agenda_fechamento_presencas (ligação
--      fechamento -> presença, com o status anterior, para reabrir saber o
--      que desfazer);
--   2. _aula_ocorre_base (o _aula_ocorre de antes, sem feriado),
--      _fechamento_da_aula, _aula_fechada; _aula_ocorre passa a ser
--      base AND NOT fechada (mesma assinatura: _fixo_valido,
--      listar_aulas_aluno e agendar_aula continuam iguais);
--   3. _fixo_previsto (fixo que a geração diária criaria naquele dia);
--   4. _uso_semanal (as duas), verificar_disponibilidade_v2 e
--      listar_aulas_aluno: feriados -> _aula_fechada;
--   5. fn_gerar_presencas_fixos: não pula mais o dia de feriado; não gera
--      agendado em aula fechada e, em fechamento aplicado, grava a aula em
--      haver (cancelado) ligada ao fechamento;
--   6. gatilho trg_presencas_aula_fechada (nada grava 'agendado' em aula
--      fechada) e os gatilhos de notificação mudos com
--      iluminus.fechamento = 'on';
--   7. tipo de notificação 'agenda_fechada'; cópia dos feriados.
--
-- As RPCs que criam/reabrem/aplicam fechamentos vêm na migration 2.
--
-- Os corpos trocados partem do pg_get_functiondef de produção (igual ao
-- staging em 2026-11-27). CREATE OR REPLACE mantém dono e permissões.
--
-- Plano: docs/superpowers/plans/2026-11-27-fechamento-agenda.md (Task 1)
-- Teste: scripts/sql-tests/fechamento_agenda_estrutura.sql
-- Down:  supabase/migrations-down/20261127120000_fechamento_agenda_estrutura.sql

---------------------------------------------------------------------------
-- 1. Tabelas
---------------------------------------------------------------------------
CREATE TABLE public.agenda_fechamentos (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  data_inicio date NOT NULL,
  data_fim    date NOT NULL,
  hora_inicio time,
  hora_fim    time,
  motivo      text NOT NULL,
  origem      text NOT NULL DEFAULT 'manual'
              CHECK (origem IN ('manual', 'feriado', 'feriado_nacional')),
  aplicado_em timestamptz,
  criado_por  uuid DEFAULT auth.uid(),
  criado_em   timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT agenda_fechamentos_periodo_check CHECK (data_fim >= data_inicio),
  CONSTRAINT agenda_fechamentos_faixa_completa_check CHECK ((hora_inicio IS NULL) = (hora_fim IS NULL)),
  CONSTRAINT agenda_fechamentos_faixa_check CHECK (hora_fim IS NULL OR hora_fim > hora_inicio),
  CONSTRAINT agenda_fechamentos_motivo_check CHECK (length(btrim(motivo)) > 0)
);

COMMENT ON TABLE public.agenda_fechamentos IS
  'Agenda fechada por dia, período ou faixa de horas (substitui feriados). Escrita só pelas RPCs de fechamento.';
COMMENT ON COLUMN public.agenda_fechamentos.hora_inicio IS
  'Faixa de horas (com hora_fim), a mesma em todos os dias do período. NULL = dia inteiro.';
COMMENT ON COLUMN public.agenda_fechamentos.aplicado_em IS
  'Quando quem estava nas aulas afetadas foi desmarcado. NULL = só bloqueia agendar (feriado copiado ainda não aplicado).';

ALTER TABLE public.agenda_fechamentos ENABLE ROW LEVEL SECURITY;
CREATE POLICY agenda_fechamentos_select_autenticados ON public.agenda_fechamentos
  FOR SELECT TO authenticated USING (true);
REVOKE ALL ON TABLE public.agenda_fechamentos FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.agenda_fechamentos TO authenticated;
GRANT ALL ON TABLE public.agenda_fechamentos TO service_role;

CREATE TABLE public.agenda_fechamento_presencas (
  fechamento_id   bigint NOT NULL REFERENCES public.agenda_fechamentos (id) ON DELETE CASCADE,
  presenca_id     bigint NOT NULL REFERENCES public.presencas (id) ON DELETE CASCADE,
  status_anterior text CHECK (status_anterior IS NULL OR status_anterior = 'agendado'),
  PRIMARY KEY (fechamento_id, presenca_id)
);
CREATE INDEX agenda_fechamento_presencas_presenca_idx ON public.agenda_fechamento_presencas (presenca_id);

COMMENT ON TABLE public.agenda_fechamento_presencas IS
  'Presenças mexidas por um fechamento. status_anterior NULL = linha criada pelo fechamento (fixo); ''agendado'' = linha que existia e foi cancelada.';

ALTER TABLE public.agenda_fechamento_presencas ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.agenda_fechamento_presencas FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.agenda_fechamento_presencas TO service_role;

---------------------------------------------------------------------------
-- 2. Ocorrência e fechamento de uma aula
---------------------------------------------------------------------------
-- O _aula_ocorre de 20261009220000 sem a checagem de feriado.
CREATE FUNCTION public._aula_ocorre_base(p_aula_id bigint, p_data date)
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
             (ag.eh_recorrente IS NOT FALSE AND lower(ag.dia_semana) = public._dia_semana_pt(p_data))
          OR (ag.eh_recorrente IS FALSE AND ag.data_especifica = p_data)
       )
  )
$$;

-- Menor id de fechamento que cobre a ocorrência (aula, data), ou NULL. Com
-- p_so_aplicados, só fechamentos já aplicados. O fim da aula é comparado como
-- interval para uma aula perto da meia-noite não "dar a volta".
-- O CASE só olha se a aula ocorre quando algum fechamento cobre o horário.
CREATE FUNCTION public._fechamento_da_aula(p_aula_id bigint, p_data date, p_so_aplicados boolean DEFAULT false)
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

CREATE FUNCTION public._aula_fechada(p_aula_id bigint, p_data date)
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

---------------------------------------------------------------------------
-- 3. Fixo previsto: o fixo que a geração diária criaria (sem olhar fechamento)
---------------------------------------------------------------------------
-- Aluna na turma fixa, ativa, plano da aula começado e não terminado (sem
-- plano, sem limite, como fn_gerar_presencas_fixos), fora de pausa, aula
-- ocorre no dia e ainda sem linha em presencas.
CREATE FUNCTION public._fixo_previsto(p_aluno_id bigint, p_aula_id bigint, p_data date)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path TO ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.agenda_fixa af
      JOIN public.alunos al ON al.id = af.aluno_id
      LEFT JOIN public.planos_aluno pa ON pa.id = public._plano_da_aula(p_aluno_id, p_aula_id)
     WHERE af.aluno_id = p_aluno_id
       AND af.aula_id = p_aula_id
       AND al.ativo IS NOT FALSE
       AND (pa.data_inicio IS NULL OR pa.data_inicio <= p_data)
       AND (pa.data_fim IS NULL OR pa.data_fim >= p_data)
       AND NOT public._aula_em_pausa(p_aluno_id, p_aula_id, p_data)
       AND public._aula_ocorre_base(p_aula_id, p_data)
       AND NOT EXISTS (SELECT 1 FROM public.presencas pr
                        WHERE pr.aluno_id = p_aluno_id AND pr.aula_id = p_aula_id
                          AND pr.data_aula = p_data)
  )
$$;

REVOKE ALL ON FUNCTION public._aula_ocorre_base(bigint, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._fechamento_da_aula(bigint, date, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._aula_fechada(bigint, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._fixo_previsto(bigint, bigint, date) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._aula_ocorre_base(bigint, date) TO service_role;
GRANT EXECUTE ON FUNCTION public._fechamento_da_aula(bigint, date, boolean) TO service_role;
GRANT EXECUTE ON FUNCTION public._aula_fechada(bigint, date) TO service_role;
GRANT EXECUTE ON FUNCTION public._fixo_previsto(bigint, bigint, date) TO service_role;

---------------------------------------------------------------------------
-- 4. Uso semanal, verificação do admin e lista do app
---------------------------------------------------------------------------
-- _uso_semanal (aluno todo) de 20261119130000: feriado -> _aula_fechada.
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
        AND NOT public._aula_fechada(pr.aula_id, pr.data_aula))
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

-- _uso_semanal por plano de 20261119130000: feriado -> _aula_fechada.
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
        AND NOT public._aula_fechada(pr.aula_id, pr.data_aula)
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

-- verificar_disponibilidade_v2 de 20261119131000: feriado -> _aula_fechada
-- (no bloco de fixos, na data do dia da turma naquela semana) e a resposta
-- ganha "fechada"; aula fechada não agenda livremente e o aviso dela
-- substitui os outros.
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
  v_fechada boolean := false;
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
  v_fechada := public._aula_fechada(p_aula_id, p_data);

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
                AND NOT public._aula_fechada(p.aula_id, p.data_aula)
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
                -- o dia da turma naquela semana (segunda = início da semana)
                AND NOT public._aula_fechada(
                      af2.aula_id,
                      date_trunc('week', p_data::timestamp)::date + ((CASE LOWER(ag.dia_semana)
                        WHEN 'domingo'       THEN 0
                        WHEN 'segunda-feira' THEN 1
                        WHEN 'terça-feira'   THEN 2
                        WHEN 'quarta-feira'  THEN 3
                        WHEN 'quinta-feira'  THEN 4
                        WHEN 'sexta-feira'   THEN 5
                        WHEN 'sábado'        THEN 6
                      END + 6) % 7))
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

  -- Agenda fechada: substitui todos os outros avisos.
  IF v_fechada THEN
    v_aviso := 'A agenda está fechada nesta data.';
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
    'temModalidadeNoPlano', v_tem_mod_no_plano,
    'fechada', v_fechada
  );
END;
$function$;

-- listar_aulas_aluno de 20261119130000: "feriados" passa a ser um item
-- {data, descricao} por dia coberto por fechamento sem faixa (descricao =
-- motivo do de menor id). A faixa de horas some da lista pelo _aula_ocorre.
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

  -- Um item por dia fechado o dia inteiro (fechamento sem faixa de horas).
  SELECT coalesce(jsonb_agg(jsonb_build_object('data', x.d, 'descricao', x.motivo) ORDER BY x.d), '[]'::jsonb)
    INTO v_feriados
    FROM (SELECT DISTINCT ON (g.d::date) g.d::date AS d, f.motivo
            FROM generate_series(v_de::timestamp, v_ate::timestamp, interval '1 day') AS g(d)
            JOIN public.agenda_fechamentos f
              ON g.d::date BETWEEN f.data_inicio AND f.data_fim
             AND f.hora_inicio IS NULL
           ORDER BY g.d::date, f.id) x;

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

---------------------------------------------------------------------------
-- 5. Geração diária dos fixos
---------------------------------------------------------------------------
-- fn_gerar_presencas_fixos de 20261125120000: sai o "pula o dia se feriado".
-- Não gera agendado em aula fechada (aplicado ou não); em fechamento
-- aplicado, grava o fixo previsto como cancelado (aula em haver) ligado ao
-- fechamento. puladas_feriado = quantas foram gravadas assim.
CREATE OR REPLACE FUNCTION public.fn_gerar_presencas_fixos(p_data date DEFAULT (CURRENT_DATE + 1))
 RETURNS TABLE(geradas integer, puladas_feriado integer)
 LANGUAGE plpgsql
AS $function$
declare
  v_dia_semana text;
  v_geradas int := 0;
  v_puladas_feriado int := 0;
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
    -- Agenda fechada (fechamento aplicado ou não): não gera agendado.
    and not public._aula_fechada(af.aula_id, p_data)
  on conflict (aluno_id, aula_id, data_aula) do nothing;

  get diagnostics v_geradas = row_count;

  -- Fechamento aplicado: o fixo previsto vira aula em haver, ligada ao
  -- fechamento (status_anterior NULL = linha criada pelo fechamento).
  with alvo as materialized (
    select x.aluno_id, x.aula_id, x.fechamento_id
      from (select af.aluno_id, af.aula_id,
                   public._fechamento_da_aula(af.aula_id, p_data, true) as fechamento_id
              from agenda_fixa af
             where exists (select 1 from public.agenda_fechamentos f
                            where p_data between f.data_inicio and f.data_fim
                              and f.aplicado_em is not null)) x
     where x.fechamento_id is not null
       and public._fixo_previsto(x.aluno_id, x.aula_id, p_data)
  ),
  novas as (
    insert into presencas (aluno_id, aula_id, data_aula, status, origem, cancelado_em, cancelado_motivo)
    select a.aluno_id, a.aula_id, p_data, 'cancelado', 'fixo', now(), 'Agenda fechada: ' || f.motivo
      from alvo a
      join public.agenda_fechamentos f on f.id = a.fechamento_id
    on conflict (aluno_id, aula_id, data_aula) do nothing
    returning id, aluno_id, aula_id
  )
  insert into public.agenda_fechamento_presencas (fechamento_id, presenca_id, status_anterior)
  select a.fechamento_id, n.id, null
    from novas n
    join alvo a on a.aluno_id = n.aluno_id and a.aula_id = n.aula_id
  on conflict do nothing;

  get diagnostics v_puladas_feriado = row_count;

  return query select v_geradas, v_puladas_feriado;
end;
$function$;

---------------------------------------------------------------------------
-- 6. Gatilhos em presencas
---------------------------------------------------------------------------
-- Nada grava 'agendado' numa aula fechada, por qualquer caminho (app,
-- admin, RPC). SECURITY DEFINER: quem grava pela API não executa as
-- funções internas.
CREATE FUNCTION public.fn_presencas_aula_fechada()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO ''
AS $$
BEGIN
  IF NEW.status = 'agendado' THEN
    IF TG_OP = 'INSERT' OR OLD.status <> 'agendado' THEN
      IF public._aula_fechada(NEW.aula_id, NEW.data_aula) THEN
        RAISE EXCEPTION 'A agenda está fechada nesta data.' USING ERRCODE = 'P0001';
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_presencas_aula_fechada
  BEFORE INSERT OR UPDATE OF status ON public.presencas
  FOR EACH ROW EXECUTE FUNCTION public.fn_presencas_aula_fechada();

-- Gatilhos de notificação por linha (baseline / ILU-97): mudos enquanto as
-- RPCs de fechamento desmarcam/remarcam (iluminus.fechamento = 'on'); o
-- professor recebe um aviso 'agenda_fechada' por fechamento.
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
  if current_setting('iluminus.fechamento', true) = 'on' then return new; end if;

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
  if current_setting('iluminus.fechamento', true) = 'on' then return old; end if;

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

---------------------------------------------------------------------------
-- 7. Tipo de notificação e cópia dos feriados
---------------------------------------------------------------------------
ALTER TABLE public.notificacoes_pendentes DROP CONSTRAINT notificacoes_pendentes_tipo_check;
ALTER TABLE public.notificacoes_pendentes ADD CONSTRAINT notificacoes_pendentes_tipo_check
  CHECK (tipo = ANY (ARRAY['horario_alterado'::text, 'aula_cancelada'::text, 'professor_alterado'::text,
                           'aluno_falta'::text, 'aluno_agendado'::text, 'agendamento_removido'::text,
                           'aluno_cancelou_aviso'::text, 'checkin_pendente'::text, 'agenda_fechada'::text]));

-- Feriados passados entram já aplicados (não aparecem como pendentes); os de
-- hoje em diante bloqueiam agendar, mas só desmarcam alguém quando
-- aplicar_fechamentos_pendentes rodar (migration 2).
INSERT INTO public.agenda_fechamentos (data_inicio, data_fim, motivo, origem, aplicado_em)
SELECT f.data, f.data, coalesce(nullif(btrim(f.descricao), ''), 'Feriado'), 'feriado',
       CASE WHEN f.data < (now() AT TIME ZONE 'America/Sao_Paulo')::date THEN now() END
  FROM public.feriados f
 WHERE f.bloqueia_agenda IS TRUE
 ORDER BY f.data;

COMMENT ON TABLE public.feriados IS 'Substituída por agenda_fechamentos (2026-11-27). Não usar; remover numa limpeza.';
