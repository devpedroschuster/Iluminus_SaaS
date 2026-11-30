import React, { useRef, useState } from 'react';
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

export default function ModalFechamentos({ onAlterado }) {
  const { fechamentos, isLoading, invalidar } = useFechamentos();
  const [form, setForm] = useState(FORM_VAZIO);
  const [previa, setPrevia] = useState(null);
  const [carregandoPrevia, setCarregandoPrevia] = useState(false);
  const [reabrindo, setReabrindo] = useState(null);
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

  function mudar(campo, valor) {
    pedidoPreviaRef.current += 1;
    setForm((f) => ({ ...f, [campo]: valor }));
    setPrevia(null);
    setCarregandoPrevia(false);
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
      setForm(FORM_VAZIO);
      setPrevia(null);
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
      showToast.success(`Agenda reaberta. ${plural(r?.remarcadas, 'aula remarcada', 'aulas remarcadas')}.`);
      setReabrindo(null);
      depois();
    } catch (err) {
      console.error('[ModalFechamentos] reabrir:', err);
      showToast.error(msgErro(err, 'Erro ao reabrir a agenda.'));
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

        <Button type="button" variant="outline" loading={carregandoPrevia} onClick={verPrevia}>
          Ver o que será desmarcado
        </Button>

        {previa && (
          <div className="rounded-2xl border border-border bg-muted/40 p-3 text-sm text-foreground">
            <p>
              Vai desmarcar <strong>{plural(previa.alunas, 'aluna', 'alunas')}</strong> em{' '}
              <strong>{plural(previa.aulas, 'aula', 'aulas')}</strong>.{' '}
              {previa.alunas === 1 ? 'Ela fica' : 'Elas ficam'} com a aula em haver.
            </p>
            <ListaLeads leads={previa.leads} />
            <Button type="button" variant="primary" className="mt-3" loading={gravando} disabled={gravando} onClick={fechar}>
              <CalendarX2 size={16} /> Fechar agenda
            </Button>
          </div>
        )}
      </div>

      <div>
        <h4 className="font-bold text-sm text-foreground mb-3">Fechamentos futuros</h4>
        {isLoading ? (
          <p className="text-sm text-muted-foreground">Carregando...</p>
        ) : fechamentos.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhum fechamento futuro.</p>
        ) : (
          <ul className="space-y-2">
            {fechamentos.map((f) => (
              <li key={f.id} className="flex items-start justify-between gap-3 rounded-xl border border-destructive/20 bg-destructive-soft p-3 text-destructive">
                <div className="min-w-0">
                  <span className="block text-sm font-black">{rotuloFechamento(f)}</span>
                  <span className="block text-xs opacity-90">{f.motivo}</span>
                  <span className="block text-xs opacity-90">
                    {plural(f.alunas, 'aluna', 'alunas')} · {plural(f.desmarcacoes, 'desmarcação', 'desmarcações')}
                  </span>
                  <ListaLeads leads={f.leads} />
                </div>
                <Button type="button" variant="outline" size="sm" onClick={() => setReabrindo(f)}>
                  Reabrir
                </Button>
              </li>
            ))}
          </ul>
        )}
      </div>

      <ModalConfirmacao
        isOpen={!!reabrindo}
        onClose={() => setReabrindo(null)}
        onConfirm={reabrir}
        titulo="Reabrir agenda"
        mensagem={reabrindo
          ? `Reabrir a agenda em ${rotuloFechamento(reabrindo)}? As alunas desmarcadas por este fechamento voltam a ficar marcadas (menos as que já usaram a aula em reposição e as que estão com o plano pausado ou fora do plano nessa data, que continuam com a aula em haver).`
          : ''}
        textoConfirmar="Reabrir"
        tipo="warning"
        loading={gravando}
      />
    </div>
  );
}
