import React, { useState, useEffect } from 'react';
import { supabase } from '../lib/supabase';
import { alunosService } from '../services/alunosService';
import { showToast } from './shared/showToast';
import { Package, Calendar, DollarSign, Loader2 } from 'lucide-react';
import { formatarMoeda, hojeBrasilia, calcularFimPlano } from '../lib/utils';
import { somarDias } from '../lib/agendaAluno';

import Modal, { ModalConfirmacao } from './ui/Modal';
import Button from './ui/Button';
import Input, { Label } from './ui/Input';
import SelectFormaPagamento from './SelectFormaPagamento';

// ILU-127: renova um plano do aluno (`planoAluno`, linha de planos_aluno; o
// ciclo novo começa no dia seguinte ao fim dele) ou adiciona outro plano
// (`novoPlano`, começa hoje). `rotulo` é o nome do plano no título; sem ele,
// vale o nome do plano.
const formVazio = (dataInicio) => ({
  plano_id: '',
  data_inicio: dataInicio,
  data_fim: '',
  valor_pago: '',
  forma_recebimento: 'recorrente',
  ja_recebido: false,
  forma_pagamento: '',
  data_pagamento: hojeBrasilia()
});

// Novo ciclo começa no dia seguinte ao fim do anterior — reaproveitar o mesmo
// dia (sem +1) sobrepunha 1 dia entre os dois ciclos.
const inicioSugerido = (planoAluno, novoPlano) =>
  !novoPlano && planoAluno?.data_fim ? somarDias(planoAluno.data_fim, 1) : hojeBrasilia();

export default function ModalRenovarPlano({ isOpen, onClose, alunoId, planoAluno, novoPlano, rotulo, onSucesso }) {
  const [planos, setPlanos] = useState([]);
  const [loading, setLoading] = useState(false);
  const [confirmandoValor, setConfirmandoValor] = useState(false);
  const [form, setForm] = useState(() => formVazio(inicioSugerido(planoAluno, novoPlano)));
  const adicionando = !!novoPlano;
  const titulo = adicionando
    ? 'Adicionar plano'
    : `Renovar ${rotulo || planoAluno?.planos?.nome || 'plano'}`;

  // Valor total quando o ciclo é pago de uma vez (preço mensal × duração) —
  // mesma conta usada no servidor (renovar_plano_aluno), sem desconto.
  const calcularValorAVista = (planoSelecionado) =>
    planoSelecionado ? Number(planoSelecionado.preco) * (planoSelecionado.duracao_meses || 1) : '';

  const planoAlunoFim = planoAluno?.data_fim;
  useEffect(() => {
    if (isOpen && alunoId) {
      // Cada abertura começa do zero: o plano renovado (ou o novo) pode ser
      // outro, e "Já recebido" nunca vem marcado de uma renovação anterior.
      setForm(formVazio(inicioSugerido({ data_fim: planoAlunoFim }, novoPlano)));

      supabase.from('planos').select('id, nome, preco, duracao_meses').order('preco').then(({ data, error }) => {
        if (error) {
          console.error('[ModalRenovarPlano] Erro ao carregar planos:', error);
          showToast.error('Erro ao carregar planos disponíveis. Tente reabrir o modal.');
          return;
        }
        if (data) setPlanos(data);
      });
    }
  }, [isOpen, alunoId, planoAlunoFim, novoPlano]);

  const handlePlanoChange = (e) => {
  const planoId = e.target.value;
  const planoSelecionado = planos.find(p => p.id === Number(planoId));

    if (planoSelecionado) {
    setForm({
      ...form,
      plano_id: planoId,
      valor_pago: form.forma_recebimento === 'a_vista'
        ? calcularValorAVista(planoSelecionado)
        : planoSelecionado.preco,
      data_fim: calcularFimPlano(form.data_inicio, planoSelecionado.duracao_meses)
    });
  } else {
    setForm({ ...form, plano_id: planoId, valor_pago: '', data_fim: '' });
  }
};

  const handleFormaRecebimentoChange = (formaRecebimento) => {
    const planoSelecionado = planos.find(p => p.id === Number(form.plano_id));
    setForm({
      ...form,
      forma_recebimento: formaRecebimento,
      valor_pago: planoSelecionado
        ? (formaRecebimento === 'a_vista' ? calcularValorAVista(planoSelecionado) : planoSelecionado.preco)
        : form.valor_pago
    });
  };

  async function executarRenovacao() {
    setLoading(true);
    try {
      const resultado = await alunosService.renovarPlano(alunoId, {
        plano_id: form.plano_id,
        data_inicio: form.data_inicio,
        data_fim: form.data_fim,
        valor_pago: form.valor_pago,
        forma_recebimento: form.forma_recebimento,
        ja_recebido: form.ja_recebido,
        forma_pagamento: form.forma_pagamento,
        data_pagamento: form.data_pagamento,
        ...(adicionando ? { novo_plano: true } : planoAluno ? { plano_aluno_id: planoAluno.id } : {}),
      });
      // O vencimento é o início do novo ciclo, que pode cair em outro mês — a
      // cobrança aparece no Financeiro do mês do vencimento, não no de hoje.
      const vencimento = new Date(`${form.data_inicio}T12:00:00`).toLocaleDateString('pt-BR');
      const feito = adicionando ? 'Plano adicionado!' : 'Plano renovado!';
      showToast.success(resultado.pago
        ? `${feito} Mensalidade registrada como paga no Financeiro (vencimento ${vencimento}).`
        : `${feito} Mensalidade pendente no Financeiro, com vencimento em ${vencimento}. Dê baixa em "Receber" quando pagarem.`);
      // Avisos em toasts separados — não substituem a confirmação de sucesso.
      // avisoRepasse: a geração falhou; avisosRepasse: o que a apuração avisou.
      const avisos = resultado.avisoRepasse ? [resultado.avisoRepasse] : (resultado.avisosRepasse ?? []);
      avisos.forEach((aviso, i) => {
        setTimeout(() => showToast.warning(`⚠️ ${aviso}`), 600 * (i + 1));
      });
      onSucesso();
      onClose();
    } catch (error) {
      showToast.error(`${adicionando ? 'Erro ao adicionar plano' : 'Erro ao renovar plano'}: ${error.message}`);
    } finally {
      setLoading(false);
    }
  }

  const handleSubmit = (e) => {
    e.preventDefault();

    // ILU-33: confirma quando o valor negociado desviar >20% do preço de
    // tabela do plano — evita que um erro de digitação vire permanentemente
    // o valor cobrado e a base de cálculo de comissão, sem nenhum aviso.
    const planoSelecionado = planos.find(p => p.id === Number(form.plano_id));
    const precoTabela = form.forma_recebimento === 'a_vista'
      ? Number(calcularValorAVista(planoSelecionado))
      : Number(planoSelecionado?.preco);
    const valorInformado = Number(form.valor_pago);
    const desviaSignificativamente =
      Number.isFinite(precoTabela) && precoTabela > 0
      && Number.isFinite(valorInformado)
      && Math.abs(valorInformado - precoTabela) / precoTabela > 0.2;

    if (desviaSignificativamente) {
      setConfirmandoValor(true);
      return;
    }

    executarRenovacao();
  };

  const confirmarValorEEnviar = () => {
    setConfirmandoValor(false);
    return executarRenovacao();
  };

  const planoSelecionadoAtual = planos.find(p => p.id === Number(form.plano_id));

  return (
    <Modal aberto={isOpen} fechar={onClose} title={titulo} size="md">
      <form onSubmit={handleSubmit} className="space-y-5 pt-2">
        
        <div>
          <Label className="block mb-1.5">Selecionar Novo Plano</Label>
          <Input 
            as="select" 
            leftIcon={<Package size={18} />}
            value={form.plano_id} 
            onChange={handlePlanoChange}
            required
          >
            <option value="">Selecione o plano...</option>
            {planos.map(p => (
              <option key={p.id} value={p.id}>{p.nome} - R$ {p.preco}</option>
            ))}
          </Input>
        </div>

        <div className="grid grid-cols-2 gap-4">
          <div>
            <Label className="block mb-1.5">Data de Início</Label>
            <Input 
              type="date" 
              leftIcon={<Calendar size={18} />}
              value={form.data_inicio}
              onChange={e => {
  const novaDataInicio = e.target.value;
  const planoSelecionado = planos.find(p => p.id === Number(form.plano_id)); // ← cast corrigido
  setForm({
    ...form,
    data_inicio: novaDataInicio,
    data_fim: planoSelecionado
      ? calcularFimPlano(novaDataInicio, planoSelecionado.duracao_meses)
      : form.data_fim
  });
}}
              required
            />
          </div>
          <div>
            <Label className="block mb-1.5">Data de Vencimento</Label>
            <Input 
              type="date" 
              leftIcon={<Calendar size={18} />}
              value={form.data_fim}
              onChange={e => setForm({...form, data_fim: e.target.value})}
              required
            />
          </div>
        </div>

        <div>
          <Label className="block mb-1.5">Forma de Recebimento</Label>
          <div className="grid grid-cols-2 gap-3">
            <button
              type="button"
              onClick={() => handleFormaRecebimentoChange('recorrente')}
              className={`py-2.5 rounded-xl border font-bold text-sm transition-colors ${
                form.forma_recebimento === 'recorrente'
                  ? 'border-primary bg-primary-soft text-primary-text'
                  : 'border-border text-muted-foreground hover:border-primary/50'
              }`}
            >
              Recorrente (mensal)
            </button>
            <button
              type="button"
              onClick={() => handleFormaRecebimentoChange('a_vista')}
              className={`py-2.5 rounded-xl border font-bold text-sm transition-colors ${
                form.forma_recebimento === 'a_vista'
                  ? 'border-primary bg-primary-soft text-primary-text'
                  : 'border-border text-muted-foreground hover:border-primary/50'
              }`}
            >
              À vista
            </button>
          </div>
        </div>

        <div>
          <Label className="block mb-1.5">
            {form.forma_recebimento === 'a_vista' ? 'Valor Total à Vista (R$)' : 'Valor Negociado (R$)'}
          </Label>
          <Input 
            type="number" 
            step="0.01" 
            leftIcon={<DollarSign size={18} />}
            value={form.valor_pago}
            onChange={e => setForm({...form, valor_pago: e.target.value})}
            required
          />
        </div>

        <div className="space-y-4">
          <label className="flex items-start gap-3 p-4 rounded-xl border border-border cursor-pointer">
            <input
              type="checkbox"
              checked={form.ja_recebido}
              onChange={e => setForm({...form, ja_recebido: e.target.checked})}
              className="w-5 h-5 mt-0.5 rounded-md accent-primary cursor-pointer"
            />
            <span>
              <span className="block font-bold text-sm text-foreground">Pagamento já recebido</span>
              <span className="block text-xs text-muted-foreground mt-0.5">
                {form.ja_recebido
                  ? 'A mensalidade entra como paga no Financeiro, com o valor informado acima.'
                  : 'Sem marcar, a mensalidade entra pendente no Financeiro, para dar baixa em "Receber" quando pagarem.'}
              </span>
            </span>
          </label>

          {form.ja_recebido && (
            <div className="grid grid-cols-2 gap-4">
              <div>
                <Label className="block mb-1.5">Forma de Pagamento</Label>
                <SelectFormaPagamento
                  value={form.forma_pagamento}
                  onChange={forma => setForm({...form, forma_pagamento: forma})}
                />
              </div>
              <div>
                <Label className="block mb-1.5">Data do Pagamento</Label>
                <Input
                  type="date"
                  leftIcon={<Calendar size={18} />}
                  value={form.data_pagamento}
                  onChange={e => setForm({...form, data_pagamento: e.target.value})}
                  required
                />
              </div>
            </div>
          )}
        </div>

        <Modal.Footer>
          <Button 
            type="button" 
            variant="ghost" 
            onClick={onClose}
            disabled={loading}
          >
            Cancelar
          </Button>
          
          <Button 
            type="submit" 
            variant="brand" 
            loading={loading}
          >
            {loading ? (
              <><Loader2 className="animate-spin" size={20} /> Processando...</>
            ) : (
              adicionando ? 'Adicionar plano' : 'Confirmar Renovação'
            )}
          </Button>
        </Modal.Footer>
      </form>

      <ModalConfirmacao
        isOpen={confirmandoValor}
        onClose={() => setConfirmandoValor(false)}
        onConfirm={confirmarValorEEnviar}
        tipo="warning"
        titulo="Confirmar valor fora do padrão"
        mensagem={`O valor negociado (${formatarMoeda(form.valor_pago)}) difere em mais de 20% do preço de tabela do plano ${planoSelecionadoAtual ? `(${formatarMoeda(planoSelecionadoAtual.preco)})` : ''}. Confirma ${adicionando ? 'o plano' : 'a renovação'} com este valor?`}
        textoConfirmar="Confirmar valor"
        loading={loading}
      />
    </Modal>
  );
}