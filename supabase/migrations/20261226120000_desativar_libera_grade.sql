-- Desativar aluno libera a grade fixa.
--
-- Antes, desativar só mudava alunos.ativo: o horário em agenda_fixa ficava,
-- aparecia na grade e ocupava vaga em verificar_disponibilidade_v2. Agora, em
-- qualquer caminho que passe `ativo` de verdadeiro para falso:
--   - saem os horários fixos do aluno;
--   - as reservas 'agendado' de hoje (Brasília) em diante viram 'cancelado',
--     com o motivo 'Aluno desativado'.
-- Presenças passadas, planos, modalidades e cobranças não mudam. Reativar não
-- devolve os horários: a gestão escolhe de novo no perfil.
-- No fim, a mesma limpeza roda uma vez para quem já está inativo.
--
-- Spec:  docs/superpowers/specs/2026-12-26-desativar-aluno-e-recorrente-a-registrar-design.md (3)
-- Teste: scripts/sql-tests/desativar_libera_grade.sql
-- Down:  supabase/migrations-down/20261226120000_desativar_libera_grade.sql

CREATE FUNCTION public._liberar_grade_aluno(p_aluno_id bigint)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  UPDATE public.presencas p
     SET status = 'cancelado',
         cancelado_em = now(),
         cancelado_motivo = 'Aluno desativado'
   WHERE p.aluno_id = p_aluno_id
     AND p.status = 'agendado'
     AND p.data_aula >= (now() AT TIME ZONE 'America/Sao_Paulo')::date;

  DELETE FROM public.agenda_fixa af WHERE af.aluno_id = p_aluno_id;
END;
$$;

CREATE FUNCTION public._trg_alunos_desativar_libera_grade()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  PERFORM public._liberar_grade_aluno(NEW.id);
  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public._liberar_grade_aluno(bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._trg_alunos_desativar_libera_grade() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._liberar_grade_aluno(bigint) TO service_role;

CREATE TRIGGER trg_alunos_desativar_libera_grade
  AFTER UPDATE OF ativo ON public.alunos
  FOR EACH ROW
  WHEN (OLD.ativo IS TRUE AND NEW.ativo IS NOT TRUE)
  EXECUTE FUNCTION public._trg_alunos_desativar_libera_grade();

-- Quem já estava inativo e ainda ocupa a grade.
SELECT public._liberar_grade_aluno(a.id) FROM public.alunos a WHERE a.ativo IS FALSE;
