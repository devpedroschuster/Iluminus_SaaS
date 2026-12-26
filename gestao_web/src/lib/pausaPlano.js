// Contas e filtros da pausa do plano do aluno (ILU-114). As regras ficam no
// servidor (pausar_plano_aluno / retomar_plano_aluno); aqui só o que as telas
// mostram antes de confirmar e quem some das aulas nas datas da pausa.
// Datas são 'AAAA-MM-DD'.
import { somarDias } from './agendaAluno';
import { ehCobrancaIntegralDoCiclo } from './utils';
import { pausadoNaAula } from './planosAluno';

// Mesmo texto gravado em presencas.cancelado_motivo por pausar_plano_aluno.
export const MOTIVO_CANCELAMENTO_PAUSA = 'Plano pausado';

// Meio-dia UTC: a diferença nunca erra um dia por causa de fuso ou horário de verão.
const diferencaDias = (de, ate) =>
  Math.round((new Date(`${ate}T12:00:00Z`) - new Date(`${de}T12:00:00Z`)) / 86400000);

// O início conta como pausado; o dia da volta, não (data_retorno é exclusiva).
export function emPausaNaData(pausas, data) {
  return (pausas || []).some((p) =>
    data >= p.data_inicio && (!p.data_retorno || data < p.data_retorno)
  );
}

// Espelha a conta de retomar_plano_aluno: só contam os dias dentro do ciclo.
export function calcularRetomada({ dataInicioPausa, dataRetorno, dataInicioPlano, dataFimPlano }) {
  if (!dataRetorno || !dataFimPlano) return null;
  const inicioContagem = dataInicioPlano && dataInicioPlano > dataInicioPausa ? dataInicioPlano : dataInicioPausa;
  const dias = Math.max(0, diferencaDias(inicioContagem, dataRetorno));
  return { dias, novoFim: somarDias(dataFimPlano, dias) };
}

// ILU-127: o período vale para a aula só se ela segue o plano pausado. Sem
// `aula_ids` (payload antigo) vale para todas; lista vazia, para nenhuma.
// O bigint[] pode chegar como número ou texto.
const periodoVale = (p, aulaId) =>
  !p.aula_ids || p.aula_ids.some((id) => Number(id) === Number(aulaId));

// Grade: cada aluno da matrícula recebe os períodos de pausa do plano da aula.
export function anexarPausas(matriculas, periodos) {
  return (matriculas || []).map((m) => (m.alunos
    ? {
      ...m,
      alunos: {
        ...m.alunos,
        pausas: (periodos || []).filter((p) => p.aluno_id === m.alunos.id && periodoVale(p, m.aula_id)),
      },
    }
    : m));
}

// Chamada de um dia: tira os fixos pausados naquela data.
export function removerFixosEmPausa(fixos, periodos, data) {
  return (fixos || []).filter((f) =>
    !emPausaNaData((periodos || []).filter((p) => p.aluno_id === f.aluno_id && periodoVale(p, f.aula_id)), data)
  );
}

// Chamada de hoje: tira os fixos cujo plano da modalidade da aula está pausado.
// `alunosPorId` (Map ou objeto) traz de cada aluno `planos_aluno` e
// `alunos_modalidades`; aluno ausente fica dentro.
export function fixosForaDePausa(fixos, alunosPorId, modalidadeId, hoje) {
  const buscar = (id) => (alunosPorId instanceof Map ? alunosPorId.get(id) : alunosPorId?.[id]);
  return new Set((fixos || [])
    .filter((f) => {
      const aluno = buscar(f.aluno_id);
      return !aluno || !pausadoNaAula(modalidadeId, aluno.alunos_modalidades, aluno.planos_aluno, hoje);
    })
    .map((f) => f.aluno_id));
}

// Previsão de volta é só um lembrete: quando chega, a gestão recebe o aviso para
// retomar ou ajustar. O id leva a previsão: ajustar a data gera um aviso novo.
export function notificacoesDePausa(pausasAbertas, hoje) {
  const ativas = (pausasAbertas || []).filter((p) => p.alunos?.ativo !== false);
  const porAluno = new Map();
  ativas.forEach((p) => porAluno.set(p.alunos?.id, (porAluno.get(p.alunos?.id) || 0) + 1));

  return ativas
    .map((p) => {
      const varias = porAluno.get(p.alunos?.id) > 1;
      const nomePlano = p.planos_aluno?.planos?.nome;
      return {
        idUnico: varias
          ? `pausa-${p.alunos?.id}-${p.plano_aluno_id}-${p.data_prevista_volta}`
          : `pausa-${p.alunos?.id}-${p.data_prevista_volta}`,
        tipo: 'pausa',
        plano: varias ? nomePlano : undefined,
        aluno: varias && nomePlano ? { ...p.alunos, planos: { nome: nomePlano } } : p.alunos,
        dataAlvo: p.data_prevista_volta,
        diasFaltando: diferencaDias(hoje, p.data_prevista_volta),
      };
    })
    .filter((n) => n.diasFaltando <= 0);
}

// A integral de um ciclo à vista não sai: sem ela, o ciclo ficaria de graça.
export function cobrancasRemoviveis(cobrancas) {
  return (cobrancas || []).filter((c) => !ehCobrancaIntegralDoCiclo(c));
}

// Consultas que pausar/retomar (e encerrar um plano) deixam velhas: vencimento,
// planos do aluno, cobranças, reservas e fixos da grade ('agenda' cobre as
// reservas do mês) e avisos. `alunoId` é o da URL do perfil (texto).
export function consultasAfetadasPelaPausa(alunoId) {
  return [
    ...['aluno', 'aluno-planos', 'aluno-planos-aluno', 'aluno-pausas', 'aluno-resumo-frequencia', 'aluno-cobrancas-em-aberto']
      .map((chave) => [chave, alunoId]),
    ...['agenda', 'matriculas-fixas', 'financeiro', 'dashboard', 'alunos', 'notificacoes-gerais',
      'a-registrar', 'planos-com-atraso']
      .map((chave) => [chave]),
  ];
}

// Dias que a retomada já somou ao vencimento do ciclo: tirá-los da duração dá o
// tempo que o aluno de fato tem para usar.
export function diasDevolvidosNoCiclo(pausas, cicloId) {
  return (pausas || [])
    .filter((p) => p.historico_plano_id === cicloId)
    .reduce((total, p) => total + (p.dias_devolvidos || 0), 0);
}
