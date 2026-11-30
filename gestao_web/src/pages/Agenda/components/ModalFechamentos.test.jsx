// @vitest-environment jsdom
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import React from 'react';
import { render, screen, fireEvent, within, cleanup, act } from '@testing-library/react';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';

vi.mock('../../../services/fechamentoService', () => ({
  fechamentoService: {
    listarComContagens: vi.fn(),
    previa: vi.fn(),
    criar: vi.fn(),
    reabrir: vi.fn(),
    aplicar: vi.fn(),
  },
}));

vi.mock('../../../components/shared/showToast', () => ({
  showToast: { success: vi.fn(), error: vi.fn(), warning: vi.fn(), info: vi.fn() },
}));

import { fechamentoService } from '../../../services/fechamentoService';
import { showToast } from '../../../components/shared/showToast';
import ModalFechamentos from './ModalFechamentos';

// Promise que o teste resolve na hora que quiser.
function controlada() {
  let resolver;
  const promise = new Promise((r) => { resolver = r; });
  return { promise, resolver };
}

const fechamento = (extra) => ({
  id: 15,
  data_inicio: '2099-12-24',
  data_fim: '2099-12-25',
  hora_inicio: null,
  hora_fim: null,
  motivo: 'Natal',
  aplicado_em: '2099-11-30T12:00:00Z',
  // 2 alunas em 2 turmas, uma delas com as duas: 3 desmarcações, 2 aulas.
  alunas: 2,
  desmarcacoes: 3,
  aulas: 2,
  leads: [],
  ...extra,
});

function renderizar() {
  const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={queryClient}>
      <ModalFechamentos />
    </QueryClientProvider>,
  );
}

function preencherForm() {
  fireEvent.change(screen.getByLabelText('De'), { target: { value: '2099-12-24' } });
  fireEvent.change(screen.getByLabelText('Motivo'), { target: { value: 'Natal' } });
}

describe('ModalFechamentos', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    fechamentoService.listarComContagens.mockResolvedValue([]);
  });

  afterEach(cleanup);

  it('pendente mostra selo e aplica uma vez só', async () => {
    fechamentoService.listarComContagens.mockResolvedValue([fechamento({ aplicado_em: null })]);
    const aplicacao = controlada();
    fechamentoService.aplicar.mockReturnValue(aplicacao.promise);
    renderizar();

    expect(await screen.findByText('Pendente')).toBeTruthy();
    fireEvent.click(screen.getByRole('button', { name: 'Ver prévia e aplicar' }));
    // "aulas" vem de f.aulas (aulas distintas), não das desmarcações.
    expect(screen.getByText(/Vai desmarcar/).textContent).toContain('2 alunas em 2 aulas');
    fireEvent.click(screen.getByRole('button', { name: 'Aplicar' }));

    const confirmacao = screen.getByRole('dialog');
    expect(confirmacao.textContent).toContain(
      'Aplicar o fechamento de 24/12 a 25/12? 2 alunas serão desmarcadas e ficam com a aula em haver.',
    );
    const botao = within(confirmacao).getByRole('button', { name: 'Aplicar' });
    fireEvent.click(botao);
    fireEvent.click(botao);
    expect(fechamentoService.aplicar).toHaveBeenCalledTimes(1);
    expect(fechamentoService.aplicar).toHaveBeenCalledWith(15);

    await act(async () => aplicacao.resolver({ canceladas: 2, criadas: 1, professores: 1 }));
    expect(showToast.success).toHaveBeenCalledWith('Fechamento aplicado. 3 aulas desmarcadas.');
  });

  it('reabrir lista quem não voltou', async () => {
    fechamentoService.listarComContagens.mockResolvedValue([fechamento()]);
    fechamentoService.reabrir.mockResolvedValue({
      remarcadas: 0,
      removidas: 0,
      nao_remarcadas: [
        { aluno_id: 'a1', nome: 'Ana', data_aula: '2026-12-23', horario: '18:00:00', atividade: 'Ballet', motivo: 'Aluna inativa' },
      ],
    });
    renderizar();

    fireEvent.click(await screen.findByRole('button', { name: 'Reabrir' }));
    const confirmacao = screen.getByRole('dialog');
    await act(async () => {
      fireEvent.click(within(confirmacao).getByRole('button', { name: 'Reabrir' }));
    });

    expect(await screen.findByText('Ana — 23/12 18:00 Ballet: Aluna inativa')).toBeTruthy();
    expect(screen.getByText('Não voltaram a ficar marcadas:')).toBeTruthy();
    expect(showToast.success).toHaveBeenCalledWith('Agenda reaberta. 0 aulas remarcadas.');

    fireEvent.click(screen.getByRole('button', { name: 'Entendi' }));
    expect(screen.queryByText('Não voltaram a ficar marcadas:')).toBeNull();
  });

  it('reabrir pendente fala em remover, não em remarcar', async () => {
    fechamentoService.listarComContagens.mockResolvedValue([fechamento({ aplicado_em: null })]);
    fechamentoService.reabrir.mockResolvedValue({ remarcadas: 0, removidas: 0, nao_remarcadas: [] });
    renderizar();

    fireEvent.click(await screen.findByRole('button', { name: 'Reabrir' }));
    const confirmacao = screen.getByRole('dialog');
    expect(confirmacao.textContent).toContain(
      'Remover o fechamento pendente de 24/12 a 25/12? Ninguém foi desmarcado ainda.',
    );
    expect(confirmacao.textContent).not.toContain('voltam a ficar marcadas');
    await act(async () => {
      fireEvent.click(within(confirmacao).getByRole('button', { name: 'Reabrir' }));
    });

    expect(fechamentoService.reabrir).toHaveBeenCalledWith(15);
    expect(showToast.success).toHaveBeenCalledWith('Fechamento pendente removido.');
    expect(screen.queryByText('Não voltaram a ficar marcadas:')).toBeNull();
  });

  it('reabrir aplicado mantém o texto de remarcar e cita todas as exceções', async () => {
    fechamentoService.listarComContagens.mockResolvedValue([fechamento()]);
    renderizar();

    fireEvent.click(await screen.findByRole('button', { name: 'Reabrir' }));
    expect(screen.getByRole('dialog').textContent).toContain(
      'Reabrir a agenda em 24/12 a 25/12? As alunas desmarcadas por este fechamento voltam a ficar marcadas, '
      + 'menos as que já usaram a aula em reposição, as inativas, as com o plano pausado ou fora do plano nessa '
      + 'data e, nas aulas avulsas, as sem cota na semana.',
    );
  });

  it('reabrir conta como remarcadas também as aulas fixas que voltaram', async () => {
    fechamentoService.listarComContagens.mockResolvedValue([fechamento()]);
    // 1 avulsa voltou a agendado; 2 linhas de fixo apagadas (o fixo volta).
    fechamentoService.reabrir.mockResolvedValue({ remarcadas: 1, removidas: 2, nao_remarcadas: [] });
    renderizar();

    fireEvent.click(await screen.findByRole('button', { name: 'Reabrir' }));
    await act(async () => {
      fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Reabrir' }));
    });

    expect(showToast.success).toHaveBeenCalledWith('Agenda reaberta. 3 aulas remarcadas.');
  });

  it('reabrir com só um fixo de volta fala no singular', async () => {
    fechamentoService.listarComContagens.mockResolvedValue([fechamento()]);
    fechamentoService.reabrir.mockResolvedValue({ remarcadas: 0, removidas: 1, nao_remarcadas: [] });
    renderizar();

    fireEvent.click(await screen.findByRole('button', { name: 'Reabrir' }));
    await act(async () => {
      fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Reabrir' }));
    });

    expect(showToast.success).toHaveBeenCalledWith('Agenda reaberta. 1 aula remarcada.');
  });

  it('prévia atrasada após limpar', async () => {
    const pedido = controlada();
    fechamentoService.previa.mockReturnValue(pedido.promise);
    renderizar();
    await screen.findByText('Nenhum fechamento futuro.');

    preencherForm();
    fireEvent.click(screen.getByRole('button', { name: 'Ver o que será desmarcado' }));
    expect(fechamentoService.previa).toHaveBeenCalledTimes(1);
    fireEvent.click(screen.getByRole('button', { name: 'Limpar' }));

    await act(async () => pedido.resolver({ alunas: 1, aulas: 1, leads: [] }));
    expect(screen.queryByText(/Vai desmarcar/)).toBeNull();
    expect(screen.getByLabelText('Motivo').value).toBe('');
  });

  it('fechar duas vezes cria um fechamento', async () => {
    fechamentoService.previa.mockResolvedValue({ alunas: 1, aulas: 2, leads: [] });
    const criacao = controlada();
    fechamentoService.criar.mockReturnValue(criacao.promise);
    renderizar();
    await screen.findByText('Nenhum fechamento futuro.');

    preencherForm();
    await act(async () => {
      fireEvent.click(screen.getByRole('button', { name: 'Ver o que será desmarcado' }));
    });
    const botao = await screen.findByRole('button', { name: 'Fechar agenda' });
    fireEvent.click(botao);
    fireEvent.click(botao);
    expect(fechamentoService.criar).toHaveBeenCalledTimes(1);

    await act(async () => criacao.resolver({ canceladas: 1, criadas: 1 }));
    expect(showToast.success).toHaveBeenCalledWith('Agenda fechada. 2 aulas desmarcadas.');
  });
});
