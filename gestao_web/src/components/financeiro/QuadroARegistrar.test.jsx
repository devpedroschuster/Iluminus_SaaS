import { describe, it, expect, vi } from 'vitest';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';

vi.mock('../../lib/supabase', () => ({ supabase: { from: vi.fn(), rpc: vi.fn() } }));

import QuadroARegistrar from './QuadroARegistrar';

const linha = (extra) => ({
  aluno_id: 7, aluno_nome: 'Aluna Exemplo', plano_aluno_id: 'pa-1', plano_id: 3, plano_nome: 'Semestral',
  competencia: '2026-12-01', data_vencimento: '2026-12-06', valor: 225, dispensada: false, dispensa_motivo: null, ...extra,
});

const render = (props) => renderToStaticMarkup(
  <QueryClientProvider client={new QueryClient()}>
    <QuadroARegistrar titulo="A registrar em dez/2026" {...props} />
  </QueryClientProvider>,
);

describe('QuadroARegistrar', () => {
  it('sem linhas não aparece', () => {
    expect(render({ linhas: [] })).toBe('');
  });

  it('mostra aluno, plano, vencimento, valor e as duas ações', () => {
    const html = render({ linhas: [linha()], mostrarAluno: true });
    ['A registrar em dez/2026 (1)', 'Aluna Exemplo', 'Semestral', '06/12/2026', '225,00', 'Registrar pagamento', 'Dispensar']
      .forEach((texto) => expect(html).toContain(texto));
  });

  it('no perfil, mostra o mês no lugar do aluno', () => {
    const html = render({ linhas: [linha()], mostrarAluno: false });
    expect(html).not.toContain('Aluna Exemplo');
    expect(html).toContain('dez/2026');
  });

  it('dispensada fica fora da conta, com o motivo e o desfazer', () => {
    const html = render({ linhas: [linha(), linha({ plano_aluno_id: 'pa-2', dispensada: true, dispensa_motivo: 'viagem' })], mostrarAluno: true });
    expect(html).toContain('(1)');
    expect(html).toContain('viagem');
    expect(html).toContain('Desfazer');
  });

  it('erro ao carregar avisa em vez de sumir', () => {
    expect(render({ linhas: [], erro: new Error('x') })).toContain('Não foi possível carregar as mensalidades a registrar');
  });
});
