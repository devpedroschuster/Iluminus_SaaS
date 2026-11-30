import { describe, it, expect, afterEach } from 'vitest';
import process from 'node:process';
import {
  fechamentoDaAula,
  fechamentoDoDiaInteiro,
  slotFechado,
  relogioSaoPaulo,
  feriadosParaImportar,
  eventosDeFechamento,
  rotuloFechamento,
  validarFormFechamento,
  plural,
  textoAvisoFechamento,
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

  // Aula que já tinha começado quando o fechamento foi criado não é fechada
  // (igual ao banco: início da aula > criado_em).
  it('fechamento criado depois do início da aula não fecha', () => {
    const f = fech({ criado_em: '2026-12-07T21:30:00Z' });
    expect(fechamentoDaAula(aula, '2026-12-07', [f])).toBeNull();
  });

  it('fechamento criado antes do início da aula fecha', () => {
    const f = fech({ criado_em: '2026-12-07T20:59:00Z' });
    expect(fechamentoDaAula(aula, '2026-12-07', [f])).toBe(f);
  });

  it('fechamento criado exatamente no início da aula não fecha', () => {
    const f = fech({ criado_em: '2026-12-07T21:00:00Z' });
    expect(fechamentoDaAula(aula, '2026-12-07', [f])).toBeNull();
  });

  it('sem criado_em fecha (dados antigos)', () => {
    const f = fech({ criado_em: undefined });
    expect(fechamentoDaAula(aula, '2026-12-07', [f])).toBe(f);
  });
});

describe('relogioSaoPaulo', () => {
  it('converte o instante para o relógio de São Paulo', () => {
    expect(relogioSaoPaulo('2026-12-01T02:30:00Z')).toBe('2026-11-30 23:30:00');
  });
  it('meia-noite não vira 24:00', () => {
    expect(relogioSaoPaulo('2026-12-01T03:00:00Z')).toBe('2026-12-01 00:00:00');
  });
  it('aceita Date', () => {
    expect(relogioSaoPaulo(new Date('2026-12-01T02:30:00Z'))).toBe('2026-11-30 23:30:00');
  });
});

describe('fechamento comparado no horário de São Paulo, em qualquer fuso do navegador', () => {
  const tzOriginal = process.env.TZ;
  afterEach(() => {
    if (tzOriginal === undefined) delete process.env.TZ;
    else process.env.TZ = tzOriginal;
  });

  // criado às 23:30 de São Paulo do dia 30/11 (02:30 UTC do dia 01/12)
  const f = fech({ data_inicio: '2026-11-30', data_fim: '2026-11-30', criado_em: '2026-12-01T02:30:00Z' });

  it.each([
    ['UTC', 0],
    ['Europe/Lisbon', 0],
  ])('fuso %s', (tz, offset) => {
    process.env.TZ = tz;
    // garante que o fuso foi mesmo trocado (não passa por acaso)
    expect(new Date(2026, 10, 30, 0, 0).getTimezoneOffset()).toBe(offset);
    expect(new Date(2026, 10, 30, 0, 0).getTimezoneOffset()).not.toBe(180);
    expect(fechamentoDaAula({ horario: '23:45:00' }, '2026-11-30', [f])).toBe(f);
    expect(fechamentoDaAula({ horario: '23:15:00' }, '2026-11-30', [f])).toBeNull();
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

  it('horário antes de criado_em não fecha', () => {
    const d = fech({ criado_em: '2026-12-07T13:00:00Z' });
    expect(slotFechado(new Date(2026, 11, 7, 9, 0), [d])).toBeNull();
  });

  it('horário depois de criado_em fecha', () => {
    const d = fech({ criado_em: '2026-12-07T13:00:00Z' });
    expect(slotFechado(new Date(2026, 11, 7, 10, 30), [d])).toBe(d);
  });
});

describe('slotFechado com diaInteiro', () => {
  // criado às 10:00 de São Paulo de 30/11
  const f = fech({ data_inicio: '2026-11-30', data_fim: '2026-11-30', criado_em: '2026-11-30T13:00:00Z' });

  it('clique de dia inteiro ignora criado_em', () => {
    expect(slotFechado(new Date(2026, 10, 30, 0, 0), [f], { diaInteiro: true })).toBe(f);
  });
  it('sem diaInteiro, horário antes de criado_em não fecha', () => {
    expect(slotFechado(new Date(2026, 10, 30, 8, 0), [f])).toBeNull();
  });
  it('sem diaInteiro, horário depois de criado_em fecha', () => {
    expect(slotFechado(new Date(2026, 10, 30, 11, 0), [f])).toBe(f);
  });
  it('diaInteiro não fecha fechamento só de faixa', () => {
    const faixa = fech({ data_inicio: '2026-11-30', data_fim: '2026-11-30', hora_inicio: '14:00:00', hora_fim: '18:00:00' });
    expect(slotFechado(new Date(2026, 10, 30, 0, 0), [faixa], { diaInteiro: true })).toBeNull();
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

describe('plural', () => {
  it('singular com 1', () => {
    expect(plural(1, 'aluna', 'alunas')).toBe('1 aluna');
    expect(plural(1, 'desmarcação', 'desmarcações')).toBe('1 desmarcação');
  });
  it('plural com 0 e com mais de 1', () => {
    expect(plural(0, 'aula', 'aulas')).toBe('0 aulas');
    expect(plural(3, 'aula experimental', 'aulas experimentais')).toBe('3 aulas experimentais');
  });
  it('nulo conta como 0', () => {
    expect(plural(undefined, 'aula', 'aulas')).toBe('0 aulas');
  });
});

describe('textoAvisoFechamento', () => {
  const aviso = (aulas) => ({
    fechamento_id: 1,
    motivo: 'Recesso',
    data_inicio: '2026-12-05',
    data_fim: '2026-12-06',
    hora_inicio: null,
    hora_fim: null,
    aulas,
  });

  it('uma aula: singular', () => {
    expect(textoAvisoFechamento(aviso([{ data_aula: '2026-12-05', horario: '18:00' }]))).toBe(
      'O estúdio estará fechado 05/12 a 06/12 (Recesso). Sua aula de 05/12 ficou em haver.',
    );
  });

  it('duas aulas no mesmo dia: a data aparece uma vez', () => {
    const t = textoAvisoFechamento(
      aviso([
        { data_aula: '2026-12-05', horario: '08:00' },
        { data_aula: '2026-12-05', horario: '18:00' },
      ]),
    );
    expect(t).toBe('O estúdio estará fechado 05/12 a 06/12 (Recesso). Suas aulas de 05/12 ficaram em haver.');
  });

  it('dias diferentes: datas em ordem, sem repetir', () => {
    const t = textoAvisoFechamento(
      aviso([
        { data_aula: '2026-12-05', horario: '08:00' },
        { data_aula: '2026-12-05', horario: '18:00' },
        { data_aula: '2026-12-06', horario: '09:00' },
      ]),
    );
    expect(t).toBe('O estúdio estará fechado 05/12 a 06/12 (Recesso). Suas aulas de 05/12, 06/12 ficaram em haver.');
  });

  it('sem aulas: só o fechamento', () => {
    expect(textoAvisoFechamento(aviso([]))).toBe('O estúdio estará fechado 05/12 a 06/12 (Recesso).');
  });
});

describe('feriadosParaImportar', () => {
  it('recusa quando os fechamentos ainda não carregaram (evita duplicar)', () => {
    expect(() => feriadosParaImportar([{ data: '2026-12-25', nome: 'Natal' }], null, '2026-11-20')).toThrow();
    expect(() => feriadosParaImportar([{ data: '2026-12-25', nome: 'Natal' }], undefined, '2026-11-20')).toThrow();
  });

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
