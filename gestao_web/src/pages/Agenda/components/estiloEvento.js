import { PALETA_CORES } from '../../../lib/constants';

// Busca de aluno na Agenda: "Ver na agenda" destaca a aula (idUnico =
// `${aula.id}-${yyyy-MM-dd}`) por alguns segundos. O contorno vai no estilo
// inline (outline): um `ring` do Tailwind usa box-shadow e seria sobrescrito
// pelo boxShadow inline abaixo. A classe `aula-destacada` só marca o evento
// para a Agenda rolar até ele.
const CLASSE_AULA_DESTACADA = 'aula-destacada';
const ESTILO_DESTAQUE = {
  outline: '3px solid hsl(var(--primary))',
  outlineOffset: '2px',
  zIndex: 10,
};

// Fechamento da agenda (dia inteiro ou faixa de horas): cinza apagado com a
// borda vermelha, para não parecer uma aula. Objeto de módulo: o mesmo para
// todo evento de fechamento.
const ESTILO_FECHAMENTO = {
  className: '!rounded-xl evento-fechamento border border-destructive/30',
  style: {
    backgroundColor: 'hsl(var(--muted))',
    color: 'hsl(var(--destructive))',
    borderLeft: '5px solid hsl(var(--destructive))',
    backgroundImage:
      'repeating-linear-gradient(135deg, transparent 0 8px, hsl(var(--destructive) / 0.08) 8px 16px)',
    boxShadow: 'none',
    cursor: 'default',
    overflow: 'hidden',
  },
};

export function estiloDoEvento(event, idDestacado) {
  if (event.isFeriado) return ESTILO_FECHAMENTO;

  const corDB = event.dadosOriginais?.cor || 'laranja';
  const corTema = PALETA_CORES.find((c) => c.id === corDB) || PALETA_CORES[0];
  const agendados = event.alunosAgendados?.length || 0;
  const capacidade = event.dadosOriginais?.capacidade || 15;
  const isLotado = agendados >= capacidade;
  const destacado = !!idDestacado && event.idUnico === idDestacado;

  return {
    className: `!rounded-xl transition-all duration-200 border border-white/10 ${isLotado ? 'opacity-85 grayscale-[15%]' : ''}${destacado ? ` ${CLASSE_AULA_DESTACADA}` : ''}`,
    style: {
      backgroundColor: corTema.bg,
      color: corTema.text,
      borderLeft: `5px solid ${corTema.border}`,
      boxShadow: '0 4px 6px -1px rgba(0, 0, 0, 0.05)',
      cursor: 'pointer',
      overflow: 'hidden',
      ...(destacado ? ESTILO_DESTAQUE : {}),
    },
  };
}
