import { describe, it, expect, vi } from 'vitest';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { MemoryRouter } from 'react-router-dom';

const from = vi.fn();
vi.mock('../lib/supabase', () => ({ supabase: { from: (...args) => from(...args) } }));

const { default: Landing } = await import('./Landing');

describe('Landing (ILU-72)', () => {
  it('não tem a seção nem os links de "Planos" e não consulta a tabela planos', () => {
    const html = renderToStaticMarkup(
      <MemoryRouter>
        <Landing />
      </MemoryRouter>,
    );
    expect(html).not.toContain('sec-planos');
    expect(html).not.toContain('Nossos Planos');
    expect(html).not.toMatch(/>Planos</);
    expect(from).not.toHaveBeenCalledWith('planos');
    // O restante da página continua lá.
    expect(html).toContain('Modalidades');
    expect(html).toContain('Contato');
  });
});
