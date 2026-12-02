import { describe, it, expect } from 'vitest';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, dirname, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { razaoContraste, lerTemas } from './contraste';

const SRC = join(dirname(fileURLToPath(import.meta.url)), '..');
const temas = lerTemas(readFileSync(join(SRC, 'index.css'), 'utf8'));

const TONS = ['info', 'success', 'warning', 'destructive', 'purple'];
const FUNDOS_CLAROS = ['card', 'background', 'muted'];

describe('razaoContraste', () => {
  it('preto sobre branco dá 21:1 e cor igual dá 1:1', () => {
    expect(razaoContraste([0, 0, 0], [0, 0, 100])).toBeCloseTo(21, 5);
    expect(razaoContraste([60, 100, 50], [60, 100, 50])).toBeCloseTo(1, 5);
  });

  it('reproduz a medição da ILU-112 (âmbar sobre warning-soft no tema claro)', () => {
    const { claro } = temas;
    expect(razaoContraste(claro.warning, claro['warning-soft'])).toBeLessThan(2.1);
  });
});

describe.each(Object.keys(temas))('tokens de texto no tema %s (ILU-112/113)', (nome) => {
  const t = temas[nome];

  it.each(TONS)('--%s-soft-foreground tem 4,5:1 sobre o -soft e as superfícies', (tom) => {
    const texto = t[`${tom}-soft-foreground`];
    expect(texto, `--${tom}-soft-foreground não definido`).toBeDefined();
    for (const fundo of [`${tom}-soft`, ...FUNDOS_CLAROS]) {
      expect(razaoContraste(texto, t[fundo]), `${tom}-soft-foreground sobre ${fundo}`).toBeGreaterThanOrEqual(4.5);
    }
  });

  it('--primary-text tem 4,5:1 sobre primary-soft e as superfícies', () => {
    const texto = t['primary-text'];
    expect(texto).toBeDefined();
    for (const fundo of ['primary-soft', ...FUNDOS_CLAROS]) {
      expect(razaoContraste(texto, t[fundo]), `primary-text sobre ${fundo}`).toBeGreaterThanOrEqual(4.5);
    }
  });
});

// Varredura do código: o tom puro (`text-warning`, `text-primary`...) não tem
// contraste como texto sobre fundo claro no tema claro. Sobre fundo -soft, e
// para o amarelo da marca em qualquer lugar, use os tokens de texto.
function arquivosFonte(dir) {
  return readdirSync(dir).flatMap((nome) => {
    const caminho = join(dir, nome);
    if (statSync(caminho).isDirectory()) return arquivosFonte(caminho);
    return /\.(jsx?|tsx?)$/.test(nome) && !/\.test\./.test(nome) ? [caminho] : [];
  });
}

const linhas = arquivosFonte(SRC).flatMap((arquivo) =>
  readFileSync(arquivo, 'utf8')
    .split('\n')
    .map((texto, i) => ({ onde: `${relative(SRC, arquivo)}:${i + 1}`, texto }))
);

describe('uso dos tokens de texto no código', () => {
  it.each([...TONS, 'primary'])('nenhuma linha com bg-%s-soft usa o tom puro como texto', (tom) => {
    const puro = new RegExp(`(^|[\\s'"\`:])text-${tom}(?![\\w-])`);
    const achados = linhas
      .filter(({ texto }) => texto.includes(`bg-${tom}-soft`) && puro.test(texto))
      .map(({ onde }) => onde);
    expect(achados).toEqual([]);
  });

  it('text-primary puro (amarelo) não é usado como cor de texto ou ícone', () => {
    const achados = linhas
      .filter(({ texto }) => /(^|[\s'"`:])text-primary(?![\w-])/.test(texto))
      .map(({ onde }) => onde);
    expect(achados).toEqual([]);
  });
});
