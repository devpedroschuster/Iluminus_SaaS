import { describe, it, expect } from 'vitest';
import { modalidadeParecidaComEvento, avisoSemModalidade, planoSemRegraDeAcesso } from './avisosAula';

const modalidades = [
  { id: 'm1', nome: 'K-POP', area: 'Dança' },
  { id: 'm2', nome: 'Mat Pilates', area: 'Dança' },
  { id: 'm3', nome: 'Dança Criativa', area: 'Dança' },
  { id: 'm4', nome: 'Charme', area: 'Dança' },
];

describe('modalidadeParecidaComEvento (ILU-87)', () => {
  it('acha a modalidade pelo nome exato, sem diferenciar maiúsculas e acentos', () => {
    expect(modalidadeParecidaComEvento('mat pilates', modalidades)?.id).toBe('m2');
    expect(modalidadeParecidaComEvento('DANCA CRIATIVA', modalidades)?.id).toBe('m3');
  });

  it('acha a modalidade quando o nome do evento a contém', () => {
    expect(modalidadeParecidaComEvento('Passinho Charme', modalidades)?.id).toBe('m4');
    expect(modalidadeParecidaComEvento('K-POP - aulão', modalidades)?.id).toBe('m1');
  });

  it('prefere o nome mais longo quando mais de um cabe', () => {
    const mods = [...modalidades, { id: 'm5', nome: 'Charme Avançado', area: 'Dança' }];
    expect(modalidadeParecidaComEvento('Charme Avançado especial', mods)?.id).toBe('m5');
  });

  it('não acha nada para eventos que não são aula', () => {
    expect(modalidadeParecidaComEvento('Reunião diretoria', modalidades)).toBeNull();
    expect(modalidadeParecidaComEvento('', modalidades)).toBeNull();
    expect(modalidadeParecidaComEvento(null, modalidades)).toBeNull();
    expect(modalidadeParecidaComEvento('Charme', null)).toBeNull();
  });

  it('não casa pedaço de palavra', () => {
    expect(modalidadeParecidaComEvento('Charmeira', modalidades)).toBeNull();
  });
});

describe('avisoSemModalidade (ILU-87)', () => {
  it('não avisa quando a aula tem modalidade', () => {
    expect(avisoSemModalidade({ modalidade_id: 'm1', eh_recorrente: true })).toBeNull();
  });

  it('avisa forte para turma recorrente sem modalidade', () => {
    const aviso = avisoSemModalidade({ modalidade_id: null, eh_recorrente: true });
    expect(aviso.nivel).toBe('erro');
    expect(aviso.mensagem).toMatch(/não aparece para as alunas/);
  });

  it('avisa leve para evento único sem modalidade', () => {
    const aviso = avisoSemModalidade({ modalidade_id: null, eh_recorrente: false });
    expect(aviso.nivel).toBe('info');
    expect(aviso.mensagem).toMatch(/não aparece para as alunas/);
  });

  it('não quebra sem aula', () => {
    expect(avisoSemModalidade(null)).toBeNull();
  });
});

describe('planoSemRegraDeAcesso (ILU-87)', () => {
  it('é verdadeiro para regras vazias, nulas ou fora do formato', () => {
    expect(planoSemRegraDeAcesso({ regras_acesso: [] })).toBe(true);
    expect(planoSemRegraDeAcesso({ regras_acesso: null })).toBe(true);
    expect(planoSemRegraDeAcesso({})).toBe(true);
    expect(planoSemRegraDeAcesso({ regras_acesso: {} })).toBe(true);
  });

  it('é falso quando há ao menos uma regra', () => {
    expect(planoSemRegraDeAcesso({ regras_acesso: [{ modalidade: 'Dança', limite: 1 }] })).toBe(false);
  });
});
