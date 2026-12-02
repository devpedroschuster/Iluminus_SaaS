-- ILU-123: pendências menores dos repasses (comissão por mês de referência).
--
-- 1. `configuracoes_repasse.corte_competencia` só aceita o dia 1º:
--    `_mes_entrada_repasse` usa o valor cru no greatest().
-- 2. `listar_comissoes_da_mensalidade` devolve também a `competencia`: no
--    diálogo de Reverter/Excluir, meses de uma integral empurrados para o
--    mesmo mês de entrada pareciam duplicados.
-- 3. Corrida com o fechamento do mês: `fechar_comissao_mes` serializa por
--    advisory lock (professor + mês), mas `excluir_comissao` e a apuração
--    checavam "mês fechado" sem o mesmo lock. Agora:
--    - `_lock_comissao_mes` é a chave única do lock (mês normalizado ao 1º);
--      `fechar_comissao_mes` passa a usá-la (mesma chave de antes: a tela
--      manda sempre 'AAAA-MM-01').
--    - `excluir_comissao` pega o lock antes de checar o fechamento.
--    - Um gatilho BEFORE INSERT em `repasses_lancamentos`, só para
--      regular/plano_livre (as linhas da apuração), pega o lock e recusa a
--      linha se o mês de entrada já foi fechado. A apuração já escolhe o
--      primeiro mês aberto (`_mes_entrada_repasse`); o gatilho só pega a
--      corrida com um fechamento simultâneo, e a apuração diária seguinte
--      grava a linha no mês aberto seguinte. Avulsa/experimental não mudam.

-- ── 1. CHECK do corte ────────────────────────────────────────────────────
ALTER TABLE public.configuracoes_repasse
  ADD CONSTRAINT configuracoes_repasse_corte_dia_1
  CHECK (corte_competencia IS NULL OR extract(day FROM corte_competencia) = 1);

-- ── 2. Competência no diálogo de Reverter/Excluir ────────────────────────
-- Mudou o RETURNS TABLE: precisa recriar.
DROP FUNCTION public.listar_comissoes_da_mensalidade(bigint);

CREATE FUNCTION public.listar_comissoes_da_mensalidade(p_mensalidade_id bigint)
 RETURNS TABLE(id uuid, professor_id uuid, professor_nome text, modalidade text, tipo_aula text, valor numeric,
               data_referencia date, do_lote boolean, mes_fechado boolean, competencia date)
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
                    AND fc.mes_referencia = date_trunc('month', r.data_referencia)::date),
         r.competencia
    FROM public._comissoes_elegiveis(p_mensalidade_id) e
    JOIN public.repasses_lancamentos r ON r.id = e.id
    LEFT JOIN public.professores p ON p.id = r.professor_id
   ORDER BY e.do_lote, p.nome, r.modalidade, r.competencia;
END;
$function$;

REVOKE ALL ON FUNCTION public.listar_comissoes_da_mensalidade(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.listar_comissoes_da_mensalidade(bigint) TO authenticated, service_role;

-- ── 3. Lock do fechamento do mês ─────────────────────────────────────────
CREATE FUNCTION public._lock_comissao_mes(p_professor_id uuid, p_mes date)
 RETURNS void
 LANGUAGE sql
 VOLATILE
 SET search_path TO 'public'
AS $function$
  -- Mesma chave que fechar_comissao_mes sempre usou para 'AAAA-MM-01'.
  SELECT pg_advisory_xact_lock(
    hashtextextended(p_professor_id::text || '|' || date_trunc('month', p_mes)::date::text, 0));
$function$;

REVOKE ALL ON FUNCTION public._lock_comissao_mes(uuid, date) FROM PUBLIC, anon, authenticated;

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
  -- Serializa com outro fechamento, com excluir_comissao e com a gravação de
  -- comissões da apuração (gatilho de repasses_lancamentos) — ILU-123.
  PERFORM public._lock_comissao_mes(p_professor_id, p_mes_referencia);

  -- ── Bloqueia re-fechamento silencioso ───────────────────────────────────
  SELECT EXISTS (
    SELECT 1
    FROM fechamento_comissoes fc
    WHERE fc.professor_id = p_professor_id
      AND fc.mes_referencia = date_trunc('month', p_mes_referencia)::date
  ) INTO v_ja_fechado;

  IF v_ja_fechado THEN
    RAISE EXCEPTION 'Este mês já foi fechado para este professor. Reabra o mês explicitamente antes de fechar novamente.'
      USING ERRCODE = 'P0001';
  END IF;

  -- ── Recalcula o total a partir dos lançamentos reais (nunca do client) ──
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

  -- Mês fechado para o professor nunca recebe escrita (spec 3.5). O lock
  -- (ILU-123) espera um fechamento em andamento do mesmo professor+mês, para
  -- ele não somar uma linha apagada logo depois.
  v_mes := date_trunc('month', v_linha.data_referencia)::date;
  PERFORM public._lock_comissao_mes(v_linha.professor_id, v_mes);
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

-- Gatilho: comissão de mensalidade (apuração) nunca entra em mês fechado,
-- nem na corrida com um fechamento simultâneo.
CREATE FUNCTION public._trg_comissao_mes_fechado()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  v_mes date := date_trunc('month', NEW.data_referencia)::date;
BEGIN
  IF NEW.professor_id IS NULL OR v_mes IS NULL THEN
    RETURN NEW;
  END IF;
  PERFORM public._lock_comissao_mes(NEW.professor_id, v_mes);
  IF EXISTS (SELECT 1 FROM fechamento_comissoes fc
              WHERE fc.professor_id = NEW.professor_id
                AND fc.mes_referencia = v_mes) THEN
    RAISE EXCEPTION 'O mês % deste professor já foi fechado: a comissão entra na próxima apuração.',
      to_char(v_mes, 'MM/YYYY')
      USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public._trg_comissao_mes_fechado() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_comissao_mes_fechado
  BEFORE INSERT ON public.repasses_lancamentos
  FOR EACH ROW
  WHEN (NEW.tipo_aula IN ('regular', 'plano_livre'))
  EXECUTE FUNCTION public._trg_comissao_mes_fechado();
