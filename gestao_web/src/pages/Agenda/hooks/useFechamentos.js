import { useQuery, useQueryClient } from '@tanstack/react-query';
import { fechamentoService } from '../../../services/fechamentoService';
import { hojeBrasilia } from '../../../lib/utils';

export const CHAVE_CONTAGENS = ['fechamentos', 'contagens'];

// Lista dos fechamentos futuros com as contagens de desmarcações/alunas/leads.
export function useFechamentos() {
  const queryClient = useQueryClient();

  const { data: fechamentos = [], isLoading } = useQuery({
    queryKey: CHAVE_CONTAGENS,
    queryFn: () => fechamentoService.listarComContagens(hojeBrasilia()),
  });

  // Criar/reabrir muda a grade, as matrículas e as presenças do calendário.
  function invalidar() {
    [
      ['fechamentos'],
      CHAVE_CONTAGENS,
      ['agenda', 'dadosMes'],
      ['matriculas-fixas'],
      ['presencas-calendario'],
    ].forEach((queryKey) => queryClient.invalidateQueries({ queryKey }));
  }

  return { fechamentos, isLoading, invalidar };
}
