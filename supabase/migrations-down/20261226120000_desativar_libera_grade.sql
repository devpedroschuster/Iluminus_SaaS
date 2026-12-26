-- Desfaz 20261226120000_desativar_libera_grade.sql: desativar volta a mudar só
-- alunos.ativo.
--
-- NÃO devolve os horários fixos já apagados nem as reservas já canceladas
-- (motivo 'Aluno desativado'). Antes de aplicar a "up" em produção, guarde a
-- lista: SELECT af.* FROM agenda_fixa af JOIN alunos a ON a.id = af.aluno_id
-- WHERE a.ativo IS FALSE.
--
-- Rodar só manualmente, com confirmação (ver supabase/migrations-down/README.md).

DROP TRIGGER IF EXISTS trg_alunos_desativar_libera_grade ON public.alunos;
DROP FUNCTION IF EXISTS public._trg_alunos_desativar_libera_grade();
DROP FUNCTION IF EXISTS public._liberar_grade_aluno(bigint);
