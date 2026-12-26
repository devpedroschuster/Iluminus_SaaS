// Meses de plano recorrente que a gestão ainda não registrou. Quais meses são
// esses quem decide é o banco (listar_mensalidades_a_registrar); aqui só
// filtros, totais e selos das telas. `hoje` é sempre parâmetro ('AAAA-MM-DD').

const MESES = ['jan', 'fev', 'mar', 'abr', 'mai', 'jun', 'jul', 'ago', 'set', 'out', 'nov', 'dez'];

/** '2026-12-01' → 'dez/2026'. */
export function rotuloMesCurto(data) {
  if (!data) return '';
  const [ano, mes] = data.split('-');
  return `${MESES[Number(mes) - 1]}/${ano}`;
}

/** Os meses das linhas: 'nov/2026 e dez/2026'; de três em diante, '3 meses'. */
export function rotuloMeses(linhas) {
  const meses = [...new Set((linhas || []).map((l) => l.competencia))].sort();
  return meses.length > 2 ? `${meses.length} meses` : meses.map(rotuloMesCurto).join(' e ');
}

export const pendentes = (linhas) => (linhas || []).filter((l) => !l.dispensada);

/** Pendentes cujo vencimento já chegou (o próprio dia conta). */
export const vencidasARegistrar = (linhas, hoje) =>
  pendentes(linhas).filter((l) => l.data_vencimento <= hoje);

/** As do mês escolhido (com as dispensadas) e as pendentes de meses anteriores. */
export function separarPorMes(linhas, mes, ano) {
  const competencia = `${ano}-${String(mes).padStart(2, '0')}-01`;
  return {
    doMes: (linhas || []).filter((l) => l.competencia === competencia),
    anteriores: pendentes(linhas).filter((l) => l.competencia < competencia),
  };
}

export const totalARegistrar = (linhas) =>
  pendentes(linhas).reduce((total, l) => total + (Number(l.valor) || 0), 0);

/**
 * Selo de pagamento do aluno ou, com `planoAlunoId`, de um plano dele. Cobrança
 * em aberto vencida vem antes de mês a registrar. null = nada pendente.
 */
export function seloPagamento({ linhas, atrasadas, alunoId, planoAlunoId = null, hoje }) {
  const doAluno = (l) => String(l.aluno_id) === String(alunoId);
  const doPlano = (l) => !planoAlunoId || !l.plano_aluno_id || l.plano_aluno_id === planoAlunoId;

  if ((atrasadas || []).some((l) => doAluno(l) && doPlano(l))) {
    return { codigo: 'atrasado', rotulo: 'Pagamento atrasado', tone: 'destructive' };
  }
  const meses = vencidasARegistrar(linhas, hoje).filter((l) => doAluno(l) && doPlano(l));
  if (meses.length === 0) return null;
  return { codigo: 'a_registrar', rotulo: `A registrar: ${rotuloMeses(meses)}`, tone: 'warning' };
}

/** Selos do cartão do plano: o de pagamento toma o lugar só do "Em dia". */
export function selosDoPlano(situacao, selo) {
  if (!selo) return [situacao];
  const emDia = situacao.codigo === 'em_dia' && !situacao.encerrando;
  return emDia ? [selo] : [situacao, selo];
}
