import { useMemo } from 'react';
import { startOfWeek, endOfWeek, startOfMonth, endOfMonth } from 'date-fns';
import {
  buildPresencasIndex, buildFixosIndex, buildLeadsIndex,
  expandirRecorrencia, expandirEventoUnico
} from '../../../utils/calendarioParser';
import { eventosDeFechamento } from '../../../lib/fechamentoAgenda';

export function useEventosCalendario({ aulas, fechamentos, presencasCalendario, matriculasFixas, leadsCalendario, filtroProf, filtroEspaco, currentDate, currentView }) {

  const indexes = useMemo(() => {
    const { map: presencasMap, canceladosMap } = buildPresencasIndex(presencasCalendario || []);
    return {
      presencasMap,
      canceladosMap,
      fixasMap: buildFixosIndex(matriculasFixas || []),
      leadsMap: buildLeadsIndex(leadsCalendario || [])
    };
  }, [presencasCalendario, matriculasFixas, leadsCalendario]);

  const aulasFiltradas = useMemo(() => {
    if (!aulas) return [];
    return aulas.filter(aula => {
      const matchProf = filtroProf === 'todos' || String(aula.professor_id) === String(filtroProf);
      const espacoAula = aula.espaco || 'funcional';
      const matchEspaco = filtroEspaco === 'todos' || espacoAula === filtroEspaco;
      return matchProf && matchEspaco;
    });
  }, [aulas, filtroProf, filtroEspaco]);

  const limitesVisiveis = useMemo(() => {
    if (currentView === 'day') {
      return { inicio: currentDate, fim: currentDate };
    } else if (currentView === 'week') {
      return {
        inicio: startOfWeek(currentDate, { weekStartsOn: 0 }),
        fim: endOfWeek(currentDate, { weekStartsOn: 0 })
      };
    } else {
      return {
        inicio: startOfWeek(startOfMonth(currentDate), { weekStartsOn: 0 }),
        fim: endOfWeek(endOfMonth(currentDate), { weekStartsOn: 0 })
      };
    }
  }, [currentDate, currentView]);

  // Só os dias visíveis: um fechamento longo (férias) não vira centenas de eventos.
  const eventosFechamentos = useMemo(
    () => eventosDeFechamento(fechamentos || [], limitesVisiveis.inicio, limitesVisiveis.fim),
    [fechamentos, limitesVisiveis]
  );

  return useMemo(() => {
    if (!aulasFiltradas.length) return eventosFechamentos;

    const eventosGerados = [...eventosFechamentos];
    const { inicio, fim } = limitesVisiveis;

    aulasFiltradas.forEach(aula => {
      if (aula.eh_recorrente) {
        eventosGerados.push(...expandirRecorrencia(aula, inicio, fim, fechamentos, indexes));
      } else if (aula.data_especifica) {
        eventosGerados.push(...expandirEventoUnico(aula, fechamentos, indexes));
      }
    });

    return eventosGerados;
  }, [aulasFiltradas, limitesVisiveis, eventosFechamentos, fechamentos, indexes]);
}
