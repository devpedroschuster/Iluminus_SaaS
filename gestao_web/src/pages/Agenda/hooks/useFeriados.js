import { useState } from 'react';
import { fechamentoService } from '../../../services/fechamentoService';
import { showToast } from '../../../components/shared/showToast';

export function useFeriados(refetch) {
  const [novoFeriado, setNovoFeriado] = useState({ data: '', descricao: '' });
  const [savingFeriado, setSavingFeriado] = useState(false);
  const [feriadoParaExcluir, setFeriadoParaExcluir] = useState(null);

  async function salvarFeriado(e) {
    e.preventDefault();
    if (savingFeriado) return;
    setSavingFeriado(true);
    try {
      await fechamentoService.criar({ dataInicio: novoFeriado.data, dataFim: novoFeriado.data, motivo: novoFeriado.descricao });
      showToast.success("Bloqueio adicionado na agenda!");
      setNovoFeriado({ data: '', descricao: '' });
      refetch();
    } catch {
      showToast.error("Erro ao salvar bloqueio.");
    } finally {
      setSavingFeriado(false);
    }
  }

  const solicitarExclusao = (id) => setFeriadoParaExcluir(id);
  const cancelarExclusao = () => setFeriadoParaExcluir(null);

  async function confirmarExclusao() {
    if (!feriadoParaExcluir) return;
    try {
      await fechamentoService.reabrir(feriadoParaExcluir);
      showToast.success("Bloqueio removido.");
      refetch();
    } catch {
      showToast.error("Erro ao remover bloqueio.");
    } finally {
      setFeriadoParaExcluir(null);
    }
  }

  return { 
    novoFeriado, setNovoFeriado, savingFeriado, salvarFeriado, 
    feriadoParaExcluir, solicitarExclusao, confirmarExclusao, cancelarExclusao 
  };
}