import { supabase } from '../lib/supabase';

// Horas vazias ('' ou undefined) viram null: fechamento de dia inteiro.
const horaOuNull = (h) => (h ? h : null);

function paramsPeriodo({ dataInicio, dataFim, horaInicio, horaFim }) {
  return {
    p_data_inicio: dataInicio,
    p_data_fim: dataFim,
    p_hora_inicio: horaOuNull(horaInicio),
    p_hora_fim: horaOuNull(horaFim),
  };
}

async function rpc(nome, params) {
  const { data, error } = await (params === undefined ? supabase.rpc(nome) : supabase.rpc(nome, params));
  if (error) throw error;
  return data;
}

export const fechamentoService = {
  async listar(desde) {
    const { data, error } = await supabase
      .from('agenda_fechamentos')
      .select('*')
      .gte('data_fim', desde)
      .order('data_inicio', { ascending: true });
    if (error) throw error;
    return data;
  },

  listarComContagens(desde) {
    return rpc('listar_fechamentos', { p_desde: desde });
  },

  previa(periodo) {
    return rpc('previa_fechamento', paramsPeriodo(periodo));
  },

  criar({ motivo, origem = 'manual', ...periodo }) {
    return rpc('criar_fechamento', { ...paramsPeriodo(periodo), p_motivo: motivo, p_origem: origem });
  },

  // Desmarca as aulas de um fechamento pendente (aplicado_em nulo). Já
  // aplicado: devolve zeros, sem erro.
  aplicar(id) {
    return rpc('aplicar_fechamento', { p_id: id });
  },

  reabrir(id) {
    return rpc('reabrir_fechamento', { p_id: id });
  },

  meusAvisos() {
    return rpc('listar_avisos_fechamento_aluno');
  },
};
