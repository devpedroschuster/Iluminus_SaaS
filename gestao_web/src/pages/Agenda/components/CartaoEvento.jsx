import React from 'react';
import { Users, Check, Ban } from 'lucide-react';

// Fechamento da agenda (eventosDeFechamento, isFeriado): só o motivo, sem
// lotação nem lista de alunas, para não parecer uma aula.
function CartaoFechamento({ event }) {
  return (
    <div
      className="h-full flex flex-col p-1 overflow-hidden relative pointer-events-none"
      title={`${event.title}\nAgenda fechada`}
    >
      <div className="font-extrabold text-[11px] leading-tight truncate tracking-tight">{event.title}</div>
      <div className="flex items-center gap-1 text-[9px] font-black uppercase tracking-wide opacity-80 mt-0.5">
        <Ban size={9} />
        Agenda fechada
      </div>
    </div>
  );
}

// Cartão de um evento da grade (aula ou fechamento).
export default function CartaoEvento({ event }) {
  if (event.isFeriado) return <CartaoFechamento event={event} />;

  const agendados = event.alunosAgendados?.length || 0;
  const capacidade = event.dadosOriginais?.capacidade || 15;
  const isLotado = agendados >= capacidade;
  const porcentagem = Math.min((agendados / capacidade) * 100, 100);

  return (
    <div
      className="h-full flex flex-col p-1 overflow-hidden relative pointer-events-none"
      title={`${event.title}\nProf: ${event.dadosOriginais?.professores?.nome || 'N/A'}`}
    >
      <div className="flex justify-between items-start gap-1 mb-1.5 shrink-0">
        <div className="font-extrabold text-[11px] leading-tight drop-shadow-sm truncate tracking-tight">
          {event.title}
        </div>
        <span
          className={`flex items-center gap-0.5 text-[9px] font-black px-1.5 py-0.5 rounded-md shadow-sm shrink-0 ${
            isLotado ? 'bg-destructive text-destructive-foreground' : 'bg-background/60 text-foreground/80'
          }`}
        >
          <Users size={9} />
          {agendados}/{capacidade}
        </span>
      </div>

      <div className="w-full h-1 bg-black/10 rounded-full mb-1.5 shrink-0 overflow-hidden">
        <div
          className={`h-full rounded-full transition-all duration-500 ${isLotado ? 'bg-destructive' : 'bg-white/80'}`}
          style={{ width: `${porcentagem}%` }}
        />
      </div>

      {event.alunosAgendados && event.alunosAgendados.length > 0 && (
        <div className="flex-1 flex flex-col overflow-hidden min-h-0 gap-[2px]">
          {event.alunosAgendados.slice(0, 2).map((item, idx) => {
            const nome = typeof item === 'string' ? item : item.nome;
            const isLead = typeof item === 'object' && item.isLead;
            const presente = typeof item === 'object' && item.presente;

            return (
              <div
                key={idx}
                className={`text-[10px] leading-tight flex items-center gap-1.5 font-medium overflow-hidden shrink-0 ${
                  isLead ? 'opacity-100' : 'opacity-90'
                }`}
              >
                {isLead ? (
                  <span className="text-[7px] leading-[1] font-black bg-amber-400/90 text-amber-950 px-1 py-0.5 rounded-[3px] shrink-0">
                    LEAD
                  </span>
                ) : presente ? (
                  <Check size={9} strokeWidth={3} className="text-success shrink-0" />
                ) : (
                  <div className="w-1 h-1 rounded-full bg-current opacity-50 shrink-0"></div>
                )}
                <span
                  className={`truncate min-w-0 ${
                    isLead ? 'font-bold underline decoration-amber-400/40' : presente ? 'font-bold text-success' : ''
                  }`}
                  title={nome}
                >
                  {nome}
                </span>
              </div>
            );
          })}

          {event.alunosAgendados.length > 2 && (() => {
            const resto = event.alunosAgendados.slice(2);
            const leadsResto = resto.filter(a => typeof a === 'object' && a.isLead).length;

            return (
              <div className="text-[9px] font-bold opacity-75 mt-0.5 shrink-0 truncate">
                + {resto.length} {leadsResto > 0
                  ? `(${leadsResto} lead${leadsResto > 1 ? 's' : ''})`
                  : 'aluno(s)'}
              </div>
            );
          })()}
        </div>
      )}
    </div>
  );
}
