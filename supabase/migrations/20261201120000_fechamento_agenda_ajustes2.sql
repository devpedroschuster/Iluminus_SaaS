-- Fechamento da agenda — ajustes 2 (sobre 20261127120000, 20261127121000 e
-- 20261130120000).
--
-- Esta migration:
--   1. aplicar_fechamento(p_id): a gestão aplica pela tela um fechamento
--      pendente (aplicado_em nulo, ex.: feriado copiado), depois de ver a
--      prévia. Admin; recusa o que já passou. Por cima de _aplicar_fechamento,
--      que trava a linha do fechamento (FOR UPDATE) e não faz nada se já
--      aplicado: duas chamadas seguidas aplicam uma vez só (a segunda devolve
--      zeros).
--   2. _aplicar_fechamento: o aviso agenda_fechada ao professor conta só as
--      presenças ligadas NESTA chamada. Antes contava todas as ligações do
--      fechamento, inclusive as que o reabrir de outro fechamento religou a
--      ele (aviso repetido); professor sem aula desmarcada agora não recebe
--      aviso.
--   3. reabrir_fechamento: só volta quem pode voltar, e devolve quem não
--      voltou (nao_remarcadas, para a gestão). Por linha, nesta ordem de
--      prioridade do motivo: aluna inativa ('Aluna inativa'); plano da aula
--      fora de início/fim/encerramento no dia ('Plano não está ativo nesse
--      dia'; na avulsa, o fim tem a mesma folga de 5 dias do agendamento no
--      app — plano_vencido só a partir de data_fim + 5; no fixo, data_fim
--      estrito); plano da aula pausado no dia ('Plano pausado nesse dia'); e,
--      só para a avulsa (linha que era 'agendado' e não é de origem 'fixo'),
--      cota semanal cheia ('Sem cota na semana': limite da regra do plano da
--      aula para a área, 999 ou sem regra = livre; uso por _uso_semanal, como
--      no agendamento). O fixo — linha criada pelo fechamento ou já gerada
--      pelo job dos fixos (origem 'fixo') — não passa pela cota: é o horário
--      contratado. As linhas são avaliadas uma a uma — primeiro as dos fixos,
--      depois as avulsas em ordem de data_aula, horario — e cada remarcação
--      conta na cota da próxima. A linha criada pelo fechamento é sempre
--      apagada, e a gerada pelo job que não pode voltar também: as regras do
--      dia (_fixo_valido / job) decidem de novo; se não pode voltar, a aluna
--      entra na lista mesmo assim. A avulsa que não volta fica cancelada (em
--      haver), sem ligação. Já começou, reposição usada ou outro fechamento
--      cobrindo: continua como antes (não volta e não entra na lista).
--   4. listar_fechamentos: cada item ganha 'aulas' (aulas distintas por
--      aula_id + data_aula, como a prévia), para a prévia de um pendente na
--      tela dizer "N alunas em M aulas" com o número certo. Pendente: da
--      prévia; aplicado: das ligações.
--
-- Plano: docs/superpowers/plans/2026-11-30-fechamento-agenda-ajustes.md (Task 1)
-- Teste: scripts/sql-tests/fechamento_agenda_ajustes2.sql
-- Down:  supabase/migrations-down/20261201120000_fechamento_agenda_ajustes2.sql

---------------------------------------------------------------------------
-- 1. Cota da semana (interna)
---------------------------------------------------------------------------
-- A aluna já usou a cota da semana da aula nesta data? A regra do
-- agendamento (_avaliar_agendamento): plano da aula, regra da área da
-- modalidade em planos.regras_acesso, limite 999 ou sem regra/sem plano =
-- livre, uso = _uso_semanal da semana (segunda) e do plano; cheia quando
-- uso >= limite.
CREATE FUNCTION public._sem_cota_na_semana(p_aluno_id bigint, p_aula_id bigint, p_data date)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce((
    SELECT public._uso_semanal(p_aluno_id, m.area, date_trunc('week', p_data::timestamp)::date, x.pa)
             >= (r.regra->>'limite')::int
      FROM (SELECT public._plano_da_aula(p_aluno_id, p_aula_id) AS pa) x
      JOIN public.planos_aluno pa ON pa.id = x.pa
      JOIN public.planos p ON p.id = pa.plano_id
      JOIN public.agenda ag ON ag.id = p_aula_id
      JOIN public.modalidades m ON m.id = ag.modalidade_id
     CROSS JOIN LATERAL (
       SELECT e.regra
         FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p.regras_acesso) = 'array'
                                        THEN p.regras_acesso ELSE '[]'::jsonb END) AS e(regra)
        WHERE e.regra->>'modalidade' = m.area
        LIMIT 1) r
     WHERE (r.regra->>'limite')::int IS NOT NULL
       AND (r.regra->>'limite')::int <> 999
  ), false)
$$;

REVOKE ALL ON FUNCTION public._sem_cota_na_semana(bigint, bigint, date) FROM PUBLIC, anon, authenticated, service_role;

---------------------------------------------------------------------------
-- 2. Aplicar: aviso só do que foi desmarcado agora
---------------------------------------------------------------------------
-- _aplicar_fechamento de 20261127121000, com o aviso filtrado pelas
-- presenças ligadas nesta chamada.
-- Aplica o fechamento p_id: desmarca quem estava nas aulas afetadas (a aula
-- em haver), liga cada presença ao fechamento com o status anterior, avisa
-- cada professor uma vez (só das aulas desmarcadas agora; nenhuma, nenhum
-- aviso) e grava aplicado_em. Os gatilhos de notificação por linha ficam
-- mudos (iluminus.fechamento = 'on') e a config volta ao que era no fim.
-- Fechamento já aplicado: não faz nada.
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
  v_ligadas     bigint[];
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
    RETURNING presenca_id, status_anterior
  )
  SELECT count(*) FILTER (WHERE status_anterior = 'agendado'),
         count(*) FILTER (WHERE status_anterior IS NULL),
         coalesce(array_agg(presenca_id), '{}')
    INTO v_canceladas, v_criadas, v_ligadas
    FROM ligadas;

  -- Um aviso por professor (não um por aula x dia), só das ligadas agora.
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
     AND l.presenca_id = ANY (v_ligadas)
     AND ag.professor_id IS NOT NULL
   GROUP BY ag.professor_id;
  GET DIAGNOSTICS v_professores = ROW_COUNT;

  UPDATE public.agenda_fechamentos SET aplicado_em = now() WHERE id = p_id;

  PERFORM set_config('iluminus.fechamento', coalesce(v_config, ''), true);
  RETURN jsonb_build_object('canceladas', v_canceladas, 'criadas', v_criadas, 'professores', v_professores);
END;
$$;

-- Aplica pela tela um fechamento pendente: {canceladas, criadas,
-- professores}; já aplicado devolve zeros.
CREATE FUNCTION public.aplicar_fechamento(p_id bigint)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_data_fim date;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Sem permissão.';
  END IF;
  SELECT f.data_fim INTO v_data_fim FROM public.agenda_fechamentos f WHERE f.id = p_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fechamento não encontrado.';
  END IF;
  IF v_data_fim < (now() AT TIME ZONE 'America/Sao_Paulo')::date THEN
    RAISE EXCEPTION 'Este fechamento já passou.';
  END IF;
  RETURN public._aplicar_fechamento(p_id);
END;
$$;

REVOKE ALL ON FUNCTION public.aplicar_fechamento(bigint) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.aplicar_fechamento(bigint) TO authenticated;

---------------------------------------------------------------------------
-- 3. Reabrir criterioso
---------------------------------------------------------------------------
-- reabrir_fechamento de 20261130120000, com aluna ativa, cota da semana e a
-- lista de quem não voltou.
-- Apaga um fechamento que não passou e desfaz o que ele fez:
-- {remarcadas, removidas, nao_remarcadas}. O fechamento é apagado antes (as
-- ligações vão junto), para o gatilho, _aula_fechada e _uso_semanal só
-- enxergarem os outros. Candidatas: presença ainda cancelada de aula que não
-- começou, que não foi usada numa reposição (reposicao_de_id) e que nenhum
-- outro fechamento cobre (as demais ficam como estão, fora da lista). Cada
-- candidata volta se a aluna está ativa, o plano da aula cobre a data (sem
-- plano, sem limite; avulsa com a folga de 5 dias do app depois do fim) e
-- não está pausado no dia e, só se é avulsa (era 'agendado' e origem não é
-- 'fixo'), ainda há cota na semana. Fixo é a linha criada pelo fechamento
-- ou a gerada pelo job (origem 'fixo'). Avulsa e fixo gerado que voltam:
-- agendado (remarcadas). Criada pelo fechamento: sempre apagada (o fixo
-- volta a ser presumido pelas regras do dia); conta em removidas só se
-- voltou. Fixo gerado que não volta: apagado também. Uma a uma, fixos
-- primeiro e depois as avulsas por data_aula, horario, para cada remarcação
-- contar na cota da próxima. Avulsa que não volta fica cancelada (em
-- haver), sem ligação. Quem não volta entra em nao_remarcadas [{aluno_id,
-- nome, data_aula, horario, atividade, motivo}] (ordem data_aula, horario,
-- nome). A que outro fechamento ainda cobre passa a ser ligada a ele, para
-- reabri-lo depois desfazer também.
CREATE OR REPLACE FUNCTION public.reabrir_fechamento(p_id bigint)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  f            public.agenda_fechamentos%ROWTYPE;
  r            record;
  v_agora      timestamp := now() AT TIME ZONE 'America/Sao_Paulo';
  v_config     text := current_setting('iluminus.fechamento', true);
  v_canceladas bigint[];
  v_criadas    bigint[];
  v_remarcadas int := 0;
  v_removidas  int := 0;
  v_motivo     text;
  v_nao        jsonb := '[]'::jsonb;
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

  -- eh_fixo: a linha criada pelo fechamento (status_anterior nulo) ou a
  -- gerada pelo job dos fixos (origem 'fixo', ligada como 'agendado').
  FOR r IN
    SELECT pr.id, pr.aluno_id, pr.aula_id, pr.data_aula, ag.horario, ag.atividade,
           al.nome_completo, al.ativo,
           pr.id = ANY (v_canceladas) AS era_agendado,
           NOT (pr.id = ANY (v_canceladas)) OR pr.origem IS NOT DISTINCT FROM 'fixo' AS eh_fixo
      FROM public.presencas pr
      JOIN public.agenda ag ON ag.id = pr.aula_id
      JOIN public.alunos al ON al.id = pr.aluno_id
     WHERE pr.id = ANY (v_canceladas || v_criadas)
       AND pr.status = 'cancelado'
       AND (pr.data_aula + ag.horario) > v_agora
       AND NOT EXISTS (SELECT 1 FROM public.presencas x WHERE x.reposicao_de_id = pr.id)
       AND NOT public._aula_fechada(pr.aula_id, pr.data_aula)
     ORDER BY NOT (NOT (pr.id = ANY (v_canceladas)) OR pr.origem IS NOT DISTINCT FROM 'fixo'),
              pr.data_aula, ag.horario, pr.id
  LOOP
    v_motivo := CASE
      WHEN r.ativo IS FALSE THEN 'Aluna inativa'
      -- Avulsa: a mesma folga do agendamento no app (plano_vencido só a
      -- partir de data_fim + 5). Fixo: data_fim estrito.
      WHEN EXISTS (SELECT 1 FROM public.planos_aluno pa
                    WHERE pa.id = public._plano_da_aula(r.aluno_id, r.aula_id)
                      AND (pa.data_inicio > r.data_aula
                           OR pa.encerrado_em < r.data_aula
                           OR CASE WHEN r.eh_fixo THEN pa.data_fim < r.data_aula
                                   ELSE r.data_aula >= pa.data_fim + 5 END))
        THEN 'Plano não está ativo nesse dia'
      WHEN public._aula_em_pausa(r.aluno_id, r.aula_id, r.data_aula) THEN 'Plano pausado nesse dia'
      WHEN NOT r.eh_fixo AND public._sem_cota_na_semana(r.aluno_id, r.aula_id, r.data_aula)
        THEN 'Sem cota na semana'
    END;

    IF v_motivo IS NOT NULL THEN
      v_nao := v_nao || jsonb_build_array(jsonb_build_object(
                 'aluno_id', r.aluno_id,
                 'nome', r.nome_completo,
                 'data_aula', r.data_aula,
                 'horario', left(r.horario::text, 5),
                 'atividade', r.atividade,
                 'motivo', v_motivo));
    END IF;

    IF NOT r.era_agendado OR (r.eh_fixo AND v_motivo IS NOT NULL) THEN
      -- Linha do fixo apagada: as regras do dia (_fixo_valido / job)
      -- decidem de novo. Só conta em removidas se a aula voltou.
      DELETE FROM public.presencas WHERE id = r.id;
      IF v_motivo IS NULL THEN
        v_removidas := v_removidas + 1;
      END IF;
    ELSIF v_motivo IS NULL THEN
      UPDATE public.presencas
         SET status = 'agendado', cancelado_em = NULL, cancelado_motivo = NULL
       WHERE id = r.id;
      v_remarcadas := v_remarcadas + 1;
    END IF;
    -- Avulsa com motivo: fica cancelada (em haver).
  END LOOP;

  INSERT INTO public.agenda_fechamento_presencas (fechamento_id, presenca_id, status_anterior)
  SELECT x.fechamento_id, pr.id, CASE WHEN pr.id = ANY (v_canceladas) THEN 'agendado' END
    FROM public.presencas pr
   CROSS JOIN LATERAL (SELECT public._fechamento_da_aula(pr.aula_id, pr.data_aula) AS fechamento_id) x
   WHERE pr.id = ANY (v_canceladas || v_criadas)
     AND pr.status = 'cancelado'
     AND x.fechamento_id IS NOT NULL
  ON CONFLICT (fechamento_id, presenca_id) DO NOTHING;

  PERFORM set_config('iluminus.fechamento', coalesce(v_config, ''), true);
  RETURN jsonb_build_object(
    'remarcadas', v_remarcadas,
    'removidas', v_removidas,
    'nao_remarcadas', (SELECT coalesce(jsonb_agg(e ORDER BY e->>'data_aula', e->>'horario', e->>'nome'), '[]'::jsonb)
                         FROM jsonb_array_elements(v_nao) AS e));
END;
$$;

---------------------------------------------------------------------------
-- 4. Lista com o número de aulas
---------------------------------------------------------------------------
-- listar_fechamentos de 20261127121000 com 'aulas' em cada item: aulas
-- distintas (aula_id, data_aula), a mesma conta de _previa_fechamento.
-- Pendente: da prévia (que já traz 'aulas'); aplicado: das ligações.
-- CREATE OR REPLACE mantém dono e permissões (só authenticated, admin no
-- corpo).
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
             'aulas', (c.contagem->>'aulas')::int,
             'leads', public._leads_fechamento(f.data_inicio, f.data_fim, f.hora_inicio, f.hora_fim))
           ORDER BY f.data_inicio, f.id), '[]'::jsonb)
      FROM public.agenda_fechamentos f
     CROSS JOIN LATERAL (
       SELECT CASE
                WHEN f.aplicado_em IS NULL
                  THEN public._previa_fechamento(f.data_inicio, f.data_fim, f.hora_inicio, f.hora_fim)
                ELSE (SELECT jsonb_build_object('desmarcacoes', count(*),
                                                'alunas', count(DISTINCT pr.aluno_id),
                                                'aulas', count(DISTINCT (pr.aula_id, pr.data_aula)))
                        FROM public.agenda_fechamento_presencas l
                        JOIN public.presencas pr ON pr.id = l.presenca_id
                       WHERE l.fechamento_id = f.id)
              END AS contagem
     ) c
     WHERE f.data_fim >= coalesce(p_desde, (now() AT TIME ZONE 'America/Sao_Paulo')::date)
  );
END;
$$;
