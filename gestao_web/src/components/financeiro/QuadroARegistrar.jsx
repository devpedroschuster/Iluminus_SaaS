import React, { useState } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { ClipboardList } from 'lucide-react';
import { financeiroService } from '../../services/financeiroService';
import { pendentes, totalARegistrar, rotuloMesCurto } from '../../lib/aRegistrar';
import { invalidarConsultasFinanceiras, mensagemErroLancamento } from '../../lib/mensalidades';
import { formatarMoeda } from '../../lib/utils';
import { showToast } from '../shared/showToast';
import Surface from '../ui/Surface';
import Button from '../ui/Button';
import Input, { Label } from '../ui/Input';
import Modal from '../ui/Modal';
import ModalAdicionarPagamentoManual from '../ModalAdicionarPagamentoManual';

const chaveDa = (l) => `${l.plano_aluno_id}-${l.competencia}`;
const dataBR = (iso) => iso.split('-').reverse().join('/');

/**
 * Meses de plano recorrente sem pagamento registrado. Ainda não são cobrança:
 * ela só nasce em "Registrar pagamento" (pago ou em aberto). "Dispensar" tira
 * o mês do aviso, com motivo, e pode ser desfeito.
 */
export default function QuadroARegistrar({ titulo, linhas, mostrarAluno = false, erro = null, onTentarDeNovo }) {
  const queryClient = useQueryClient();
  const [registrando, setRegistrando] = useState(null);
  const [dispensando, setDispensando] = useState(null);
  const [motivo, setMotivo] = useState('');
  const [processando, setProcessando] = useState(false);

  if (erro) {
    return (
      <Surface variant="card" className="flex flex-wrap items-center justify-between gap-3">
        <p className="text-sm font-medium text-foreground">Não foi possível carregar as mensalidades a registrar.</p>
        <Button variant="outline" size="sm" onClick={() => onTentarDeNovo?.()}>Tentar de novo</Button>
      </Surface>
    );
  }

  const aRegistrar = pendentes(linhas);
  const dispensadas = (linhas || []).filter((l) => l.dispensada);
  if (aRegistrar.length === 0 && dispensadas.length === 0) return null;

  const nomeDa = (l) => (mostrarAluno ? l.aluno_nome : rotuloMesCurto(l.competencia));

  const fecharDispensa = () => {
    setDispensando(null);
    setMotivo('');
  };

  const executar = async (acao, mensagem) => {
    setProcessando(true);
    try {
      await acao();
      showToast.success(mensagem);
      return true;
    } catch (error) {
      console.error('[QuadroARegistrar]', error);
      showToast.error(mensagemErroLancamento(error));
      return false;
    } finally {
      setProcessando(false);
      invalidarConsultasFinanceiras(queryClient);
    }
  };

  const confirmarDispensa = async (e) => {
    e.preventDefault();
    const l = dispensando;
    const ok = await executar(
      () => financeiroService.dispensarMes(l.plano_aluno_id, l.competencia, motivo.trim()),
      `${rotuloMesCurto(l.competencia)} de ${l.aluno_nome} dispensado.`,
    );
    if (ok) fecharDispensa();
  };

  const desfazer = (l) => executar(
    () => financeiroService.desfazerDispensa(l.plano_aluno_id, l.competencia),
    `${rotuloMesCurto(l.competencia)} de ${l.aluno_nome} voltou para "a registrar".`,
  );

  return (
    <Surface variant="card" padding="none" className="overflow-hidden">
      <div className="border-l-4 border-warning bg-warning-soft px-5 py-4 flex flex-wrap items-center justify-between gap-2">
        <h3 className="font-black text-sm text-warning-soft-foreground flex items-center gap-3">
          <ClipboardList size={18} /> {`${titulo} (${aRegistrar.length})`}
        </h3>
        <span className="font-black text-sm text-warning-soft-foreground">{formatarMoeda(totalARegistrar(linhas))}</span>
      </div>

      <ul className="divide-y divide-border">
        {aRegistrar.map((l) => (
          <li key={chaveDa(l)} className="px-5 py-3 flex flex-wrap items-center justify-between gap-3">
            <div className="min-w-0">
              <p className="font-bold text-sm text-foreground">{nomeDa(l)}</p>
              <p className="text-xs text-muted-foreground">
                {l.plano_nome} · venc. {dataBR(l.data_vencimento)} · {formatarMoeda(l.valor)}
              </p>
            </div>
            <div className="flex gap-2">
              <Button variant="success" size="sm" disabled={processando} onClick={() => setRegistrando(l)}>
                Registrar pagamento
              </Button>
              <Button variant="ghost" size="sm" disabled={processando} onClick={() => setDispensando(l)}>
                Dispensar
              </Button>
            </div>
          </li>
        ))}
        {dispensadas.map((l) => (
          <li key={chaveDa(l)} className="px-5 py-3 flex flex-wrap items-center justify-between gap-3">
            <p className="text-xs text-muted-foreground min-w-0">
              <span className="font-bold">{nomeDa(l)}</span> · {l.plano_nome} · dispensado: {l.dispensa_motivo}
            </p>
            <Button variant="ghost" size="sm" disabled={processando} onClick={() => desfazer(l)}>Desfazer</Button>
          </li>
        ))}
      </ul>

      <ModalAdicionarPagamentoManual
        isOpen={!!registrando}
        onClose={() => setRegistrando(null)}
        alunoFixo={registrando ? { id: registrando.aluno_id, nome_completo: registrando.aluno_nome } : undefined}
        inicial={registrando}
      />

      <Modal aberto={!!dispensando} fechar={fecharDispensa} title="Dispensar mês" size="sm">
        {dispensando && (
          <form onSubmit={confirmarDispensa} className="space-y-4">
            <p className="text-sm text-foreground/80">
              {`${rotuloMesCurto(dispensando.competencia)} de ${dispensando.aluno_nome} (${dispensando.plano_nome}) sai do aviso. Nenhum pagamento nem comissão é criado, e dá para desfazer depois.`}
            </p>
            <div>
              <Label className="block mb-1.5">Motivo</Label>
              <Input
                value={motivo}
                onChange={(e) => setMotivo(e.target.value)}
                placeholder="Ex: mês combinado sem cobrança"
                maxLength={200}
                required
              />
            </div>
            <Button type="submit" variant="brand" fullWidth loading={processando} disabled={!motivo.trim()}>
              Dispensar mês
            </Button>
          </form>
        )}
      </Modal>
    </Surface>
  );
}
