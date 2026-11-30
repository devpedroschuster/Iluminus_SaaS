import { describe, it, expect } from 'vitest';
import { buildFixosIndex, expandirRecorrencia, expandirEventoUnico } from './calendarioParser';

// ILU-114: o fixo some da grade nas datas da pausa (inclusive pausas já
// encerradas, para o histórico da semana passada não mostrar quem não veio) e
// volta sozinho, porque a matrícula continua em agenda_fixa.
describe('expandirRecorrencia com plano pausado', () => {
  const aula = { id: 1, atividade: 'Ballet', dia_semana: 'segunda-feira', horario: '19:00', duracao_minutos: 60 };
  const indices = (pausas) => ({
    fixasMap: buildFixosIndex([{ aula_id: 1, alunos: { id: 7, nome_completo: 'Ana', periodo: { inicio: '2026-01-01', fim: '2026-12-31' }, pausas } }]),
    presencasMap: {},
    canceladosMap: {},
    leadsMap: {},
  });
  const nomesNaSegunda = (dia, pausas) => {
    const data = new Date(`${dia}T12:00:00`);
    return expandirRecorrencia(aula, data, data, [], indices(pausas))[0].alunosAgendados.map((a) => a.nome);
  };

  it('esconde o fixo em uma data dentro da pausa', () => {
    expect(nomesNaSegunda('2026-11-16', [{ data_inicio: '2026-11-10', data_retorno: null }])).toEqual([]);
  });

  it('mostra o fixo antes da pausa e a partir do dia da volta', () => {
    const pausas = [{ data_inicio: '2026-11-10', data_retorno: '2026-11-23' }];
    expect(nomesNaSegunda('2026-11-09', pausas)).toEqual(['Ana']);
    expect(nomesNaSegunda('2026-11-16', pausas)).toEqual([]);
    expect(nomesNaSegunda('2026-11-23', pausas)).toEqual(['Ana']);
  });

  it('aluno sem pausa continua aparecendo', () => {
    expect(nomesNaSegunda('2026-11-16', undefined)).toEqual(['Ana']);
  });
});

// ILU-127 (entrega 6): as datas do fixo vêm de `periodo` (o plano da modalidade).
describe('expandirRecorrencia com o período do plano', () => {
  const aula = { id: 1, atividade: 'Ballet', dia_semana: 'segunda-feira', horario: '19:00', duracao_minutos: 60 };
  const nomesNaSegunda = (dia, aluno) => {
    const data = new Date(`${dia}T12:00:00`);
    const indices = {
      fixasMap: buildFixosIndex([{ aula_id: 1, alunos: { id: 7, nome_completo: 'Ana', ...aluno } }]),
      presencasMap: {}, canceladosMap: {}, leadsMap: {},
    };
    return expandirRecorrencia(aula, data, data, [], indices)[0].alunosAgendados.map((a) => a.nome);
  };
  const periodo = { inicio: '2026-11-02', fim: '2026-11-23' };

  it('antes do início do plano, o fixo não aparece', () => {
    expect(nomesNaSegunda('2026-10-26', { periodo })).toEqual([]);
  });

  it('depois do fim do plano, o fixo aparece com aviso', () => {
    expect(nomesNaSegunda('2026-11-30', { periodo })).toEqual(['⚠️ Ana']);
  });

  it('dentro do período, aparece normal', () => {
    expect(nomesNaSegunda('2026-11-16', { periodo })).toEqual(['Ana']);
  });

  it('as colunas antigas da cópia não decidem mais', () => {
    const antigo = { data_inicio_plano: '2026-11-02', data_fim_plano: '2026-11-23' };
    expect(nomesNaSegunda('2026-10-26', antigo)).toEqual(['Ana']);
    expect(nomesNaSegunda('2026-11-30', antigo)).toEqual(['Ana']);
  });
});

// Fechamento da agenda: dia inteiro ou faixa de horas some com a ocorrência.
describe('expandirRecorrencia com fechamentos', () => {
  const idx = { fixasMap: {}, presencasMap: {}, canceladosMap: {}, leadsMap: {} };
  const aula18 = { id: 1, atividade: 'Ballet', dia_semana: 'segunda-feira', horario: '18:00', duracao_minutos: 60 };
  const aula20 = { id: 2, atividade: 'Jazz', dia_semana: 'segunda-feira', horario: '20:00', duracao_minutos: 60 };
  const dia = new Date('2026-11-16T12:00:00');

  it('fechamento de dia inteiro remove a ocorrência', () => {
    const f = [{ id: 1, data_inicio: '2026-11-16', data_fim: '2026-11-16', hora_inicio: null, hora_fim: null }];
    expect(expandirRecorrencia(aula18, dia, dia, f, idx)).toEqual([]);
  });

  it('faixa 18:30-19:00 remove a aula das 18:00 e mantém a das 20:00', () => {
    const f = [{ id: 1, data_inicio: '2026-11-16', data_fim: '2026-11-16', hora_inicio: '18:30', hora_fim: '19:00' }];
    expect(expandirRecorrencia(aula18, dia, dia, f, idx)).toEqual([]);
    expect(expandirRecorrencia(aula20, dia, dia, f, idx)).toHaveLength(1);
  });
});

describe('expandirEventoUnico com fechamentos', () => {
  it('evento único em dia fechado some', () => {
    const aula = { id: 3, atividade: 'Workshop', data_especifica: '2026-11-16', horario: '10:00', duracao_minutos: 60 };
    const f = [{ id: 1, data_inicio: '2026-11-16', data_fim: '2026-11-16', hora_inicio: null, hora_fim: null }];
    expect(expandirEventoUnico(aula, f, { fixasMap: {} })).toEqual([]);
  });
});
