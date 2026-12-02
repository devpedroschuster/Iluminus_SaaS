-- Desfaz 20261202120000_ilu123_repasses_pendencias.sql (ILU-123).
-- Volta às definições anteriores (as de produção em 2026-12-02). Não mexe
-- em dados.

DROP TRIGGER IF EXISTS trg_comissao_mes_fechado ON public.repasses_lancamentos;
DROP FUNCTION IF EXISTS public._trg_comissao_mes_fechado();

ALTER TABLE public.configuracoes_repasse DROP CONSTRAINT IF EXISTS configuracoes_repasse_corte_dia_1;

DROP FUNCTION IF EXISTS public.listar_comissoes_da_mensalidade(bigint);
CREATE FUNCTION public.listar_comissoes_da_mensalidade(p_mensalidade_id bigint)
 RETURNS TABLE(id uuid, professor_id uuid, professor_nome text, modalidade text, tipo_aula text, valor numeric, data_referencia date, do_lote boolean, mes_fechado boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT (coalesce(auth.role(), '') = 'service_role' OR public.is_admin()) THEN
    RAISE EXCEPTION 'Usuário sem permissão para alterar lançamentos.';
  END IF;

  RETURN QUERY
  SELECT r.id, r.professor_id, p.nome::text, r.modalidade, r.tipo_aula, r.valor, r.data_referencia, e.do_lote,
         EXISTS (SELECT 1 FROM public.fechamento_comissoes fc
                  WHERE fc.professor_id = r.professor_id
                    AND fc.mes_referencia = date_trunc('month', r.data_referencia)::date)
    FROM public._comissoes_elegiveis(p_mensalidade_id) e
    JOIN public.repasses_lancamentos r ON r.id = e.id
    LEFT JOIN public.professores p ON p.id = r.professor_id
   ORDER BY e.do_lote, p.nome, r.modalidade;
END;
$function$;

REVOKE ALL ON FUNCTION public.listar_comissoes_da_mensalidade(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.listar_comissoes_da_mensalidade(bigint) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.fechar_comissao_mes(p_professor_id uuid, p_mes_referencia date)
 RETURNS TABLE(professor_id uuid, mes_referencia date, valor_total numeric, fechado_em timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_valor_total   numeric;
  v_fechado_em    timestamptz;
  v_ja_fechado    boolean;
  v_lock_key      bigint;
BEGIN
  IF p_professor_id IS NULL OR p_mes_referencia IS NULL THEN
    RAISE EXCEPTION 'Parâmetros obrigatórios ausentes (professor_id, mes_referencia).';
  END IF;

  -- ── Autorização ────────────────────────────────────────────────────────
  -- Quem é admin é definido em `alunos.role = 'admin'`, vinculado ao usuário
  -- autenticado via `alunos.auth_id`.
  IF NOT (
    coalesce(auth.role(), '') = 'service_role'
    OR EXISTS (
      SELECT 1
      FROM alunos a
      WHERE a.auth_id = auth.uid()
        AND a.role = 'admin'
    )
  ) THEN
    RAISE EXCEPTION 'Usuário sem permissão para fechar comissões.';
  END IF;

  -- ── Lock por (professor, mês) ───────────────────────────────────────────
  -- Serializa chamadas concorrentes para o MESMO professor+mês, evitando que
  -- duas requisições de fechamento simultâneas leiam o mesmo total "estale"
  -- e gravem resultados inconsistentes. Chamadas para professores/meses
  -- diferentes não se bloqueiam entre si.
  v_lock_key := hashtextextended(
    p_professor_id::text || '|' || p_mes_referencia::text,
    0
  );
  PERFORM pg_advisory_xact_lock(v_lock_key);

  -- ── Bloqueia re-fechamento silencioso ───────────────────────────────────
  SELECT EXISTS (
    SELECT 1
    FROM fechamento_comissoes fc
    WHERE fc.professor_id = p_professor_id
      AND fc.mes_referencia = p_mes_referencia
  ) INTO v_ja_fechado;

  IF v_ja_fechado THEN
    RAISE EXCEPTION 'Este mês já foi fechado para este professor. Reabra o mês explicitamente antes de fechar novamente.'
      USING ERRCODE = 'P0001';
  END IF;

  -- ── Recalcula o total a partir dos lançamentos reais (nunca do client) ──
  -- Considera todos os lançamentos do professor cujo mês de referência
  -- (primeiro dia do mês) corresponde ao mês sendo fechado.
  SELECT COALESCE(SUM(rl.valor), 0)
  INTO v_valor_total
  FROM repasses_lancamentos rl
  WHERE rl.professor_id = p_professor_id
    AND date_trunc('month', rl.data_referencia)::date = date_trunc('month', p_mes_referencia)::date;

  v_fechado_em := now();

  -- FIX (ILU-12): `data_pagamento`, não `fechado_em` — coluna real da tabela.
  INSERT INTO fechamento_comissoes (professor_id, mes_referencia, valor_total, data_pagamento)
  VALUES (p_professor_id, date_trunc('month', p_mes_referencia)::date, v_valor_total, v_fechado_em);

  RETURN QUERY
  SELECT p_professor_id, date_trunc('month', p_mes_referencia)::date, v_valor_total, v_fechado_em;
END;
$function$;

CREATE OR REPLACE FUNCTION public.excluir_comissao(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_linha       record;
  v_mes         date;
  v_modalidade  uuid;
  v_competencia date;
BEGIN
  IF NOT (coalesce(auth.role(), '') = 'service_role' OR public.is_admin()) THEN
    RAISE EXCEPTION 'Usuário sem permissão para alterar lançamentos.';
  END IF;

  SELECT r.id, r.aluno_id, r.professor_id, r.tipo_aula, r.modalidade, r.modalidade_id, r.competencia, r.data_referencia,
         r.mensalidade_id
    INTO v_linha
    FROM repasses_lancamentos r
   WHERE r.id = p_id
     FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Lançamento não encontrado.';
  END IF;

  -- Mês fechado para o professor nunca recebe escrita (spec 3.5).
  v_mes := date_trunc('month', v_linha.data_referencia)::date;
  IF EXISTS (SELECT 1 FROM fechamento_comissoes fc
              WHERE fc.professor_id = v_linha.professor_id
                AND fc.mes_referencia >= v_mes
                AND fc.mes_referencia < (v_mes + interval '1 month')::date) THEN
    RAISE EXCEPTION 'Não é possível excluir: o mês deste lançamento já foi fechado.';
  END IF;

  -- Comissão de mensalidade de aluno: a marca impede a apuração de recriá-la.
  -- O mês é aquele em que a apuração conta a linha como já existente
  -- (_mes_da_comissao): a competência; linha antiga ligada a uma cobrança
  -- mensal, o mês do vencimento dela; senão o de data_referencia. Linha
  -- antiga (sem modalidade_id): a modalidade de mesmo nome hoje; sem
  -- modalidade com esse nome, não marca.
  IF v_linha.tipo_aula IN ('regular', 'plano_livre') AND v_linha.aluno_id IS NOT NULL THEN
    v_modalidade := coalesce(v_linha.modalidade_id,
                             (SELECT mo.id FROM modalidades mo WHERE mo.nome = v_linha.modalidade));
    v_competencia := public._mes_da_comissao(v_linha.competencia, v_linha.mensalidade_id, v_linha.data_referencia);
    IF v_modalidade IS NOT NULL AND v_competencia IS NOT NULL THEN
      INSERT INTO repasses_removidos (aluno_id, modalidade_id, competencia, removido_por)
      VALUES (v_linha.aluno_id, v_modalidade, v_competencia, auth.uid())
      ON CONFLICT (aluno_id, modalidade_id, competencia) DO NOTHING;
    END IF;
  END IF;

  DELETE FROM repasses_lancamentos r WHERE r.id = p_id;
END;
$function$;

DROP FUNCTION IF EXISTS public._lock_comissao_mes(uuid, date);
