import { describe, it, expect } from 'vitest';
import {
  rotuloMesCurto, rotuloMeses, pendentes, vencidasARegistrar, separarPorMes,
  totalARegistrar, seloPagamento, selosDoPlano,
} from './aRegistrar';

const HOJE = '2026-12-26';
const linha = (extra) => ({
  aluno_id: 7, plano_aluno_id: 'pa-1', competencia: '2026-12-01',
  data_vencimento: '2026-12-06', valor: 225, dispensada: false, ...extra,
});
const NOV = linha({ competencia: '2026-11-01', data_vencimento: '2026-11-06' });
const DEZ = linha();
const DEZ_FUTURA = linha({ plano_aluno_id: 'pa-2', data_vencimento: '2026-12-28', valor: '300.50' });
const DISPENSADA = linha({ competencia: '2026-11-01', data_vencimento: '2026-11-09', dispensada: true });

describe('rótulos de mês', () => {
  it('mês curto', () => {
    expect(rotuloMesCurto('2026-12-01')).toBe('dez/2026');
    expect(rotuloMesCurto(null)).toBe('');
  });
  it('um, dois e mais meses, em ordem e sem repetir', () => {
    expect(rotuloMeses([DEZ])).toBe('dez/2026');
    expect(rotuloMeses([DEZ, NOV, DEZ_FUTURA])).toBe('nov/2026 e dez/2026');
    expect(rotuloMeses([DEZ, NOV, linha({ competencia: '2027-01-01' })])).toBe('3 meses');
  });
});

describe('filtros', () => {
  it('pendentes tira as dispensadas', () => {
    expect(pendentes([DEZ, DISPENSADA])).toEqual([DEZ]);
    expect(pendentes(undefined)).toEqual([]);
  });
  it('vencidas: do dia do vencimento em diante, sem as dispensadas', () => {
    expect(vencidasARegistrar([NOV, DEZ_FUTURA, DISPENSADA], HOJE)).toEqual([NOV]);
    expect(vencidasARegistrar([DEZ_FUTURA], '2026-12-28')).toEqual([DEZ_FUTURA]);
  });
  it('separa o mês escolhido dos anteriores pendentes', () => {
    const r = separarPorMes([NOV, DEZ, DISPENSADA], 12, 2026);
    expect(r).toEqual({ doMes: [DEZ], anteriores: [NOV] });
    expect(separarPorMes([NOV, DEZ, DISPENSADA], 11, 2026)).toEqual({ doMes: [NOV, DISPENSADA], anteriores: [] });
    expect(separarPorMes([DEZ], 1, 2027)).toEqual({ doMes: [], anteriores: [DEZ] });
  });
  it('total só do que está pendente', () => {
    expect(totalARegistrar([DEZ, DEZ_FUTURA, DISPENSADA])).toBe(525.5);
  });
});

describe('seloPagamento', () => {
  const base = { linhas: [NOV, DEZ, DEZ_FUTURA], atrasadas: [], hoje: HOJE };

  it('a registrar, com os meses vencidos', () => {
    expect(seloPagamento({ ...base, alunoId: '7' }))
      .toEqual({ codigo: 'a_registrar', rotulo: 'A registrar: nov/2026 e dez/2026', tone: 'warning' });
  });
  it('por plano: o mês de um plano não marca o outro', () => {
    expect(seloPagamento({ ...base, alunoId: 7, planoAlunoId: 'pa-2' })).toBeNull();
    expect(seloPagamento({ ...base, alunoId: 7, planoAlunoId: 'pa-1' }).codigo).toBe('a_registrar');
  });
  it('cobrança em aberto vencida vem primeiro', () => {
    const atrasadas = [{ aluno_id: 7, plano_aluno_id: 'pa-2' }];
    expect(seloPagamento({ ...base, atrasadas, alunoId: 7 }))
      .toEqual({ codigo: 'atrasado', rotulo: 'Pagamento atrasado', tone: 'destructive' });
    expect(seloPagamento({ ...base, atrasadas, alunoId: 7, planoAlunoId: 'pa-1' }).codigo).toBe('a_registrar');
  });
  it('cobrança sem plano ligado vale para qualquer plano do aluno', () => {
    const atrasadas = [{ aluno_id: 7, plano_aluno_id: null }];
    expect(seloPagamento({ ...base, atrasadas, alunoId: 7, planoAlunoId: 'pa-1' }).codigo).toBe('atrasado');
  });
  it('outro aluno, ou nada pendente: sem selo', () => {
    expect(seloPagamento({ ...base, alunoId: 8 })).toBeNull();
    expect(seloPagamento({ linhas: [DISPENSADA], atrasadas: [], hoje: HOJE, alunoId: 7 })).toBeNull();
  });
});

describe('selosDoPlano', () => {
  const selo = { codigo: 'a_registrar', rotulo: 'A registrar: dez/2026', tone: 'warning' };
  const emDia = { codigo: 'em_dia', rotulo: 'Em dia', tone: 'success', encerrando: false };

  it('sem selo de pagamento, só a situação do plano', () => {
    expect(selosDoPlano(emDia, null)).toEqual([emDia]);
  });
  it('"Em dia" sai quando há mês a registrar ou atraso', () => {
    expect(selosDoPlano(emDia, selo)).toEqual([selo]);
  });
  it('vencido, pausado e encerrando ficam, com o de pagamento junto', () => {
    const vencido = { codigo: 'vencido', rotulo: 'Venceu há 2 dias', tone: 'destructive', encerrando: false };
    const encerrando = { codigo: 'em_dia', rotulo: 'Encerra em 10/01', tone: 'neutral', encerrando: true };
    expect(selosDoPlano(vencido, selo)).toEqual([vencido, selo]);
    expect(selosDoPlano(encerrando, selo)).toEqual([encerrando, selo]);
  });
});
