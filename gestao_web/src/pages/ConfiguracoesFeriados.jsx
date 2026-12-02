import React, { useRef, useState } from 'react';
import { Calendar, DownloadCloud, AlertCircle, CalendarX2 } from 'lucide-react';
import { feriadosService } from '../services/feriadosService';
import { fechamentoService } from '../services/fechamentoService';
import { showToast } from '../components/shared/showToast';
import Button from '../components/ui/Button';
import Input from '../components/ui/Input';
import Surface from '../components/ui/Surface';
import { hojeBrasilia } from '../lib/utils';
import { feriadosParaImportar, plural, rotuloFechamento } from '../lib/fechamentoAgenda';
import { useFechamentos } from './Agenda/hooks/useFechamentos';

const msgErro = (err, padrao) => err?.message || padrao;
const dataBr = (iso) => `${iso.slice(8, 10)}/${iso.slice(5, 7)}/${iso.slice(0, 4)}`;

export default function ConfiguracoesFeriados() {
  const [ano, setAno] = useState(new Date().getFullYear());
  const [buscando, setBuscando] = useState(false);
  // Cada item: { data, nome, previa: { alunas, aulas, ... }, marcado }
  const [itens, setItens] = useState(null);
  // Só busca com a lista de fechamentos carregada: sem ela, todo feriado
  // pareceria novo e a importação duplicaria fechamentos.
  // Nem durante uma nova busca (ex.: logo depois de importar): a lista em mãos
  // ainda não tem o que acabou de ser criado.
  const { fechamentos, isLoading, atualizando, carregado, isError, invalidar } = useFechamentos();
  const listaPronta = carregado && !atualizando;
  // Um segundo clique criaria os fechamentos duas vezes: o ref vale na hora,
  // o estado desabilita o botão na tela.
  const [gravando, setGravando] = useState(false);
  const gravandoRef = useRef(false);

  const buscar = async () => {
    if (!listaPronta) return;
    setBuscando(true);
    setItens(null);
    try {
      const doAno = await feriadosService.buscarFeriadosNacionais(ano);
      const novos = feriadosParaImportar(doAno, carregado ? fechamentos : null, hojeBrasilia());
      const comPrevia = await Promise.all(
        novos.map(async (f) => ({
          ...f,
          previa: await fechamentoService.previa({ dataInicio: f.data, dataFim: f.data, horaInicio: null, horaFim: null }),
          marcado: true,
        })),
      );
      setItens(comPrevia);
    } catch (err) {
      console.error('[ConfiguracoesFeriados] buscar:', err);
      showToast.error(msgErro(err, 'Não foi possível buscar os feriados. Tente novamente.'));
    } finally {
      setBuscando(false);
    }
  };

  const alternar = (data) =>
    setItens((lista) => lista.map((i) => (i.data === data ? { ...i, marcado: !i.marcado } : i)));

  const selecionados = (itens ?? []).filter((i) => i.marcado);

  const criarSelecionados = async () => {
    if (gravandoRef.current || selecionados.length === 0) return;
    gravandoRef.current = true;
    setGravando(true);
    let criados = 0;
    try {
      for (const f of selecionados) {
        await fechamentoService.criar({
          dataInicio: f.data,
          dataFim: f.data,
          horaInicio: null,
          horaFim: null,
          motivo: `${f.nome} (Feriado Nacional)`,
          origem: 'feriado_nacional',
        });
        criados += 1;
      }
      showToast.success(`${plural(criados, 'fechamento criado', 'fechamentos criados')}.`);
      setItens(null);
    } catch (err) {
      console.error('[ConfiguracoesFeriados] criar:', err);
      showToast.error(
        `${msgErro(err, 'Erro ao criar os fechamentos.')}${criados ? ` (${plural(criados, 'já criado', 'já criados')} antes do erro.)` : ''}`,
      );
      // Quem já foi criado sai da lista; o resto segue para tentar de novo.
      const feitos = new Set(selecionados.slice(0, criados).map((f) => f.data));
      setItens((lista) => lista?.filter((i) => !feitos.has(i.data)) ?? null);
    } finally {
      if (criados > 0) invalidar();
      gravandoRef.current = false;
      setGravando(false);
    }
  };

  return (
    <div className="max-w-4xl mx-auto p-8 animate-in fade-in">

      {/* Cabeçalho */}
      <div className="mb-8">
        <h1 className="text-2xl font-black text-foreground tracking-tight flex items-center gap-2">
          <Calendar className="text-primary-text" />
          Calendário e Feriados
        </h1>
        <p className="text-muted-foreground font-medium">
          Feche a agenda nos feriados nacionais. Alunas com aula no dia ficam com a aula em haver.
        </p>
      </div>

      {/* Card principal */}
      <Surface variant="card" padding="xl" className="flex flex-col md:flex-row items-center gap-8">

        {/* Coluna esquerda */}
        <div className="flex-1 space-y-4">
          <h2 className="text-lg font-bold text-foreground">
            Importação Automática (Brasil API)
          </h2>
          <p className="text-muted-foreground text-sm leading-relaxed">
            Busque os feriados nacionais de um ano, veja quantas alunas seriam desmarcadas
            em cada um e escolha quais fechar. Feriados locais (como 20 de Setembro) devem
            continuar sendo fechados manualmente pelo botão &quot;Fechar agenda&quot; na Agenda.
          </p>

          <div className="flex items-center gap-4 pt-4">
            <Input
              as="select"
              value={ano}
              onChange={(e) => { setAno(Number(e.target.value)); setItens(null); }}
              className="w-32 font-bold"
            >
              {[2024, 2025, 2026, 2027, 2028].map(y => (
                <option key={y} value={y}>{y}</option>
              ))}
            </Input>

            <Button
              variant="brand"
              size="lg"
              onClick={buscar}
              loading={buscando}
              disabled={gravando || !listaPronta}
              leftIcon={<DownloadCloud size={20} />}
            >
              {buscando ? 'Buscando...' : `Importar feriados de ${ano}`}
            </Button>
          </div>
          {isError && (
            <p className="text-sm font-bold text-destructive">
              Não foi possível carregar os fechamentos existentes; a importação fica desligada até recarregar a página.
            </p>
          )}
        </div>

        {/* Coluna direita */}
        <div className="w-full md:w-1/3 bg-primary-soft rounded-3xl p-6 border border-primary/20">
          <div className="flex items-center gap-2 text-foreground font-black mb-2">
            <AlertCircle size={20} className="text-primary-text" />
            Como funciona?
          </div>
          <p className="text-sm text-foreground/70 font-medium">
            Só aparecem feriados de hoje em diante e que a agenda ainda não fechou
            por inteiro. Você pode buscar de novo quando quiser sem duplicar fechamentos.
          </p>
        </div>
      </Surface>

      {/* Prévia da importação */}
      {itens && (
        <Surface variant="card" padding="none" className="mt-8 overflow-hidden animate-in slide-in-from-bottom-4">
          <div className="px-6 py-4 border-b border-border bg-muted/40 font-bold text-foreground">
            {itens.length === 0
              ? `Nenhum feriado de ${ano} para fechar: todos já passaram ou já estão fechados.`
              : 'Feriados que serão fechados:'}
          </div>

          {itens.length > 0 && (
            <>
              <ul className="divide-y divide-border">
                {itens.map((f) => (
                  <li key={f.data}>
                    <label className="flex items-center gap-4 p-4 pl-6 cursor-pointer hover:bg-muted/50 transition-colors">
                      <input type="checkbox" checked={f.marcado} disabled={gravando} onChange={() => alternar(f.data)} />
                      <span className="font-bold text-foreground w-28">{dataBr(f.data)}</span>
                      <span className="flex-1 font-medium text-muted-foreground">{f.nome}</span>
                      <span className="text-xs font-bold text-foreground">
                        {plural(f.previa?.alunas, 'aluna desmarcada', 'alunas desmarcadas')}
                      </span>
                    </label>
                  </li>
                ))}
              </ul>
              <div className="p-4 pl-6 border-t border-border">
                <Button
                  variant="primary"
                  loading={gravando}
                  disabled={gravando || selecionados.length === 0}
                  onClick={criarSelecionados}
                  leftIcon={<CalendarX2 size={16} />}
                >
                  Criar fechamentos selecionados
                </Button>
              </div>
            </>
          )}
        </Surface>
      )}

      {/* Fechamentos existentes (reabrir fica na Agenda) */}
      <div className="mt-8">
        <h2 className="font-bold text-foreground mb-3">Fechamentos futuros</h2>
        {isLoading ? (
          <p className="text-sm text-muted-foreground">Carregando...</p>
        ) : isError ? (
          <p className="text-sm text-destructive">Erro ao carregar os fechamentos.</p>
        ) : fechamentos.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhum fechamento futuro.</p>
        ) : (
          <ul className="space-y-2">
            {fechamentos.map((f) => (
              <li key={f.id} className="rounded-xl border border-destructive/20 bg-destructive-soft p-3 text-destructive-soft-foreground">
                <span className="block text-sm font-black">{rotuloFechamento(f)}</span>
                <span className="block text-xs opacity-90">{f.motivo}</span>
              </li>
            ))}
          </ul>
        )}
        <p className="mt-3 text-xs text-muted-foreground">Para reabrir um fechamento, use &quot;Fechar agenda&quot; na Agenda.</p>
      </div>
    </div>
  );
}
