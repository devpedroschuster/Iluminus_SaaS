import { useState, useEffect } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { format } from 'date-fns';
import { ptBR } from 'date-fns/locale';
import { agendamentoService } from '../../../services/agendamentoService';
import { showToast } from '../../../components/shared/showToast';
import { useConfiguracoesRepasse } from '../../../hooks/useConfiguracoesRepasse';
import { formatarMoeda } from '../../../lib/utils';
import { fechamentoDaAula } from '../../../lib/fechamentoAgenda';

// Classifica o motivo do bloqueio a partir da mensagem de erro do service/RPC.
// Retorna 'lotacao' | 'plano' | null
function classificarMotivoAviso(msgErro) {
  if (!msgErro) return null;
  if (msgErro.includes('lotada') || msgErro.includes('atingiu o limite')) {
    return 'lotacao';
  }
  // Mensagens que indicam restrição de plano: limite semanal esgotado ou
  // modalidade fora do plano do aluno (vindas do RPC via avisoCritico).
  if (
    msgErro.includes('limite semanal') ||
    msgErro.includes('fora do plano') ||
    msgErro.includes('não está no plano') ||
    msgErro.includes('plano do aluno') ||
    msgErro.includes('modalidade') ||
    msgErro.includes('plano')
  ) {
    return 'plano';
  }
  return null;
}

// Valor da experimental vem de Configurações de Repasse
// (aula_experimental_valor) e pode ser ajustado no modal antes de agendar.
function formInicial(valorExperimentalPadrao = '') {
  return {
    tipo: 'cadastrado',
    aluno_id: '',
    nome_visitante: '',
    aula_id: '',
    data_aula: '',
    // Cobrança registrada automaticamente ao agendar uma experimental —
    // pendente, a não ser que o visitante já tenha pago no agendamento.
    valor_experimental: valorExperimentalPadrao,
    experimental_ja_pago: false,
    forma_pagamento_experimental: 'pix',
    // Campos de exibição — preenchidos pelo modal ao selecionar aluno/aula.
    // Não são enviados ao banco; apenas enriquecem o toast de sucesso.
    _nomeAluno: '',
    _nomeAtividade: '',
  };
}

// ILU-100: só o admin agenda aula experimental (agendar_aula_experimental
// recusa os outros) e só ele lê configuracoes_repasse — para o professor, a
// consulta do valor padrão não é feita.
export function useAgendamento(onSucesso, fechamentos = [], { isAdmin = false, aulas = [] } = {}) {
  const queryClient = useQueryClient();
  const { data: configRepasse } = useConfiguracoesRepasse({ enabled: isAdmin });
  const valorExperimentalPadrao = configRepasse?.aula_experimental_valor != null
    ? String(Number(configRepasse.aula_experimental_valor))
    : '';

  const [agendamentoForm, setAgendamentoForm] = useState(() => formInicial());

  // A config chega depois da montagem — preenche o valor padrão só enquanto
  // o campo ainda estiver vazio (não sobrescreve o que o usuário digitou).
  useEffect(() => {
    if (!valorExperimentalPadrao) return;
    setAgendamentoForm(f => (f.valor_experimental === '' ? { ...f, valor_experimental: valorExperimentalPadrao } : f));
  }, [valorExperimentalPadrao]);

  const [savingAgendamento, setSavingAgendamento] = useState(false);
  const [infoVaga, setInfoVaga] = useState(null);
  const [verificandoVaga, setVerificandoVaga] = useState(false);

  // Estado unificado para qualquer modal de aviso que permite prosseguir.
  // tipo: 'lotacao' | 'plano' | ''
  const [modalLotacao, setModalLotacao] = useState({ isOpen: false, msg: '', tipo: '' });

  useEffect(() => {
    // ILU-46: ignora resposta obsoleta se aula/data/aluno mudarem antes de
    // resolver — sem isso, a UI podia piscar "vaga disponível"/"limite
    // atingido" errado por um instante (o agendamento final ainda é validado
    // via RPC server-side, então isso só afeta o display).
    let cancelado = false;
    async function checarDisponibilidadeLive() {
      if (agendamentoForm.aula_id && agendamentoForm.data_aula) {
        setVerificandoVaga(true);
        const alunoIdParaChecar =
          agendamentoForm.tipo === 'cadastrado' ? agendamentoForm.aluno_id : null;
        const info = await agendamentoService.verificarDisponibilidade(
          agendamentoForm.aula_id,
          agendamentoForm.data_aula,
          alunoIdParaChecar
        );
        if (!cancelado) {
          setInfoVaga(info);
          setVerificandoVaga(false);
        }
      } else if (!cancelado) {
        setInfoVaga(null);
      }
    }
    checarDisponibilidadeLive();
    return () => { cancelado = true; };
  }, [agendamentoForm.aula_id, agendamentoForm.data_aula, agendamentoForm.aluno_id, agendamentoForm.tipo]);

  const handleAgendarAluno = async (e, ignorarAvisos = false) => {
    if (e) e.preventDefault();

    if (agendamentoForm.data_aula) {
      const aula = aulas.find(a => String(a.id) === String(agendamentoForm.aula_id));
      const fechamento = aula && fechamentoDaAula(aula, agendamentoForm.data_aula, fechamentos);
      if (fechamento) {
        showToast.error(`Agenda fechada nesta data: ${fechamento.motivo}.`);
        return false;
      }
      // Garantia extra: o banco também avisa que a aula está fechada.
      if (infoVaga?.fechada) {
        showToast.error(infoVaga.avisoCritico || 'A agenda está fechada nesta data.');
        return false;
      }
    }

    if (savingAgendamento) return;
    setSavingAgendamento(true);

    try {
      const resultado = await agendamentoService.agendarAulaAdmin({ ...agendamentoForm, ignorarAvisos });

      // ── Toast contextual ───────────────────────────────────────────────
      const nome =
        agendamentoForm.tipo === 'visitante'
          ? agendamentoForm.nome_visitante || 'Visitante'
          : agendamentoForm._nomeAluno || 'Aluno';

      const atividade = agendamentoForm._nomeAtividade || 'aula';

      const dataFormatada = agendamentoForm.data_aula
        ? format(new Date(agendamentoForm.data_aula + 'T12:00:00'), "dd/MM", { locale: ptBR })
        : '';

      const msgSucesso = dataFormatada
        ? `✅ ${nome} agendado para ${atividade} em ${dataFormatada}. Tudo certo!`
        : `✅ ${nome} agendado para ${atividade}. Tudo certo!`;

      const valorExperimental = formatarMoeda(Number(agendamentoForm.valor_experimental));
      const msgPagamento = !resultado?.mensalidade_id
        ? ''
        : resultado.pago
          ? ` Pagamento de ${valorExperimental} registrado no Financeiro.`
          : ` Cobrança de ${valorExperimental} pendente no Financeiro.`;

      showToast.success(msgSucesso + msgPagamento);
      if (resultado?.avisoRepasse) {
        // Aviso em toast separado — não substitui a confirmação de sucesso
        setTimeout(() => showToast.warning(`⚠️ ${resultado.avisoRepasse}`), 600);
      }
      // ──────────────────────────────────────────────────────────────────

      setAgendamentoForm(formInicial(valorExperimentalPadrao));

      queryClient.invalidateQueries({ queryKey: ['agenda', 'dadosMes'] });
      if (resultado?.mensalidade_id) queryClient.invalidateQueries({ queryKey: ['financeiro'] });
      if (onSucesso) onSucesso();
      return true;
    } catch (err) {
      const msgErro = err.message || '';
      const motivo = classificarMotivoAviso(msgErro);

      if (motivo === 'lotacao' || motivo === 'plano') {
        // Abre o modal de confirmação com contexto adequado.
        setModalLotacao({ isOpen: true, msg: msgErro, tipo: motivo });
        setSavingAgendamento(false);
        return false;
      } else if (msgErro.includes('agenda está fechada')) {
        showToast.error(msgErro);
      } else if (msgErro.includes('já possui um agendamento')) {
        showToast.error('Este aluno já está agendado nesta turma nessa data.');
      } else {
        showToast.error('Não foi possível realizar o agendamento. Tente novamente.');
      }
      return false;
    } finally {
      if (!modalLotacao.isOpen) setSavingAgendamento(false);
    }
  };

  const confirmarAgendamentoLotado = () => {
    setModalLotacao({ isOpen: false, msg: '', tipo: '' });
    handleAgendarAluno(null, true);
  };

  const cancelarAgendamentoLotado = () => {
    setModalLotacao({ isOpen: false, msg: '', tipo: '' });
    setSavingAgendamento(false);
  };

  return {
    agendamentoForm, setAgendamentoForm, handleAgendarAluno,
    savingAgendamento, infoVaga, verificandoVaga,
    modalLotacao, confirmarAgendamentoLotado, cancelarAgendamentoLotado,
  };
}