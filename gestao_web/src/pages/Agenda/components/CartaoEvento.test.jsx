import { describe, it, expect } from 'vitest';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import CartaoEvento from './CartaoEvento';
import { estiloDoEvento } from './estiloEvento';
import { eventosDeFechamento } from '../../../lib/fechamentoAgenda';

const fechamento = (extra) => ({
  id: 7,
  data_inicio: '2026-12-07',
  data_fim: '2026-12-07',
  hora_inicio: null,
  hora_fim: null,
  motivo: 'Recesso',
  ...extra,
});

const eventoFechamento = (extra) =>
  eventosDeFechamento([fechamento(extra)], new Date(2026, 11, 7), new Date(2026, 11, 13))[0];

const aula = {
  idUnico: '1-2026-12-07',
  title: 'Ballet',
  alunosAgendados: [{ nome: 'Ana' }],
  dadosOriginais: { capacidade: 15, cor: 'laranja', professores: { nome: 'Zu' } },
};

describe('CartaoEvento', () => {
  it('aula mostra a lotação e as alunas', () => {
    const html = renderToStaticMarkup(<CartaoEvento event={aula} />);
    expect(html).toContain('1/15');
    expect(html).toContain('Ana');
  });

  it('fechamento de dia inteiro: título, sem lotação nem lista de alunas', () => {
    const html = renderToStaticMarkup(<CartaoEvento event={eventoFechamento()} />);
    expect(html).toContain('⛔ Recesso');
    expect(html).toContain('Agenda fechada');
    expect(html).not.toContain('/15');
    expect(html).not.toMatch(/\d+\/\d+/);
  });

  it('fechamento por faixa de horas: idem', () => {
    const html = renderToStaticMarkup(
      <CartaoEvento event={eventoFechamento({ hora_inicio: '14:00:00', hora_fim: '18:00:00' })} />,
    );
    expect(html).toContain('⛔ Recesso');
    expect(html).not.toMatch(/\d+\/\d+/);
  });
});

describe('estiloDoEvento', () => {
  it('fechamento tem estilo próprio, diferente do de aula', () => {
    const fech = estiloDoEvento(eventoFechamento(), null);
    const normal = estiloDoEvento(aula, null);
    expect(fech.style.backgroundColor).not.toBe(normal.style.backgroundColor);
    expect(fech.style.borderLeft).not.toBe(normal.style.borderLeft);
    expect(fech.className).toContain('evento-fechamento');
    expect(normal.className).not.toContain('evento-fechamento');
  });

  it('fechamento por faixa usa o mesmo estilo do dia inteiro', () => {
    const dia = estiloDoEvento(eventoFechamento(), null);
    const faixa = estiloDoEvento(eventoFechamento({ hora_inicio: '14:00:00', hora_fim: '18:00:00' }), null);
    expect(faixa).toEqual(dia);
  });

  it('aula destacada ganha a classe de destaque', () => {
    expect(estiloDoEvento(aula, aula.idUnico).className).toContain('aula-destacada');
  });
});
