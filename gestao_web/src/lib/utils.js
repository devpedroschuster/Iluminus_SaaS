import { metaSemanal } from './planosAluno';

/**
 * Valor que uma mensalidade representa, considerando o congelamento do
 * ILU-29: `valor_pago` só é preenchido por ação explícita (pagamento
 * confirmado ou lançamento manual), nunca derivado automaticamente — por
 * isso ele vale independente do `status`. Na ausência dele, usa o
 * `valor_esperado` congelado no momento da criação da mensalidade (imune a
 * edições posteriores no preço do plano) e só cai para o preço vigente do
 * plano em linhas legadas que ainda não têm esse campo.
 */
export const valorDevidoMensalidade = (mensalidade) => {
  if (!mensalidade) return 0;
  if (mensalidade.valor_pago != null) return Number(mensalidade.valor_pago);
  return Number(mensalidade.valor_esperado ?? mensalidade.planos?.preco ?? 0);
};

export const formatarMoeda = (valor) => {
  return new Intl.NumberFormat('pt-BR', {
    style: 'currency',
    currency: 'BRL'
  }).format(valor || 0);
};

/**
 * Converte uma string em formato brasileiro (ex.: "1.500,90") para número.
 * Contraparte de `formatarValorInput` — os campos de valor pago sempre
 * pré-preenchem via `formatarValorInput`, então o texto chega aqui sempre
 * no mesmo formato, mesmo quando o usuário não edita o campo (ILU-28).
 */
export const parseValorMoeda = (texto) => {
  return parseFloat(String(texto ?? '').replace(/\./g, '').replace(',', '.'));
};

/**
 * Formata um número para exibição em um campo de texto editável (sem o
 * prefixo "R$" de `formatarMoeda`), sempre em formato brasileiro — para que
 * o texto pré-preenchido seja compatível com o parse de `parseValorMoeda`.
 */
export const formatarValorInput = (valor) => {
  if (valor == null || valor === '') return '';
  return Number(valor).toLocaleString('pt-BR', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
};

export const formatarData = (data, comHora = false) => {
  if (!data) return '-';
  const options = {
    day: '2-digit',
    month: '2-digit',
    year: 'numeric',
    timeZone: 'America/Sao_Paulo'
  };
  if (comHora) {
    options.hour = '2-digit';
    options.minute = '2-digit';
  }
  const dataSegura = typeof data === 'string' && data.length === 10
    ? data + 'T12:00:00'
    : data;
  return new Intl.DateTimeFormat('pt-BR', options).format(new Date(dataSegura));
};

export const paraUTC = (ano, mes, dia = 1) => {
  return new Date(Date.UTC(ano, mes, dia)).toISOString().split('T')[0];
};

/**
 * Data de "hoje" no formato 'AAAA-MM-DD', calculada no fuso de Brasília
 * (America/Sao_Paulo) em vez de UTC (ILU-19). `new Date().toISOString()`
 * sempre usa UTC — como o Brasil é UTC-3, entre ~21h e meia-noite no
 * horário de Brasília a data-calendário em UTC já virou o dia seguinte,
 * fazendo comparações/gravações de "hoje" errarem por um dia nesse
 * intervalo (vencimento marcado como atrasado cedo demais, data de
 * matrícula/pagamento gravada com um dia a mais, etc).
 */
export const hojeBrasilia = () => {
  const partes = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'America/Sao_Paulo',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).formatToParts(new Date());
  const mapa = Object.fromEntries(partes.map((p) => [p.type, p.value]));
  return `${mapa.year}-${mapa.month}-${mapa.day}`;
};

/**
 * Dias de calendário entre duas datas 'AAAA-MM-DD' (positivo se `ate` vem
 * depois). É a mesma conta das Notificações; o Dashboard contava horas até
 * o meio-dia do vencimento e arredondava para cima, mostrando um dia a mais.
 */
export const diasEntre = (de, ate) =>
  Math.round((new Date(`${ate}T12:00:00Z`) - new Date(`${de}T12:00:00Z`)) / 86400000);

/**
 * Dias até o próximo aniversário a partir de `hojeIso` ('AAAA-MM-DD'): 0 no
 * dia, e um aniversário que já passou neste ano conta para o ano seguinte
 * (no fim de dezembro, um aniversário em janeiro não fica negativo).
 */
export const diasAteAniversario = (dataNascimento, hojeIso) => {
  const [, mes, dia] = dataNascimento.split('-');
  const ano = Number(hojeIso.slice(0, 4));
  const dias = diasEntre(hojeIso, `${ano}-${mes}-${dia}`);
  return dias >= 0 ? dias : diasEntre(hojeIso, `${ano + 1}-${mes}-${dia}`);
};

/**
 * Texto do status de uma mensalidade na Área do Aluno: "Pago", "Atrasado"
 * (vencimento antes de hoje em Brasília) ou "Pendente" — mesma regra do
 * Financeiro (ILU-96). Compara datas 'AAAA-MM-DD', não instantes:
 * `new Date('AAAA-MM-DD')` é meia-noite UTC (21h da véspera em Brasília),
 * o que marcava "Atrasado" no próprio dia do vencimento.
 */
export const statusMensalidadeAluno = (status, dataVencimento) => {
  if (status === 'pago') return 'Pago';
  return dataVencimento && dataVencimento < hojeBrasilia() ? 'Atrasado' : 'Pendente';
};

/**
 * Calcula a data de fim de um ciclo de plano a partir da data de início e
 * da duração em meses, subtraindo 1 dia do resultado (ILU-30) — assim o
 * ciclo cobre exatamente `duracaoMeses` meses corridos e o próximo ciclo
 * pode começar no dia seguinte sem sobrepor nem deixar lacuna. Usada tanto
 * no cadastro (NovoAluno) quanto na renovação (ModalRenovarPlano), que
 * antes tinham fórmulas divergentes.
 */
export const calcularFimPlano = (dataInicioStr, duracaoMeses) => {
  const data = new Date(dataInicioStr + 'T12:00:00');
  data.setMonth(data.getMonth() + (duracaoMeses || 1));
  data.setDate(data.getDate() - 1);
  return data.toISOString().split('T')[0];
};

/**
 * Dado o histórico de planos (historico_planos) de um aluno, retorna o
 * ciclo vigente: o que cobre a data de hoje ou, na ausência de um que
 * cubra (ex.: venceu e ainda não foi renovado), o de início mais recente
 * entre os não cancelados. Fonte única usada tanto pela tela de perfil
 * quanto pela sincronização dos campos desnormalizados em `alunos`.
 */
export const derivarPlanoVigente = (planos) => {
  if (!Array.isArray(planos) || planos.length === 0) return null;
  const hojeStr = hojeBrasilia();
  const naoCancelados = planos.filter(p => p.status !== 'cancelado');

  const vigentesPorData = naoCancelados
    .filter(p => p.data_inicio <= hojeStr && p.data_fim >= hojeStr)
    .sort((a, b) => (a.data_inicio < b.data_inicio ? 1 : -1));
  if (vigentesPorData.length > 0) return vigentesPorData[0];

  const maisRecente = [...naoCancelados]
    .sort((a, b) => (a.data_inicio < b.data_inicio ? 1 : -1));
  return maisRecente[0] ?? null;
};

/**
 * Indica se a mensalidade é a cobrança única de um ciclo à vista — a que
 * matricular_aluno / renovar_plano_aluno / NovoAluno criam com a descrição
 * "Pagamento integral do plano" (a matrícula prefixa o nome do plano). Usado
 * para não confundi-la com as mensais redundantes ao limpar um ciclo
 * editado para à vista (ILU-70).
 */
export const ehCobrancaIntegralDoCiclo = (mensalidade) =>
  (mensalidade?.descricao || '').includes('Pagamento integral do plano');

/**
 * `planos.frequencia_semanal` é integer (aulas por semana). Plano livre usa
 * 999, o mesmo valor de "Ilimitado (Livre)" em `regras_acesso` (ILU-68).
 */
export const FREQUENCIA_LIVRE = 999;

export const formatarFrequenciaSemanal = (frequencia) => {
  if (frequencia === null || frequencia === undefined || frequencia === '') return '';
  const n = Number(frequencia);
  return n === FREQUENCIA_LIVRE ? 'Livre' : `${n}x por semana`;
};

/**
 * Plano sem limite semanal (ILU-71). `is_plano_livre` é a flag que o
 * repasse usa; a frequência 999 é o que o seletor de /planos grava como
 * "Livre" — os dois andam juntos (planosService.salvar sincroniza).
 */
export const ehPlanoLivre = (plano) =>
  !!plano && (plano.is_plano_livre === true || Number(plano.frequencia_semanal) >= FREQUENCIA_LIVRE);

/**
 * Frequência média (%) dos alunos na semana: presenças ÷ meta semanal dos
 * planos válidos (`metaSemanal`: soma dos planos não livres), limitada a 100%
 * por aluno. Alunos só com plano livre não têm meta e ficam fora da média
 * (ILU-71). Sem plano, a meta é 1 aula. `alunos[].planos_aluno` traz os planos
 * do aluno com `planos(...)` embutido.
 * Retorna string com 1 casa (ex.: '66.7') ou 0 quando ninguém tem meta.
 */
export const calcularFrequenciaMedia = (alunos, presencasPorAluno, hoje) => {
  const comMeta = (alunos || [])
    .map(aluno => ({ aluno, meta: metaSemanal(aluno.planos_aluno, hoje) }))
    .filter(({ meta }) => meta !== null);
  if (comMeta.length === 0) return 0;
  const soma = comMeta.reduce((acc, { aluno, meta }) => {
    const real = presencasPorAluno.get(aluno.id) || 0;
    return acc + Math.min(real / meta, 1);
  }, 0);
  return ((soma / comMeta.length) * 100).toFixed(1);
};

/**
 * Distribuição de alunos por área (Dança, Funcional, Combo) a partir dos vínculos
 * `alunos_modalidades` do aluno × mapa id → área da modalidade.
 * `danca`/`funcional`/`ambos`/`semModalidade` são grupos exclusivos: quem faz
 * as duas áreas conta só no combo (`ambos`), não em Dança nem em Funcional,
 * e os quatro somam `total`. `bolsistas` é um recorte à parte (ILU-11): um
 * bolsista pode estar em qualquer área; `pagantes` = `total` − `bolsistas`.
 */
export const contarAlunosPorArea = (alunos, areaById) => {
  let danca = 0, funcional = 0, ambos = 0, semModalidade = 0, bolsistas = 0;

  for (const aluno of alunos || []) {
    const ids = (aluno.alunos_modalidades || []).map(m => m.modalidade_id);
    const areas = new Set(ids.map(id => areaById[id]).filter(Boolean));
    const temDanca     = areas.has('Dança');
    const temFuncional = areas.has('Funcional');

    if (temDanca && temFuncional) ambos++;
    else if (temDanca)            danca++;
    else if (temFuncional)        funcional++;
    else                          semModalidade++;

    if (aluno.bolsista) bolsistas++;
  }

  const total = danca + funcional + ambos + semModalidade;
  return {
    danca, funcional, ambos, semModalidade, bolsistas,
    total,
    pagantes: total - bolsistas,
  };
};

export const validarEmail = (email) => {
  const regex = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
  return regex.test(email);
};

export const validarCPF = (cpf) => {
  cpf = cpf.replace(/[^\d]/g, '');
  if (cpf.length !== 11 || /^(\d)\1+$/.test(cpf)) return false;
  let soma = 0;
  let resto;
  for (let i = 1; i <= 9; i++) {
    soma += parseInt(cpf.substring(i - 1, i)) * (11 - i);
  }
  resto = (soma * 10) % 11;
  if (resto === 10 || resto === 11) resto = 0;
  if (resto !== parseInt(cpf.substring(9, 10))) return false;
  soma = 0;
  for (let i = 1; i <= 10; i++) {
    soma += parseInt(cpf.substring(i - 1, i)) * (12 - i);
  }
  resto = (soma * 10) % 11;
  if (resto === 10 || resto === 11) resto = 0;
  if (resto !== parseInt(cpf.substring(10, 11))) return false;
  return true;
};

export const formatarCPF = (cpf) => {
  if (!cpf) return '';
  cpf = cpf.replace(/\D/g, '');
  return cpf.replace(/(\d{3})(\d{3})(\d{3})(\d{2})/, '$1.$2.$3-$4');
};

export const formatarTelefone = (telefone) => {
  if (!telefone) return '';
  telefone = telefone.replace(/\D/g, '');
  if (telefone.length === 11) {
    return telefone.replace(/(\d{2})(\d{5})(\d{4})/, '($1) $2-$3');
  }
  return telefone.replace(/(\d{2})(\d{4})(\d{4})/, '($1) $2-$3');
};

// ILU-76: status do acesso do aluno ao app.
// - senha_antiga: login criado antes de o sistema registrar quando gerou a
//   senha (`acesso_gerado_em` nulo) e ainda no primeiro acesso — são as contas
//   criadas com a senha fixa pública do ILU-32, que precisam de senha nova (ILU-77).
// - provisoria: senha gerada pelo sistema, aguardando o aluno entrar e trocar.
// - ativo: o aluno já definiu a própria senha (primeiro_acesso = false).
export const STATUS_ACESSO_APP = {
  sem_acesso:   { label: 'Sem acesso',       tone: 'neutral' },
  senha_antiga: { label: 'Senha antiga',     tone: 'destructive' },
  provisoria:   { label: 'Senha provisória', tone: 'warning' },
  ativo:        { label: 'Ativo',            tone: 'success' },
};

export const statusAcessoApp = (aluno) => {
  if (!aluno?.auth_id) return 'sem_acesso';
  if (aluno.primeiro_acesso === false) return 'ativo';
  return aluno.acesso_gerado_em ? 'provisoria' : 'senha_antiga';
};

// ILU-76: texto que o admin copia para mandar ao aluno junto com a senha
// provisória. `tipo`: 'novo' (acesso criado) ou 'nova_senha' (redefinida).
export const montarInstrucoesAcesso = ({ nome, email, senha, origem, tipo }) => {
  const primeiroNome = (nome ?? '').trim().split(/\s+/)[0];
  const saudacao = primeiroNome ? `Olá ${primeiroNome}!` : 'Olá!';
  const abertura = tipo === 'nova_senha'
    ? 'Sua senha de acesso ao app do Espaço Iluminus foi redefinida. A senha anterior não funciona mais.'
    : 'Seu acesso ao app do Espaço Iluminus foi criado.';
  return `${saudacao}\n${abertura}\n\n` +
    `Acesse: ${origem}\nLogin: ${email}\nSenha provisória: ${senha}\n\n` +
    'O sistema pedirá para você criar uma nova senha no primeiro acesso.';
};

export const coresStatus = {
  pago:     { bg: 'bg-success-soft', text: 'text-success-soft-foreground' },
  pendente: { bg: 'bg-warning-soft', text: 'text-warning-soft-foreground' },
  atrasado: { bg: 'bg-destructive-soft', text: 'text-destructive-soft-foreground' },
  ativo:    { bg: 'bg-success-soft', text: 'text-success-soft-foreground' },
  inativo:  { bg: 'bg-muted', text: 'text-muted-foreground' },
};