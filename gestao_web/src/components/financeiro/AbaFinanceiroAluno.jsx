import React, { useState, useMemo } from 'react';
import { Plus, Clock, CheckCircle, CalendarCheck } from 'lucide-react';
import { useQuery } from '@tanstack/react-query';
import { alunosService } from '../../services/alunosService';
import { rotuloPlanoAluno } from '../../lib/planosAluno';
import { useMensalidadesDoAluno } from '../../hooks/useFinanceiro';
import { useARegistrar } from '../../hooks/useARegistrar';
import { TableSkeleton } from '../shared/Loading';
import EmptyState from '../ui/EmptyState';
import Surface from '../ui/Surface';
import Button from '../ui/Button';
import ModalAdicionarPagamentoManual from '../ModalAdicionarPagamentoManual';
import TabelaMensalidades from './TabelaMensalidades';
import QuadroARegistrar from './QuadroARegistrar';
import { useModaisLancamento } from './useModaisLancamento';
import { formatarMoeda, formatarData, hojeBrasilia } from '../../lib/utils';
import {
  resumoFinanceiroAluno,
  filtrarPorStatus,
  ordenarMensalidades,
  rotuloFormaPagamento,
} from '../../lib/mensalidades';

const FILTROS = [
  { valor: 'todos',     label: 'Todas'     },
  { valor: 'em_aberto', label: 'Em aberto' },
  { valor: 'pago',      label: 'Pagas'     },
];

const ICON_TONE = {
  warning: 'bg-warning-soft text-warning-soft-foreground',
  success: 'bg-success-soft text-success-soft-foreground',
  info:    'bg-info-soft text-info-soft-foreground',
};

const CardResumo = ({ titulo, valor, detalhe, icone, tone }) => (
  <Surface variant="card" className="flex items-center gap-4">
    <div className={`p-4 rounded-2xl shrink-0 ${ICON_TONE[tone]}`}>
      {React.cloneElement(icone, { size: 24 })}
    </div>
    <div>
      <p className="text-muted-foreground text-xs font-bold uppercase tracking-wide">{titulo}</p>
      <p className="text-2xl font-black text-foreground">{valor}</p>
      <p className="text-xs text-muted-foreground">{detalhe}</p>
    </div>
  </Surface>
);

export default function AbaFinanceiroAluno({ aluno, alunoId }) {
  const hoje = hojeBrasilia();
  const { mensalidades, loading, erro, refetch } = useMensalidadesDoAluno(alunoId);
  const aRegistrar = useARegistrar(alunoId);
  const { acoes, modais } = useModaisLancamento();
  const [filtro, setFiltro] = useState('todos');
  const [modalAberto, setModalAberto] = useState(false);

  // Vários planos: cada cobrança mostra de qual plano é.
  const { data: planosDoAluno = [] } = useQuery({
    queryKey: ['aluno-planos-aluno', String(alunoId)],
    queryFn: () => alunosService.listarPlanosDoAluno(alunoId),
    enabled: !!alunoId,
  });
  const rotuloPlano = useMemo(() => {
    if (planosDoAluno.length <= 1) return undefined;
    return (item) => (item.plano_aluno ? rotuloPlanoAluno(item.plano_aluno, planosDoAluno) : null);
  }, [planosDoAluno]);

  const resumo = useMemo(() => resumoFinanceiroAluno(mensalidades, hoje), [mensalidades, hoje]);
  const lista = useMemo(
    () => ordenarMensalidades(filtrarPorStatus(mensalidades, filtro, hoje), hoje),
    [mensalidades, filtro, hoje],
  );

  const { emAberto, pagoNoAno, ultimoPagamento } = resumo;
  // Carregando ou com erro, os cartões mostram "—", não um R$ 0,00 que parece real.
  const semDados = loading || !!erro;
  const quantasCobrancas = (n) => `${n} ${n === 1 ? 'cobrança' : 'cobranças'}`;

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-3">
        <h2 className="text-xl font-black text-foreground">Financeiro</h2>
        <Button variant="success" onClick={() => setModalAberto(true)} leftIcon={<Plus size={18} />}>
          Novo lançamento
        </Button>
      </div>

      <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
        <CardResumo
          titulo="Em aberto"
          valor={semDados ? '—' : formatarMoeda(emAberto.total)}
          detalhe={semDados ? '—' : quantasCobrancas(emAberto.quantidade)}
          icone={<Clock />}
          tone="warning"
        />
        <CardResumo
          titulo={`Pago em ${pagoNoAno.ano}`}
          valor={semDados ? '—' : formatarMoeda(pagoNoAno.total)}
          detalhe={semDados ? '—' : quantasCobrancas(pagoNoAno.quantidade)}
          icone={<CheckCircle />}
          tone="success"
        />
        <CardResumo
          titulo="Último pagamento"
          valor={!semDados && ultimoPagamento ? formatarData(ultimoPagamento.data) : '—'}
          detalhe={!semDados && ultimoPagamento ? rotuloFormaPagamento(ultimoPagamento.forma) : '—'}
          icone={<CalendarCheck />}
          tone="info"
        />
      </div>

      <QuadroARegistrar
        titulo="A registrar"
        linhas={aRegistrar.linhas}
        erro={aRegistrar.erro}
        onTentarDeNovo={aRegistrar.refetch}
      />

      <div className="flex gap-1.5">
        {FILTROS.map(({ valor, label }) => (
          <button
            key={valor}
            onClick={() => setFiltro(valor)}
            className={`px-3 py-1.5 rounded-lg text-xs font-bold transition-all border ${
              filtro === valor
                ? 'bg-foreground text-background border-foreground'
                : 'bg-card text-muted-foreground border-border hover:border-foreground/30'
            }`}
          >
            {label}
          </button>
        ))}
      </div>

      {loading ? (
        <TableSkeleton />
      ) : erro ? (
        <Surface variant="card" className="flex flex-col items-center gap-3 text-center">
          <p className="text-muted-foreground">Não foi possível carregar o financeiro deste aluno.</p>
          <Button variant="outline" onClick={() => refetch()}>Tentar de novo</Button>
        </Surface>
      ) : (
        <TabelaMensalidades
          itens={lista}
          mostrarAluno={false}
          acoes={acoes}
          hoje={hoje}
          rotuloPlano={rotuloPlano}
          vazio={<EmptyState titulo="Nenhuma cobrança" mensagem="Nenhuma cobrança lançada para este aluno." />}
        />
      )}

      {modais}

      <ModalAdicionarPagamentoManual
        isOpen={modalAberto}
        onClose={() => setModalAberto(false)}
        alunoFixo={{ id: alunoId, nome_completo: aluno?.nome_completo }}
      />
    </div>
  );
}
