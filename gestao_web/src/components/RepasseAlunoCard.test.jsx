import { describe, it, expect } from 'vitest';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import RepasseAlunoCard from './RepasseAlunoCard';

const base = {
  aluno: { nome_completo: 'Ana' },
  mensalidade: { tipo_aula: 'regular', planos: { nome: 'Trimestral' } },
  pagamento: { valor_pago: 570, forma_pagamento: 'pix', data_pagamento: '2026-12-02' },
};

describe('RepasseAlunoCard (ILU-126)', () => {
  it('não mostra mais "Retenção Casa"', () => {
    const html = renderToStaticMarkup(
      <RepasseAlunoCard {...base} resultado={{ itens: [{ modalidade: 'Ballet', valor: 100 }], avisos: [] }} />,
    );
    expect(html).not.toContain('Retenção');
    expect(html).toContain('Ballet');
  });

  it('pagamento do ciclo à vista explica que os próximos meses entram depois', () => {
    const html = renderToStaticMarkup(
      <RepasseAlunoCard {...base} resultado={{ itens: [], avisos: [], ciclo: { meses: 3 } }} />,
    );
    expect(html).toContain('3 meses do ciclo');
  });

  it('pagamento de um mês só não mostra o aviso do ciclo', () => {
    const html = renderToStaticMarkup(
      <RepasseAlunoCard {...base} resultado={{ itens: [], avisos: [] }} />,
    );
    expect(html).not.toContain('meses do ciclo');
  });
});
