import { describe, it, expect } from 'vitest';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import ModalNovaAula from './ModalNovaAula';
import ModalAcoesEvento from './ModalAcoesEvento';

// ILU-87: aulas sem modalidade não aparecem para as alunas no app.

const modalidades = [
  { id: 'm1', nome: 'Charme', area: 'Dança', professor_id: 'p1', capacidade_padrao: 12 },
  { id: 'm2', nome: 'Treinamento Físico', area: 'Funcional', professor_id: null, capacidade_padrao: 10 },
];

const renderNovaAula = (novaAula) => renderToStaticMarkup(
  <ModalNovaAula
    novaAula={novaAula}
    setNovaAula={() => {}}
    modalidades={modalidades}
    professores={[]}
    savingAula={false}
    salvarAula={() => {}}
  />,
);

describe('ModalNovaAula — evento único', () => {
  const evento = { ehRecorrente: false, atividade: '', modalidadeId: '', espaco: 'danca', duracaoMinutos: 60 };

  it('oferece a modalidade como campo opcional', () => {
    const html = renderNovaAula(evento);
    expect(html).toContain('Modalidade (opcional)');
    expect(html).toContain('Sem modalidade, o evento não aparece para as alunas no app.');
  });

  it('sugere a modalidade quando o nome do evento é de uma turma', () => {
    const html = renderNovaAula({ ...evento, atividade: 'Passinho Charme' });
    expect(html).toContain('Parece uma aula de <strong>Charme</strong>');
    expect(html).toContain('Usar Charme');
  });

  it('não sugere nada para reunião', () => {
    const html = renderNovaAula({ ...evento, atividade: 'Reunião com a nutri' });
    expect(html).not.toContain('Parece uma aula');
  });

  it('não sugere quando a modalidade já foi escolhida', () => {
    const html = renderNovaAula({ ...evento, atividade: 'Passinho Charme', modalidadeId: 'm1' });
    expect(html).not.toContain('Parece uma aula');
  });
});

describe('ModalAcoesEvento — aviso de modalidade', () => {
  const evento = (dados) => ({
    title: 'X',
    start: new Date(2026, 11, 7, 18, 0),
    dadosOriginais: { cor: 'laranja', ...dados },
  });
  const render = (ev, isAdmin = true) => renderToStaticMarkup(
    <ModalAcoesEvento evento={ev} isAdmin={isAdmin} onAgendar={() => {}} onChamada={() => {}}
      onEditar={() => {}} onEncerrar={() => {}} onExcluir={() => {}} />,
  );

  it('avisa o admin quando a turma recorrente não tem modalidade', () => {
    const html = render(evento({ eh_recorrente: true, modalidade_id: null }));
    expect(html).toContain('Turma sem modalidade');
  });

  it('avisa o admin, de leve, quando o evento único não tem modalidade', () => {
    const html = render(evento({ eh_recorrente: false, modalidade_id: null }));
    expect(html).toContain('Evento sem modalidade');
  });

  it('não avisa quando há modalidade', () => {
    const html = render(evento({ eh_recorrente: true, modalidade_id: 'm1', modalidades: { nome: 'Charme' } }));
    expect(html).not.toContain('sem modalidade');
  });

  it('não mostra o aviso ao professor', () => {
    const html = render(evento({ eh_recorrente: true, modalidade_id: null }), false);
    expect(html).not.toContain('Turma sem modalidade');
  });
});
