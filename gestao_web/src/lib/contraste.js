// Contraste WCAG entre tokens de cor no formato do index.css ("H S% L%").
// Usado pelos testes de contraste dos temas (ILU-112/113).

export function hslParaRgb([h, s, l]) {
  const sat = s / 100;
  const lum = l / 100;
  const k = (n) => (n + h / 30) % 12;
  const a = sat * Math.min(lum, 1 - lum);
  const f = (n) => lum - a * Math.max(-1, Math.min(k(n) - 3, Math.min(9 - k(n), 1)));
  return [f(0), f(8), f(4)];
}

export function luminanciaRelativa(hsl) {
  const [r, g, b] = hslParaRgb(hsl).map((v) =>
    v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4
  );
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

export function razaoContraste(a, b) {
  const [claro, escuro] = [luminanciaRelativa(a), luminanciaRelativa(b)].sort((x, y) => y - x);
  return (claro + 0.05) / (escuro + 0.05);
}

/** Lê `--nome: H S% L%` de um trecho de CSS. */
export function lerTokens(css) {
  const tokens = {};
  for (const m of css.matchAll(/--([\w-]+):\s*([\d.]+)\s+([\d.]+)%\s+([\d.]+)%/g)) {
    tokens[m[1]] = [Number(m[2]), Number(m[3]), Number(m[4])];
  }
  return tokens;
}

/** Separa os tokens do tema claro (`:root`) e do escuro (`.dark`) do index.css. */
export function lerTemas(css) {
  const inicioEscuro = css.indexOf('.dark {');
  if (inicioEscuro < 0) throw new Error('bloco .dark não encontrado');
  return {
    claro: lerTokens(css.slice(0, inicioEscuro)),
    escuro: lerTokens(css.slice(inicioEscuro, css.indexOf('}', inicioEscuro))),
  };
}
