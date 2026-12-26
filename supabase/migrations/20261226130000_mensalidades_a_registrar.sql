-- Recorrente "a registrar": os meses de plano recorrente sem mensalidade
-- lançada (nem paga, nem em aberto).
--
-- Desde a ILU-116 nenhuma cobrança nasce sozinha, então o mês que a gestão não
-- registrou não tinha linha nenhuma e nada avisava. Aqui ele é CALCULADO:
-- nenhuma função desta migration cria mensalidade nem comissão.
--
-- A regra mora só em _mensalidades_a_registrar. Um mês entra quando:
--   - o aluno (role 'aluno') está ativo e não é bolsista;
--   - o ciclo que vale na data é 'recorrente' e não está cancelado. O
--     vencimento é o "aniversário" do ciclo (data_inicio + k meses) antes de
--     data_fim, e só conta até começar um ciclo mais novo do mesmo plano; no
--     mesmo mês, vale o ciclo de início mais recente (empate: o não
--     finalizado, depois o criado por último);
--   - a data não cai em pausa do plano nem depois de encerrado_em;
--   - não há mensalidade regular/plano_livre do plano com vencimento no mês
--     (o mesmo critério de mês das comissões);
--   - o mês vai de configuracoes_repasse.corte_competencia até o mês atual.
-- Mês dispensado pela gestão volta com dispensada = true.
--
-- Spec:  docs/superpowers/specs/2026-12-26-desativar-aluno-e-recorrente-a-registrar-design.md (4)
-- Teste: scripts/sql-tests/mensalidades_a_registrar.sql
-- Down:  supabase/migrations-down/20261226130000_mensalidades_a_registrar.sql

-- 1. Meses que a gestão decidiu não cobrar.
CREATE TABLE public.mensalidades_dispensadas (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  plano_aluno_id uuid NOT NULL REFERENCES public.planos_aluno(id) ON DELETE CASCADE,
  competencia    date NOT NULL CHECK (extract(day FROM competencia) = 1),
  motivo         text NOT NULL CHECK (btrim(motivo) <> ''),
  dispensado_por uuid,
  created_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (plano_aluno_id, competencia)
);

COMMENT ON TABLE public.mensalidades_dispensadas IS
  'Mês de plano recorrente que a gestão decidiu não cobrar: sai do aviso "a registrar". Não é pagamento e não gera comissão.';

-- Só as funções abaixo leem e gravam.
ALTER TABLE public.mensalidades_dispensadas ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.mensalidades_dispensadas FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.mensalidades_dispensadas TO service_role;

-- 2. A regra.
CREATE FUNCTION public._mensalidades_a_registrar(p_hoje date, p_aluno_id bigint DEFAULT NULL)
RETURNS TABLE(aluno_id bigint, aluno_nome text, telefone text, plano_aluno_id uuid, plano_id integer, plano_nome text,
              competencia date, data_vencimento date, valor numeric, dispensada boolean, dispensa_motivo text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
  WITH lim AS (
    SELECT coalesce((SELECT max(c.corte_competencia) FROM public.configuracoes_repasse c), DATE '2026-11-01') AS ini,
           (date_trunc('month', p_hoje) + interval '1 month')::date AS fim
  ),
  ciclos AS (
    SELECT h.id, h.aluno_id, h.plano_aluno_id, h.plano_id, h.data_inicio, h.data_fim, h.valor_pago,
           h.forma_recebimento, h.status, h.created_at, pa.encerrado_em,
           a.nome_completo, a.telefone AS fone
      FROM public.historico_planos h
      JOIN public.planos_aluno pa ON pa.id = h.plano_aluno_id
      JOIN public.alunos a ON a.id = h.aluno_id
     WHERE h.status IS DISTINCT FROM 'cancelado'
       AND a.role = 'aluno'
       AND coalesce(a.ativo, true)
       AND NOT coalesce(a.bolsista, false)
       AND (p_aluno_id IS NULL OR h.aluno_id = p_aluno_id)
  ),
  aniversarios AS (
    SELECT c.*, v.venc, date_trunc('month', v.venc)::date AS mes
      FROM ciclos c
      CROSS JOIN lim
      CROSS JOIN LATERAL generate_series(
        0,
        (extract(year FROM lim.fim)::int * 12 + extract(month FROM lim.fim)::int)
          - (extract(year FROM c.data_inicio)::int * 12 + extract(month FROM c.data_inicio)::int)) AS g(k)
      CROSS JOIN LATERAL (SELECT (c.data_inicio + make_interval(months => g.k))::date AS venc) v
     WHERE v.venc >= lim.ini AND v.venc < lim.fim
       AND (g.k = 0 OR c.data_fim IS NULL OR v.venc < c.data_fim)
       -- Renovado antes do fim: daí em diante quem conta é o ciclo novo.
       AND NOT EXISTS (SELECT 1 FROM ciclos n
                        WHERE n.plano_aluno_id = c.plano_aluno_id
                          AND n.data_inicio > c.data_inicio AND n.data_inicio <= v.venc)
  ),
  vigentes AS (
    SELECT DISTINCT ON (an.plano_aluno_id, an.mes) an.*
      FROM aniversarios an
     ORDER BY an.plano_aluno_id, an.mes, an.data_inicio DESC, (an.status = 'finalizado'), an.created_at DESC, an.id
  )
  SELECT vg.aluno_id, vg.nome_completo::text, vg.fone::text, vg.plano_aluno_id, vg.plano_id, p.nome::text,
         vg.mes, vg.venc, coalesce(vg.valor_pago, p.preco)::numeric, md.id IS NOT NULL, md.motivo
    FROM vigentes vg
    LEFT JOIN public.planos p ON p.id = vg.plano_id
    LEFT JOIN public.mensalidades_dispensadas md
           ON md.plano_aluno_id = vg.plano_aluno_id AND md.competencia = vg.mes
   WHERE vg.forma_recebimento = 'recorrente'
     AND (vg.encerrado_em IS NULL OR vg.venc <= vg.encerrado_em)
     AND NOT public._plano_em_pausa(vg.plano_aluno_id, vg.venc)
     AND NOT EXISTS (SELECT 1 FROM public.mensalidades m
                      WHERE m.aluno_id = vg.aluno_id
                        AND m.tipo_aula IN ('regular', 'plano_livre')
                        AND (m.plano_aluno_id = vg.plano_aluno_id OR m.plano_aluno_id IS NULL)
                        AND m.data_vencimento >= vg.mes
                        AND m.data_vencimento < (vg.mes + interval '1 month')::date)
   ORDER BY vg.venc, vg.nome_completo, vg.plano_aluno_id;
$$;

-- 3. Portas da gestão.
CREATE FUNCTION public.listar_mensalidades_a_registrar(p_aluno_id bigint DEFAULT NULL)
RETURNS TABLE(aluno_id bigint, aluno_nome text, telefone text, plano_aluno_id uuid, plano_id integer, plano_nome text,
              competencia date, data_vencimento date, valor numeric, dispensada boolean, dispensa_motivo text)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  IF NOT coalesce(auth.role() = 'service_role' OR public.is_admin(), false) THEN
    RAISE EXCEPTION 'Usuário sem permissão para ver as mensalidades a registrar.';
  END IF;
  RETURN QUERY
  SELECT * FROM public._mensalidades_a_registrar((now() AT TIME ZONE 'America/Sao_Paulo')::date, p_aluno_id);
END;
$$;

CREATE FUNCTION public.dispensar_mensalidade(p_plano_aluno_id uuid, p_competencia date, p_motivo text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_mes   date := date_trunc('month', p_competencia)::date;
  v_aluno bigint;
BEGIN
  IF NOT coalesce(auth.role() = 'service_role' OR public.is_admin(), false) THEN
    RAISE EXCEPTION 'Usuário sem permissão para dispensar mensalidade.';
  END IF;
  IF coalesce(btrim(p_motivo), '') = '' THEN
    RAISE EXCEPTION 'Informe o motivo da dispensa.';
  END IF;

  SELECT pa.aluno_id INTO v_aluno FROM planos_aluno pa WHERE pa.id = p_plano_aluno_id;
  IF NOT EXISTS (
    SELECT 1 FROM public._mensalidades_a_registrar((now() AT TIME ZONE 'America/Sao_Paulo')::date, v_aluno) r
     WHERE v_aluno IS NOT NULL AND r.plano_aluno_id = p_plano_aluno_id AND r.competencia = v_mes
  ) THEN
    RAISE EXCEPTION 'Este mês não está mais a registrar. Atualize a tela.';
  END IF;

  INSERT INTO mensalidades_dispensadas (plano_aluno_id, competencia, motivo, dispensado_por)
  VALUES (p_plano_aluno_id, v_mes, btrim(p_motivo), auth.uid())
  ON CONFLICT ON CONSTRAINT mensalidades_dispensadas_plano_aluno_id_competencia_key DO NOTHING;
END;
$$;

CREATE FUNCTION public.desfazer_dispensa_mensalidade(p_plano_aluno_id uuid, p_competencia date)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  IF NOT coalesce(auth.role() = 'service_role' OR public.is_admin(), false) THEN
    RAISE EXCEPTION 'Usuário sem permissão para dispensar mensalidade.';
  END IF;
  DELETE FROM mensalidades_dispensadas md
   WHERE md.plano_aluno_id = p_plano_aluno_id
     AND md.competencia = date_trunc('month', p_competencia)::date;
END;
$$;

REVOKE ALL ON FUNCTION public._mensalidades_a_registrar(date, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.listar_mensalidades_a_registrar(bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dispensar_mensalidade(uuid, date, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.desfazer_dispensa_mensalidade(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._mensalidades_a_registrar(date, bigint) TO service_role;
GRANT EXECUTE ON FUNCTION public.listar_mensalidades_a_registrar(bigint) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.dispensar_mensalidade(uuid, date, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.desfazer_dispensa_mensalidade(uuid, date) TO authenticated, service_role;
