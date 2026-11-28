import { useQuery } from '@tanstack/react-query';
import { subDays, format } from 'date-fns';
import { gradeService } from '../services/gradeService';
import { fechamentoService } from '../services/fechamentoService';
import { hojeBrasilia } from '../lib/utils';
import { useAuth } from './useAuth';

// Fechamentos que ainda importam para a grade: de 120 dias atrás em diante
// (a grade mostra semanas/meses passados).
function desdeFechamentos() {
  return format(subDays(new Date(`${hojeBrasilia()}T12:00:00`), 120), 'yyyy-MM-dd');
}

export function useAgenda() {
  const { perfil, professorId } = useAuth();

  const queryGrade = useQuery({
    queryKey: ['agenda', perfil, professorId],
    queryFn: () => gradeService.listarGrade(perfil, professorId),
    enabled: perfil !== null,
  });

  const queryFechamentos = useQuery({
    queryKey: ['fechamentos'],
    queryFn: () => fechamentoService.listar(desdeFechamentos()),
  });

  const refetch = () => {
    queryGrade.refetch();
    queryFechamentos.refetch();
  };

  return {
    aulas: queryGrade.data || [],
    fechamentos: queryFechamentos.data || [],
    loading: queryGrade.isLoading || queryFechamentos.isLoading,
    isError: queryGrade.isError || queryFechamentos.isError,
    error: queryGrade.error || queryFechamentos.error,
    refetch,
  };
}
