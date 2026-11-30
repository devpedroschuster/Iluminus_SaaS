// Fechamento da agenda: espelha no front a regra do banco (_fechamento_da_aula)
// para o calendário e o agendamento decidirem o que está fechado.
// Datas são comparadas como texto 'yyyy-MM-dd'; horas viram minutos do dia.

const DURACAO_PADRAO_MIN = 60;

function minutos(hora) {
  const [h, m] = String(hora).split(':');
  return Number(h) * 60 + Number(m);
}

function dataStr(date) {
  const mes = String(date.getMonth() + 1).padStart(2, '0');
  const dia = String(date.getDate()).padStart(2, '0');
  return `${date.getFullYear()}-${mes}-${dia}`;
}

function cobreData(f, data) {
  return f.data_inicio <= data && data <= f.data_fim;
}

const temFaixa = (f) => f.hora_inicio != null && f.hora_fim != null;

const FORMATO_SP = new Intl.DateTimeFormat('sv-SE', {
  timeZone: 'America/Sao_Paulo',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit',
  hourCycle: 'h23',
});

// Instante (ISO ou Date) -> relógio de São Paulo 'yyyy-MM-dd HH:mm:ss', para
// comparar como texto com data + horário da aula, igual ao banco, em qualquer
// fuso do navegador.
export function relogioSaoPaulo(instante) {
  const p = Object.fromEntries(
    FORMATO_SP.formatToParts(new Date(instante)).map(({ type, value }) => [type, value]),
  );
  const hora = p.hour === '24' ? '00' : p.hour;
  return `${p.year}-${p.month}-${p.day} ${hora}:${p.minute}:${p.second}`;
}

function horaCompleta(hora) {
  const [h = '00', m = '00', sec = '00'] = String(hora).split(':');
  return `${h.padStart(2, '0')}:${m.padStart(2, '0')}:${sec.slice(0, 2).padStart(2, '0')}`;
}

// Um fechamento só cobre o que começa depois de ser criado (igual ao banco:
// data + horario > criado_em em Brasília): a aula que já tinha começado
// continua valendo. Sem criado_em (dados antigos/testes), cobre.
function criadoAntesDe(f, data, hora) {
  if (!f.criado_em) return true;
  return `${data} ${horaCompleta(hora)}` > relogioSaoPaulo(f.criado_em);
}

// Entre vários fechamentos que cobrem a mesma aula, vale o de menor id (igual ao banco).
function menorId(lista) {
  return lista.reduce((melhor, f) => (melhor === null || f.id < melhor.id ? f : melhor), null);
}

export function fechamentoDaAula(aula, data, fechamentos) {
  const inicio = minutos(aula.horario);
  const fim = inicio + (aula.duracao_minutos ?? DURACAO_PADRAO_MIN);
  return menorId(
    (fechamentos ?? []).filter((f) => {
      if (!cobreData(f, data)) return false;
      if (!criadoAntesDe(f, data, aula.horario)) return false;
      if (!temFaixa(f)) return true;
      return inicio < minutos(f.hora_fim) && fim > minutos(f.hora_inicio);
    }),
  );
}

export function fechamentoDoDiaInteiro(data, fechamentos) {
  return menorId((fechamentos ?? []).filter((f) => !temFaixa(f) && cobreData(f, data)));
}

// Clique na grade: fecha se o dia está fechado inteiro ou se o horário cai na
// faixa [início, fim), e o horário clicado é depois de criado_em. `inicio` é o
// relógio exibido na grade (de São Paulo). Com diaInteiro (clique na visão de
// mês, que representa o dia todo) vale o fechamento de dia inteiro, sem olhar
// criado_em.
export function slotFechado(inicio, fechamentos, { diaInteiro = false } = {}) {
  const data = dataStr(inicio);
  if (diaInteiro) return fechamentoDoDiaInteiro(data, fechamentos);
  const min = inicio.getHours() * 60 + inicio.getMinutes();
  return menorId(
    (fechamentos ?? []).filter((f) => {
      if (!cobreData(f, data)) return false;
      if (!criadoAntesDe(f, data, `${String(inicio.getHours()).padStart(2, '0')}:${String(inicio.getMinutes()).padStart(2, '0')}`)) return false;
      if (!temFaixa(f)) return true;
      return min >= minutos(f.hora_inicio) && min < minutos(f.hora_fim);
    }),
  );
}

function dataLocal(str, hora = '00:00') {
  const [ano, mes, dia] = str.split('-').map(Number);
  const [h, m] = hora.split(':').map(Number);
  return new Date(ano, mes - 1, dia, h, m, 0, 0);
}

export function eventosDeFechamento(fechamentos, inicioVisivel, fimVisivel) {
  const eventos = [];
  const primeiro = dataStr(inicioVisivel);
  const ultimo = dataStr(fimVisivel);
  for (const f of fechamentos ?? []) {
    const de = f.data_inicio > primeiro ? f.data_inicio : primeiro;
    const ate = f.data_fim < ultimo ? f.data_fim : ultimo;
    const faixa = temFaixa(f);
    for (let d = dataLocal(de); dataStr(d) <= ate; d.setDate(d.getDate() + 1)) {
      const dia = dataStr(d);
      eventos.push({
        idUnico: `fechamento-${f.id}-${dia}`,
        title: `⛔ ${f.motivo}`,
        start: faixa ? dataLocal(dia, f.hora_inicio) : dataLocal(dia),
        end: faixa
          ? dataLocal(dia, f.hora_fim)
          : new Date(d.getFullYear(), d.getMonth(), d.getDate(), 23, 59, 59, 999),
        allDay: !faixa,
        isFeriado: true,
        dadosOriginais: { ...f, descricao: f.motivo },
      });
    }
  }
  return eventos;
}

const diaMes = (str) => `${str.slice(8, 10)}/${str.slice(5, 7)}`;
const hhmm = (hora) => String(hora).slice(0, 5);

export function rotuloFechamento(f) {
  const datas =
    f.data_inicio === f.data_fim
      ? diaMes(f.data_inicio)
      : `${diaMes(f.data_inicio)} a ${diaMes(f.data_fim)}`;
  return temFaixa(f) ? `${datas} das ${hhmm(f.hora_inicio)} às ${hhmm(f.hora_fim)}` : datas;
}

// "1 aluna", "2 alunas", "0 aulas".
export function plural(n, singular, pluralTexto) {
  const qtd = n ?? 0;
  return `${qtd} ${qtd === 1 ? singular : pluralTexto}`;
}

// Texto do aviso de fechamento no app da aluna; cada data aparece uma vez.
export function textoAvisoFechamento(aviso) {
  const aulas = aviso.aulas ?? [];
  const datas = [...new Set(aulas.map((a) => a.data_aula))].sort().map(diaMes).join(', ');
  const base = `O estúdio estará fechado ${rotuloFechamento(aviso)} (${aviso.motivo}).`;
  if (!aulas.length) return base;
  return aulas.length === 1
    ? `${base} Sua aula de ${datas} ficou em haver.`
    : `${base} Suas aulas de ${datas} ficaram em haver.`;
}

// Feriados da API que ainda valem importar: de hoje em diante e sem fechamento
// de dia inteiro já cobrindo o dia. Sem a lista de fechamentos (ainda
// carregando ou deu erro) não dá para saber o que já existe: recusa, para não
// duplicar fechamentos.
export function feriadosParaImportar(feriadosApi, fechamentos, hoje) {
  if (!Array.isArray(fechamentos)) {
    throw new Error('Os fechamentos existentes ainda não foram carregados.');
  }
  return (feriadosApi ?? []).filter(
    (f) => f.data >= hoje && !fechamentoDoDiaInteiro(f.data, fechamentos),
  );
}

// Primeiro erro do formulário "Fechar agenda" (ou null). Datas 'yyyy-MM-dd' e
// horas 'HH:mm' comparam como texto.
export function validarFormFechamento({ dataInicio, dataFim, soHoras, horaInicio, horaFim, motivo }, hoje) {
  if (!dataInicio) return 'Informe a data De.';
  const fim = dataFim || dataInicio;
  if (fim < dataInicio) return 'A data Até não pode ser antes de De.';
  if (fim < hoje) return 'O fechamento precisa terminar hoje ou depois.';
  if (soHoras) {
    if (!horaInicio || !horaFim) return 'Informe Das e Às.';
    if (horaFim <= horaInicio) return 'Às precisa ser depois de Das.';
  }
  if (!String(motivo ?? '').trim()) return 'Informe o motivo.';
  return null;
}
