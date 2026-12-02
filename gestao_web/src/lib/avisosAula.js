// ILU-87: a Área do Aluno só mostra aulas que têm modalidade e cuja área
// (Dança/Funcional) está nas regras de acesso do plano da aluna. Estes
// helpers alimentam os avisos do admin para que dados incompletos não
// escondam aulas sem ninguém perceber.

function normalizar(texto) {
  return String(texto ?? '')
    .normalize('NFD')
    .replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/\s+/g, ' ')
    .trim();
}

function escaparRegex(texto) {
  return texto.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

/**
 * Modalidade cujo nome aparece no nome de um evento único — sinal de que o
 * "evento" é, na prática, uma aula daquela turma. Casa só palavras inteiras
 * e, se mais de uma couber, fica com o nome mais longo.
 */
export function modalidadeParecidaComEvento(nomeEvento, modalidades) {
  const evento = normalizar(nomeEvento);
  if (!evento || !Array.isArray(modalidades)) return null;

  let melhor = null;
  for (const m of modalidades) {
    const nome = normalizar(m?.nome);
    if (!nome) continue;
    const regex = new RegExp(`(^|[^a-z0-9])${escaparRegex(nome)}($|[^a-z0-9])`);
    if (regex.test(evento) && (!melhor || nome.length > normalizar(melhor.nome).length)) {
      melhor = m;
    }
  }
  return melhor;
}

/** Aviso para o admin quando uma aula da agenda não tem modalidade. */
export function avisoSemModalidade(aula) {
  if (!aula || aula.modalidade_id) return null;
  if (aula.eh_recorrente) {
    return {
      nivel: 'erro',
      mensagem: 'Turma sem modalidade: ela não aparece para as alunas no app. Edite a turma e escolha a modalidade.',
    };
  }
  return {
    nivel: 'info',
    mensagem: 'Evento sem modalidade: não aparece para as alunas no app. Se for uma aula, edite e escolha a modalidade.',
  };
}

/** Plano sem nenhuma regra de acesso não libera aula nenhuma para a aluna. */
export function planoSemRegraDeAcesso(plano) {
  return !Array.isArray(plano?.regras_acesso) || plano.regras_acesso.length === 0;
}
