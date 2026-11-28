import { describe, it, expect } from 'vitest';
import {
  fechamentoDaAula,
  fechamentoDoDiaInteiro,
  slotFechado,
  feriadosParaImportar,
  eventosDeFechamento,
  rotuloFechamento,
  validarFormFechamento,
} from './fechamentoAgenda';

const fech = (extra) => ({
  id: 1,
  data_inicio: '2026-12-07',
  data_fim: '2026-12-07',
  hora_inicio: null,
  hora_fim: null,
  motivo: 'Recesso',
  origem: 'manual',
  aplicado_em: null,
  ...extra,
});

const aula = { horario: '18:00:00', duracao_minutos: 60 };

describe('fechamentoDaAula', () => {
  it('dia inteiro fecha a aula', () => {
    const f = fech();
    expect(fechamentoDaAula(aula, '2026-12-07', [f])).toBe(f);
  });

  it('faixa que sobrepõe fecha', () => {
    const f = fech({ hora_inicio: '18:30:00', hora_fim: '19:00:00' });
    expect(fechamentoDaAula(aula, '2026-12-07', [f])).toBe(f);
  });

  it('faixa que começa quando a aula termina não fecha', () => {
    const f = fech({ hora_inicio: '19:00:00', hora_fim: '20:00:00' });
    expect(fechamentoDaAula(aula, '2026-12-07', [f])).toBeNull();
  });

  it('faixa que termina quando a aula começa não fecha', () => {
    const f = fech({ hora_inicio: '17:00:00', hora_fim: '18:00:00' });
    expect(fechamentoDaAula(aula, '2026-12-07', [f])).toBeNull();
  });

  it('período cobre o dia no meio', () => {
    const f = fech({ data_inicio: '2026-12-06', data_fim: '2026-12-08' });
    expect(fechamentoDaAula(aula, '2026-12-07', [f])).toBe(f);
  });

  it('sem duracao_minutos usa 60', () => {
    const f = fech({ hora_inicio: '18:59:00', hora_fim: '20:00:00' });
    expect(fechamentoDaAula({ horario: '18:00:00' }, '2026-12-07', [f])).toBe(f);
  });

  it('entre dois fechamentos, o de menor id', () => {
    const a = fech({ id: 5 });
    const b = fech({ id: 2 });
    expect(fechamentoDaAula(aula, '2026-12-07', [a, b])).toBe(b);
  });

  it('fora do período não fecha', () => {
    expect(fechamentoDaAula(aula, '2026-12-08', [fech()])).toBeNull();
  });
});

describe('fechamentoDoDiaInteiro', () => {
  it('faixa não conta', () => {
    const f = fech({ hora_inicio: '14:00:00', hora_fim: '18:00:00' });
    expect(fechamentoDoDiaInteiro('2026-12-07', [f])).toBeNull();
  });

  it('período conta', () => {
    const f = fech({ data_inicio: '2026-12-06', data_fim: '2026-12-08' });
    expect(fechamentoDoDiaInteiro('2026-12-07', [f])).toBe(f);
  });
});

describe('slotFechado', () => {
  const f = fech({ hora_inicio: '14:00:00', hora_fim: '18:00:00' });

  it('dentro da faixa fecha', () => {
    expect(slotFechado(new Date(2026, 11, 7, 14, 30), [f])).toBe(f);
  });

  it('no fim da faixa não fecha', () => {
    expect(slotFechado(new Date(2026, 11, 7, 18, 0), [f])).toBeNull();
  });

  it('dia inteiro fecha qualquer hora', () => {
    const d = fech();
    expect(slotFechado(new Date(2026, 11, 7, 9, 0), [d])).toBe(d);
  });
});

describe('eventosDeFechamento', () => {
  it('período vira um evento allDay por dia visível', () => {
    const f = fech({ id: 3, data_inicio: '2026-12-06', data_fim: '2026-12-08' });
    const eventos = eventosDeFechamento([f], new Date(2026, 11, 7), new Date(2026, 11, 13));
    expect(eventos).toHaveLength(2);
    expect(eventos.every((e) => e.allDay && e.isFeriado)).toBe(true);
    expect(eventos[0].idUnico).toBe('fechamento-3-2026-12-07');
    expect(eventos[0].title).toBe('⛔ Recesso');
    expect(eventos[0].dadosOriginais.descricao).toBe('Recesso');
    expect(eventos[1].idUnico).toBe('fechamento-3-2026-12-08');
  });

  it('faixa vira evento com início e fim na faixa', () => {
    const f = fech({ hora_inicio: '14:00:00', hora_fim: '18:00:00' });
    const eventos = eventosDeFechamento([f], new Date(2026, 11, 7), new Date(2026, 11, 13));
    expect(eventos).toHaveLength(1);
    expect(eventos[0].allDay).toBe(false);
    expect(eventos[0].start).toEqual(new Date(2026, 11, 7, 14, 0));
    expect(eventos[0].end).toEqual(new Date(2026, 11, 7, 18, 0));
  });
});

describe('rotuloFechamento', () => {
  it('período', () => {
    expect(rotuloFechamento(fech({ data_inicio: '2026-12-20', data_fim: '2027-01-10' }))).toBe('20/12 a 10/01');
  });
  it('um dia', () => {
    expect(rotuloFechamento(fech({ data_inicio: '2026-12-25', data_fim: '2026-12-25' }))).toBe('25/12');
  });
  it('um dia com faixa', () => {
    expect(
      rotuloFechamento(fech({ data_inicio: '2026-11-26', data_fim: '2026-11-26', hora_inicio: '14:00:00', hora_fim: '18:00:00' })),
    ).toBe('26/11 das 14:00 às 18:00');
  });
  it('período com faixa', () => {
    expect(
      rotuloFechamento(fech({ data_inicio: '2026-12-01', data_fim: '2026-12-05', hora_inicio: '18:00:00', hora_fim: '22:00:00' })),
    ).toBe('01/12 a 05/12 das 18:00 às 22:00');
  });
});

describe('validarFormFechamento', () => {
  const ok = { dataInicio: '2026-12-07', dataFim: '2026-12-07', soHoras: false, horaInicio: '', horaFim: '', motivo: 'Recesso' };
  const hoje = '2026-12-01';

  it('aceita um fechamento válido', () => {
    expect(validarFormFechamento(ok, hoje)).toBeNull();
  });
  it('exige a data De', () => {
    expect(validarFormFechamento({ ...ok, dataInicio: '' }, hoje)).toBe('Informe a data De.');
  });
  it('Até não pode ser antes de De', () => {
    expect(validarFormFechamento({ ...ok, dataFim: '2026-12-06' }, hoje)).toBe('A data Até não pode ser antes de De.');
  });
  it('Até precisa ser hoje ou depois', () => {
    expect(validarFormFechamento({ ...ok, dataInicio: '2026-11-20', dataFim: '2026-11-30' }, hoje))
      .toBe('O fechamento precisa terminar hoje ou depois.');
  });
  it('com horas, exige Das e Às e Às depois de Das', () => {
    const h = { ...ok, soHoras: true };
    expect(validarFormFechamento(h, hoje)).toBe('Informe Das e Às.');
    expect(validarFormFechamento({ ...h, horaInicio: '10:00', horaFim: '10:00' }, hoje)).toBe('Às precisa ser depois de Das.');
    expect(validarFormFechamento({ ...h, horaInicio: '10:00', horaFim: '12:00' }, hoje)).toBeNull();
  });
  it('ignora horas quando não é só algumas horas', () => {
    expect(validarFormFechamento({ ...ok, horaInicio: '12:00', horaFim: '10:00' }, hoje)).toBeNull();
  });
  it('exige o motivo', () => {
    expect(validarFormFechamento({ ...ok, motivo: '  ' }, hoje)).toBe('Informe o motivo.');
  });
});

describe('feriadosParaImportar', () => {
  const hoje = '2026-11-20';
  const api = [
    { data: '2026-11-02', nome: 'Finados' },
    { data: '2026-11-20', nome: 'Consciência Negra' },
    { data: '2026-12-25', nome: 'Natal' },
  ];
  it('tira o que já passou', () => {
    expect(feriadosParaImportar(api, [], hoje).map((f) => f.data)).toEqual(['2026-11-20', '2026-12-25']);
  });
  it('tira o dia já coberto por fechamento de dia inteiro', () => {
    const fechamentos = [{ id: 1, data_inicio: '2026-12-24', data_fim: '2026-12-26', hora_inicio: null, hora_fim: null }];
    expect(feriadosParaImportar(api, fechamentos, hoje).map((f) => f.data)).toEqual(['2026-11-20']);
  });
  it('mantém o dia que só tem fechamento por faixa de horas', () => {
    const fechamentos = [{ id: 1, data_inicio: '2026-12-25', data_fim: '2026-12-25', hora_inicio: '10:00', hora_fim: '12:00' }];
    expect(feriadosParaImportar(api, fechamentos, hoje).map((f) => f.data)).toContain('2026-12-25');
  });
});
