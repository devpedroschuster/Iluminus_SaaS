import React, { useEffect, useRef, useState } from 'react';
import { CalendarX2 } from 'lucide-react';
import { ModalConfirmacao } from '../../../components/ui/Modal';
import Input from '../../../components/ui/Input';
import Button from '../../../components/ui/Button';
import { showToast } from '../../../components/shared/showToast';
import { fechamentoService } from '../../../services/fechamentoService';
import { hojeBrasilia } from '../../../lib/utils';
import { plural, rotuloFechamento, validarFormFechamento } from '../../../lib/fechamentoAgenda';
import { useFechamentos } from '../hooks/useFechamentos';

const FORM_VAZIO = { dataInicio: '', dataFim: '', soHoras: false, horaInicio: '', horaFim: '', motivo: '' };

const diaMes = (iso) => `${iso.slice(8, 10)}/${iso.slice(5, 7)}`;
const hhmm = (h) => String(h ?? '').slice(0, 5);
const msgErro = (err, padrao) => err?.message || padrao;

function periodoDoForm(form) {
  return {
    dataInicio: form.dataInicio,
    dataFim: form.dataFim || form.dataInicio,
    horaInicio: form.soHoras ? form.horaInicio : null,
    horaFim: form.soHoras ? form.horaFim : null,
  };
}

function Campo({ rotulo, children }) {
  return (
    <label className="block space-y-1">
      <span className="text-xs font-black uppercase tracking-wide text-muted-foreground">{rotulo}</span>
      {children}
    </label>
  );
}

function ListaLeads({ leads }) {
  if (!leads?.length) return null;
  return (
    <div className="mt-2 text-xs text-muted-foreground">
      <p className="font-bold">
        {plural(leads.length, 'aula experimental', 'aulas experimentais')} neste período
        ({leads.length === 1 ? 'não será mexida' : 'não serão mexidas'}):
      </p>
      <ul className="mt-1 space-y-0.5">
        {leads.map((l, i) => (
          <li key={`${l.lead_id}-${l.data_aula}-${i}`}>
            {l.nome} — {diaMes(l.data_aula)} {hhmm(l.horario)}
          </li>
        ))}
      </ul>
    </div>
  );
}

// Mesmo texto para a prévia do formulário e a de um fechamento pendente.
function TextoPrevia({ alunas, aulas, leads }) {
  return (
    <>
      <p>
        Vai desmarcar <strong>{plural(alunas, 'aluna', 'alunas')}</strong> em{' '}
        <strong>{plural(aulas, 'aula', 'aulas')}</strong>.{' '}
        {alunas === 1 ? 'Ela fica' : 'Elas ficam'} com a aula em haver.
      </p>
      <ListaLeads leads={leads} />
    </>
  );
}

const linhaNaoRemarcada = (n) =>
  `${n.nome} — ${diaMes(n.data_aula)} ${hhmm(n.horario)} ${n.atividade}: ${n.motivo}`;

function ListaNaoRemarcadas({ itens, onEntendi }) {
  if (!itens.length) return null;
  return (
    <div className="rounded-2xl border border-warning/30 bg-warning-soft p-3 text-sm text-foreground">
      <p className="font-bold">Não voltaram a ficar marcadas:</p>
      <ul className="mt-1 space-y-0.5 text-xs">
        {itens.map((n, i) => (
          <li key={`${n.aluno_id}-${n.data_aula}-${n.horario}-${i}`}>{linhaNaoRemarcada(n)}</li>
        ))}
      </ul>
      <Button type="button" variant="outline" size="sm" className="mt-3" onClick={onEntendi}>
        Entendi
      </Button>
    </div>
  );
}

// Pendente: ainda não desmarcou ninguém (aplicado_em nulo).
const pendente = (f) => f.aplicado_em == null;

const mensagemReabrir = (f) =>
  pendente(f)
    ? `Remover o fechamento pendente de ${rotuloFechamento(f)}? Ninguém foi desmarcado ainda.`
    : `Reabrir a agenda em ${rotuloFechamento(f)}? As alunas desmarcadas por este fechamento voltam a ficar marcadas, menos as que já usaram a aula em reposição, as inativas, as com o plano pausado ou fora do plano nessa data e, nas aulas avulsas, as sem cota na semana.`;

const mensagemAplicar = (f) =>
  `Aplicar o fechamento de ${rotuloFechamento(f)}? ${plural(f.alunas, 'aluna', 'alunas')} ${
    f.alunas === 1 ? 'será desmarcada e fica' : 'serão desmarcadas e ficam'
  } com a aula em haver.`;

export default function ModalFechamentos({ onAlterado }) {
  const { fechamentos, isLoading, invalidar } = useFechamentos();
  const [form, setForm] = useState(FORM_VAZIO);
  const [previa, setPrevia] = useState(null);
  const [carregandoPrevia, setCarregandoPrevia] = useState(false);
  const [reabrindo, setReabrindo] = useState(null);
  // Fechamento pendente com a prévia aberta na lista / em confirmação.
  const [previaPendenteId, setPreviaPendenteId] = useState(null);
  const [aplicando, setAplicando] = useState(null);
  // Quem o último reabrir não conseguiu remarcar (só a gestão vê, aqui).
  const [naoRemarcadas, setNaoRemarcadas] = useState([]);
  // Um segundo clique em "Fechar agenda"/"Reabrir" criaria dois fechamentos ou
  // dois reabrires: o ref vale na hora, o estado desabilita o botão na tela.
  const [gravando, setGravando] = useState(false);
  const gravandoRef = useRef(false);

  async function gravarUmaVez(acao) {
    if (gravandoRef.current) return;
    gravandoRef.current = true;
    setGravando(true);
    try {
      await acao();
    } finally {
      gravandoRef.current = false;
      setGravando(false);
    }
  }

  // Cada prévia pedida ganha um número; mudar o formulário invalida o pedido em
  // andamento, e o resultado de um pedido velho é descartado ao chegar.
  const pedidoPreviaRef = useRef(0);

  // Fechar o modal também descarta a prévia em andamento.
  useEffect(() => {
    const pedidos = pedidoPreviaRef;
    return () => { pedidos.current += 1; };
  }, []);

  function descartarPrevia() {
    pedidoPreviaRef.current += 1;
    setPrevia(null);
    setCarregandoPrevia(false);
  }

  function mudar(campo, valor) {
    descartarPrevia();
    setForm((f) => ({ ...f, [campo]: valor }));
  }

  function limparForm() {
    descartarPrevia();
    setForm(FORM_VAZIO);
  }

  const depois = () => {
    invalidar();
    onAlterado?.();
  };

  async function verPrevia() {
    const erro = validarFormFechamento(form, hojeBrasilia());
    if (erro) return showToast.error(erro);
    const pedido = ++pedidoPreviaRef.current;
    const atual = () => pedido === pedidoPreviaRef.current;
    setCarregandoPrevia(true);
    try {
      const resultado = await fechamentoService.previa(periodoDoForm(form));
      if (atual()) setPrevia(resultado);
    } catch (err) {
      if (!atual()) return;
      console.error('[ModalFechamentos] previa:', err);
      showToast.error(msgErro(err, 'Erro ao calcular o que será desmarcado.'));
    } finally {
      if (atual()) setCarregandoPrevia(false);
    }
  }

  const fechar = () => gravarUmaVez(async () => {
    const erro = validarFormFechamento(form, hojeBrasilia());
    if (erro) return showToast.error(erro);
    try {
      const r = await fechamentoService.criar({ ...periodoDoForm(form), motivo: form.motivo.trim() });
      showToast.success(`Agenda fechada. ${plural((r?.canceladas ?? 0) + (r?.criadas ?? 0), 'aula desmarcada', 'aulas desmarcadas')}.`);
      limparForm();
      depois();
    } catch (err) {
      console.error('[ModalFechamentos] criar:', err);
      showToast.error(msgErro(err, 'Erro ao fechar a agenda.'));
    }
  });

  const reabrir = () => gravarUmaVez(async () => {
    if (!reabrindo) return;
    try {
      const r = await fechamentoService.reabrir(reabrindo.id);
      // removidas: linhas de fixo apagadas (o fixo volta a ser presumido),
      // também aulas de volta para a aluna.
      showToast.success(pendente(reabrindo)
        ? 'Fechamento pendente removido.'
        : `Agenda reaberta. ${plural((r?.remarcadas ?? 0) + (r?.removidas ?? 0), 'aula remarcada', 'aulas remarcadas')}.`);
      setNaoRemarcadas(r?.nao_remarcadas ?? []);
      setReabrindo(null);
      depois();
    } catch (err) {
      console.error('[ModalFechamentos] reabrir:', err);
      showToast.error(msgErro(err, 'Erro ao reabrir a agenda.'));
    }
  });

  const aplicar = () => gravarUmaVez(async () => {
    if (!aplicando) return;
    try {
      const r = await fechamentoService.aplicar(aplicando.id);
      showToast.success(`Fechamento aplicado. ${plural((r?.canceladas ?? 0) + (r?.criadas ?? 0), 'aula desmarcada', 'aulas desmarcadas')}.`);
      setAplicando(null);
      setPreviaPendenteId(null);
      depois();
    } catch (err) {
      console.error('[ModalFechamentos] aplicar:', err);
      showToast.error(msgErro(err, 'Erro ao aplicar o fechamento.'));
    }
  });

  return (
    <div className="space-y-6 pt-2">
      <div className="space-y-3">
        <div className="grid grid-cols-2 gap-3">
          <Campo rotulo="De">
            <Input type="date" value={form.dataInicio} onChange={(e) => mudar('dataInicio', e.target.value)} />
          </Campo>
          <Campo rotulo="Até">
            <Input type="date" min={form.dataInicio || undefined} value={form.dataFim || form.dataInicio}
              onChange={(e) => mudar('dataFim', e.target.value)} />
          </Campo>
        </div>

        <label className="flex items-center gap-2 text-sm font-bold text-foreground">
          <input type="checkbox" checked={form.soHoras} onChange={(e) => mudar('soHoras', e.target.checked)} />
          Só algumas horas
        </label>

        {form.soHoras && (
          <div className="grid grid-cols-2 gap-3">
            <Campo rotulo="Das">
              <Input type="time" value={form.horaInicio} onChange={(e) => mudar('horaInicio', e.target.value)} />
            </Campo>
            <Campo rotulo="Às">
              <Input type="time" value={form.horaFim} onChange={(e) => mudar('horaFim', e.target.value)} />
            </Campo>
          </div>
        )}

        <Campo rotulo="Motivo">
          <Input type="text" placeholder="Ex: Feriado Nacional" value={form.motivo}
            onChange={(e) => mudar('motivo', e.target.value)} />
        </Campo>

        <div className="flex flex-wrap gap-2">
          <Button type="button" variant="outline" loading={carregandoPrevia} onClick={verPrevia}>
            Ver o que será desmarcado
          </Button>
          <Button type="button" variant="ghost" onClick={limparForm}>
            Limpar
          </Button>
        </div>

        {previa && (
          <div className="rounded-2xl border border-border bg-muted/40 p-3 text-sm text-foreground">
            <TextoPrevia alunas={previa.alunas} aulas={previa.aulas} leads={previa.leads} />
            <Button type="button" variant="primary" className="mt-3" loading={gravando} disabled={gravando} onClick={fechar}>
              <CalendarX2 size={16} /> Fechar agenda
            </Button>
          </div>
        )}
      </div>

      <ListaNaoRemarcadas itens={naoRemarcadas} onEntendi={() => setNaoRemarcadas([])} />

      <div>
        <h4 className="font-bold text-sm text-foreground mb-3">Fechamentos futuros</h4>
        {isLoading ? (
          <p className="text-sm text-muted-foreground">Carregando...</p>
        ) : fechamentos.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhum fechamento futuro.</p>
        ) : (
          <ul className="space-y-2">
            {fechamentos.map((f) => {
              const ehPendente = pendente(f);
              const comPrevia = ehPendente && previaPendenteId === f.id;
              return (
                <li key={f.id} className="rounded-xl border border-destructive/20 bg-destructive-soft p-3 text-destructive-soft-foreground">
                  <div className="flex items-start justify-between gap-3">
                    <div className="min-w-0">
                      <span className="flex flex-wrap items-center gap-2 text-sm font-black">
                        {rotuloFechamento(f)}
                        {ehPendente && (
                          <span className="rounded-full bg-warning-soft px-2 py-0.5 text-[10px] font-black uppercase tracking-wide text-warning-soft-foreground">
                            Pendente
                          </span>
                        )}
                      </span>
                      <span className="block text-xs opacity-90">{f.motivo}</span>
                      {ehPendente ? (
                        <span className="block text-xs opacity-90">Ainda não desmarcou ninguém.</span>
                      ) : (
                        <span className="block text-xs opacity-90">
                          {plural(f.alunas, 'aluna', 'alunas')} · {plural(f.desmarcacoes, 'desmarcação', 'desmarcações')}
                        </span>
                      )}
                      {!comPrevia && <ListaLeads leads={f.leads} />}
                    </div>
                    <div className="flex shrink-0 flex-col items-end gap-2">
                      {ehPendente && !comPrevia && (
                        <Button type="button" variant="outline" size="sm" onClick={() => setPreviaPendenteId(f.id)}>
                          Ver prévia e aplicar
                        </Button>
                      )}
                      <Button type="button" variant="outline" size="sm" onClick={() => setReabrindo(f)}>
                        Reabrir
                      </Button>
                    </div>
                  </div>
                  {comPrevia && (
                    <div className="mt-3 rounded-2xl border border-border bg-card p-3 text-sm text-foreground">
                      <TextoPrevia alunas={f.alunas} aulas={f.aulas} leads={f.leads} />
                      <div className="mt-3 flex flex-wrap gap-2">
                        <Button type="button" variant="primary" size="sm" loading={gravando} onClick={() => setAplicando(f)}>
                          <CalendarX2 size={16} /> Aplicar
                        </Button>
                        <Button type="button" variant="ghost" size="sm" onClick={() => setPreviaPendenteId(null)}>
                          Cancelar
                        </Button>
                      </div>
                    </div>
                  )}
                </li>
              );
            })}
          </ul>
        )}
      </div>

      <ModalConfirmacao
        isOpen={!!reabrindo}
        onClose={() => setReabrindo(null)}
        onConfirm={reabrir}
        titulo="Reabrir agenda"
        mensagem={reabrindo ? mensagemReabrir(reabrindo) : ''}
        textoConfirmar="Reabrir"
        tipo="warning"
        loading={gravando}
      />

      <ModalConfirmacao
        isOpen={!!aplicando}
        onClose={() => setAplicando(null)}
        onConfirm={aplicar}
        titulo="Aplicar fechamento"
        mensagem={aplicando ? mensagemAplicar(aplicando) : ''}
        textoConfirmar="Aplicar"
        tipo="warning"
        loading={gravando}
      />
    </div>
  );
}
