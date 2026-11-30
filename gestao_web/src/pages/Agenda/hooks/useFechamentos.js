import { useQuery, useQueryClient } from '@tanstack/react-query';
import { fechamentoService } from '../../../services/fechamentoService';
import { hojeBrasilia } from '../../../lib/utils';

export const CHAVE_CONTAGENS = ['fechamentos', 'contagens'];

// Lista dos fechamentos futuros com as contagens de desmarcações/alunas/leads.
export function useFechamentos() {
  const queryClient = useQueryClient();

  // carregado: a lista veio do banco (não é o [] padrão de quando ainda
  // carrega ou deu erro) — quem decide o que criar a partir dela precisa disso.
  const { data, isLoading, isSuccess: carregado, isError } = useQuery({
    queryKey: CHAVE_CONTAGENS,
    queryFn: () => fechamentoService.listarComContagens(hojeBrasilia()),
  });
  const fechamentos = data ?? [];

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

  return { fechamentos, isLoading, carregado, isError, invalidar };
}
