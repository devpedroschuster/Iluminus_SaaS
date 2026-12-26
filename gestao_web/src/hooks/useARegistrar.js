import { useCallback } from 'react';
import { useQuery } from '@tanstack/react-query';
import { financeiroService } from '../services/financeiroService';
import { seloPagamento } from '../lib/aRegistrar';
import { hojeBrasilia } from '../lib/utils';

const VAZIO = [];

/** Meses recorrentes a registrar: de todos os alunos ou, com `alunoId`, de um. */
export function useARegistrar(alunoId = null) {
  const query = useQuery({
    queryKey: ['a-registrar', alunoId ? String(alunoId) : 'todos'],
    queryFn: () => financeiroService.listarARegistrar(alunoId),
  });
  return {
    linhas: query.data ?? VAZIO,
    loading: query.isLoading,
    // Falha ao atualizar com dados na tela não troca o quadro por um erro.
    erro: query.data ? null : query.error,
    refetch: query.refetch,
  };
}

/**
 * Selo de pagamento por aluno ou por plano (lista de alunos e cartões do
 * perfil). `erro` avisa que os selos podem estar faltando.
 */
export function useSelosPagamento() {
  const hoje = hojeBrasilia();
  const { linhas, erro: erroLinhas } = useARegistrar();
  const { data: atrasadas, error: erroAtrasadas } = useQuery({
    queryKey: ['planos-com-atraso', hoje],
    queryFn: () => financeiroService.listarPlanosAtrasados(hoje),
  });
  const seloDo = useCallback(
    (alunoId, planoAlunoId = null) => seloPagamento({ linhas, atrasadas, alunoId, planoAlunoId, hoje }),
    [linhas, atrasadas, hoje],
  );
  return { seloDo, erro: erroLinhas || erroAtrasadas };
}
