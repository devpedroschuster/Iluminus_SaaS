// @vitest-environment jsdom
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import React from 'react';
import { renderHook, act, cleanup } from '@testing-library/react';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';

vi.mock('../../../services/agendamentoService', () => ({
  agendamentoService: {
    verificarDisponibilidade: vi.fn(),
    agendarAulaAdmin: vi.fn(),
  },
}));

vi.mock('../../../components/shared/showToast', () => ({
  showToast: { success: vi.fn(), error: vi.fn(), warning: vi.fn(), info: vi.fn() },
}));

vi.mock('../../../hooks/useConfiguracoesRepasse', () => ({
  useConfiguracoesRepasse: () => ({ data: undefined }),
}));

import { agendamentoService } from '../../../services/agendamentoService';
import { showToast } from '../../../components/shared/showToast';
import { useAgendamento } from './useAgendamento';

const aulas = [{ id: 7, horario: '18:00', duracao_minutos: 60 }];

const fechamentoDia = {
  id: 1,
  data_inicio: '2026-12-09',
  data_fim: '2026-12-09',
  hora_inicio: null,
  hora_fim: null,
  motivo: 'Manutenção do estúdio',
  criado_em: '2026-12-01T13:00:00Z',
};

function renderizar(fechamentos) {
  const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const wrapper = ({ children }) => (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );
  return renderHook(
    () => useAgendamento(undefined, fechamentos, { isAdmin: true, aulas }),
    { wrapper },
  );
}

async function preencherEAgendar(result) {
  await act(async () => {
    result.current.setAgendamentoForm((f) => ({
      ...f,
      aluno_id: 'aluno-1',
      aula_id: 7,
      data_aula: '2026-12-09',
    }));
  });
  await act(async () => {
    await result.current.handleAgendarAluno(null);
  });
}

describe('useAgendamento: data fechada', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    agendamentoService.verificarDisponibilidade.mockResolvedValue(null);
  });
  afterEach(() => cleanup());

  it('data fechada bloqueia sem chamar o serviço', async () => {
    const { result } = renderizar([fechamentoDia]);

    await preencherEAgendar(result);

    expect(showToast.error).toHaveBeenCalledWith('Agenda fechada nesta data: Manutenção do estúdio.');
    expect(agendamentoService.agendarAulaAdmin).not.toHaveBeenCalled();
  });

  it('mensagem do banco aparece como veio', async () => {
    agendamentoService.agendarAulaAdmin.mockRejectedValue(new Error('A agenda está fechada nesta data.'));
    const { result } = renderizar([]);

    await preencherEAgendar(result);

    expect(agendamentoService.agendarAulaAdmin).toHaveBeenCalledTimes(1);
    expect(showToast.error).toHaveBeenCalledWith('A agenda está fechada nesta data.');
  });
});
