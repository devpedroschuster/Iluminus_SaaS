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
      if (!temFaixa(f)) return true;
      return inicio < minutos(f.hora_fim) && fim > minutos(f.hora_inicio);
    }),
  );
}

export function fechamentoDoDiaInteiro(data, fechamentos) {
  return menorId((fechamentos ?? []).filter((f) => !temFaixa(f) && cobreData(f, data)));
}

// Clique na grade: fecha se o dia está fechado inteiro ou se o horário cai na faixa [início, fim).
export function slotFechado(inicio, fechamentos) {
  const data = dataStr(inicio);
  const min = inicio.getHours() * 60 + inicio.getMinutes();
  return menorId(
    (fechamentos ?? []).filter((f) => {
      if (!cobreData(f, data)) return false;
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

// Feriados da API que ainda valem importar: de hoje em diante e sem fechamento
// de dia inteiro já cobrindo o dia.
export function feriadosParaImportar(feriadosApi, fechamentos, hoje) {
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
