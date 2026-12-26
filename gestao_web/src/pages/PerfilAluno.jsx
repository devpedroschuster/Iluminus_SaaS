import React, { useState } from 'react';
import { useParams, useNavigate, useLocation } from 'react-router-dom';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import {
  User, CreditCard, Calendar, Activity,
  ArrowLeft, ExternalLink, FileText, CheckCircle, MapPin, Edit2, AlertTriangle,
  Link2, Save, TrendingUp, TrendingDown, Minus, MessageCircle, X, Phone,
  CalendarDays, BookOpen, RefreshCw, Plus, Trash2, Lock, Info, CalendarCheck,
  CalendarX, RotateCcw, Clock, KeyRound, Pause, Play, Wallet,
} from 'lucide-react';
import { supabase } from '../lib/supabase';
import {
  hojeBrasilia, derivarPlanoVigente, ehCobrancaIntegralDoCiclo, formatarMoeda, valorDevidoMensalidade,
  statusAcessoApp, STATUS_ACESSO_APP,
} from '../lib/utils';
import { consultasAfetadasPelaPausa, diasDevolvidosNoCiclo } from '../lib/pausaPlano';
import { invalidarConsultasFinanceiras } from '../lib/mensalidades';
import { normalizarDiaSemana, ordemDiaSemana } from '../lib/diaSemana';
import {
  planosValidos, rotuloPlanoAluno, planoSugerido, usoPorPlanoEArea,
  validarModalidades, montarItensModalidades,
} from '../lib/planosAluno';
import { alunosService, AVISO_CICLO_A_VISTA_SEM_COBRANCA } from '../services/alunosService';
import { financeiroService } from '../services/financeiroService';
import { TableSkeleton } from '../components/shared/Loading';
import { showToast } from '../components/shared/showToast';
import ModalRenovarPlano from '../components/ModalRenovarPlano';
import { ModalPausarPlano, ModalRetomarPlano, ModalAjustarPrevisao } from '../components/ModalPausaPlano';
import Surface from '../components/ui/Surface';
import Button from '../components/ui/Button';
import Badge from '../components/ui/Badge';
import Input from '../components/ui/Input';
import Modal, { ModalConfirmacao } from '../components/ui/Modal';
import ModalCredenciaisAcesso from '../components/ModalCredenciaisAcesso';
import AbaFinanceiroAluno from '../components/financeiro/AbaFinanceiroAluno';
import PlanosDoAluno from '../components/aluno/PlanosDoAluno';

// ─────────────────────────────────────────────────────────────
// Avatar
// ─────────────────────────────────────────────────────────────
const AVATAR_COLORS = [
  'bg-violet-500', 'bg-blue-500', 'bg-emerald-500',
  'bg-amber-500',  'bg-rose-500', 'bg-cyan-500',
  'bg-pink-500',   'bg-indigo-500',
];
function hashNome(nome = '') {
  let h = 0;
  for (let i = 0; i < nome.length; i++) h = (h * 31 + nome.charCodeAt(i)) | 0;
  return Math.abs(h);
}
function iniciais(nome = '') {
  const partes = nome.trim().split(/\s+/);
  if (partes.length === 1) return partes[0].slice(0, 2).toUpperCase();
  return (partes[0][0] + partes[partes.length - 1][0]).toUpperCase();
}
const AVATAR_SIZE = {
  sm:  { box: 'w-10 h-10 rounded-2xl', text: 'text-sm'  },
  md:  { box: 'w-16 h-16 rounded-2xl', text: 'text-xl'  },
  lg:  { box: 'w-24 h-24 rounded-3xl', text: 'text-3xl' },
};
const AlunoAvatar = ({ nome = '', avatarUrl = null, size = 'lg' }) => {
  const { box, text } = AVATAR_SIZE[size] ?? AVATAR_SIZE.lg;
  if (avatarUrl) {
    return (
      <img src={avatarUrl} alt={nome} className={`${box} object-cover shrink-0`} />
    );
  }
  const cor = AVATAR_COLORS[hashNome(nome) % AVATAR_COLORS.length];
  return (
    <div className={`${box} ${cor} flex items-center justify-center shrink-0`}>
      <span className={`${text} font-black text-white select-none`}>{iniciais(nome)}</span>
    </div>
  );
};

// ─────────────────────────────────────────────────────────────
// Helpers
// ─────────────────────────────────────────────────────────────
const LabelDado = ({ titulo, valor }) => (
  <div className="space-y-1">
    <label className="text-[10px] uppercase font-black text-muted-foreground tracking-widest block">
      {titulo}
    </label>
    <p className="font-bold text-foreground">
      {valor ?? <span className="text-muted-foreground italic font-medium">Não informado</span>}
    </p>
  </div>
);
const Th = ({ children, className = '' }) => (
  <th className={`p-5 text-[10px] font-black uppercase text-muted-foreground tracking-widest ${className}`}>
    {children}
  </th>
);
function gerarLinkWhatsApp(telefone, mensagem) {
  const num = (telefone || '').replace(/\D/g, '');
  if (!num) return null;
  const numCompleto = num.startsWith('55') ? num : `55${num}`;
  return `https://wa.me/${numCompleto}?text=${encodeURIComponent(mensagem)}`;
}
function BotaoWhatsApp({ aluno }) {
  const telefone = aluno?.telefone;
  const nome = aluno?.nome_completo?.split(' ')[0] || 'aluno(a)';
  const mensagem = `Olá ${nome}, tudo bem? Passando aqui pelo Iluminus para falar com você! 😊`;
  const link = gerarLinkWhatsApp(telefone, mensagem);
  if (!link) {
    return (
      <Button variant="ghost" size="md" leftIcon={<MessageCircle size={16} />}
        disabled title="Telefone não cadastrado" className="opacity-40 cursor-not-allowed">
        WhatsApp
      </Button>
    );
  }
  return (
    <Button as="a" href={link} target="_blank" rel="noreferrer" variant="outline" size="md"
      leftIcon={<MessageCircle size={16} className="text-emerald-500" />}
      className="border-emerald-200 text-emerald-700 hover:bg-emerald-50 dark:border-emerald-800 dark:text-emerald-400 dark:hover:bg-emerald-950">
      WhatsApp
    </Button>
  );
}

// ─────────────────────────────────────────────────────────────
// Modal Editar Cadastro
// ─────────────────────────────────────────────────────────────
// ─────────────────────────────────────────────────────────────
// ILU-76: Acesso ao app — criar login ou gerar nova senha provisória
// ─────────────────────────────────────────────────────────────
const DESCRICAO_ACESSO_APP = {
  sem_acesso:   'O aluno ainda não tem login no app.',
  senha_antiga: 'Login criado com a senha padrão antiga. Gere uma senha nova antes de divulgar o acesso ao aluno.',
  provisoria:   'Senha provisória gerada. Aguardando o aluno entrar e criar a própria senha.',
  ativo:        'O aluno já entrou e criou a própria senha.',
};

function CardAcessoApp({ aluno, alunoId, queryClient }) {
  const [processando, setProcessando] = useState(false);
  const [confirmarNovaSenha, setConfirmarNovaSenha] = useState(false);
  const [credenciais, setCredenciais] = useState(null);

  const status = statusAcessoApp(aluno);
  const info = STATUS_ACESSO_APP[status];
  const semEmail = !aluno?.email?.trim();

  async function executar(acao) {
    setProcessando(true);
    try {
      const { email, senha } = acao === 'criar'
        ? await alunosService.criarAcessoApp(aluno.id)
        : await alunosService.gerarNovaSenhaApp(aluno.id);
      setCredenciais({ nome: aluno.nome_completo, email, senha, tipo: acao === 'criar' ? 'novo' : 'nova_senha' });
      queryClient.invalidateQueries({ queryKey: ['aluno', alunoId] });
      queryClient.invalidateQueries({ queryKey: ['alunos'] });
    } catch (err) {
      showToast.error(err.message || 'Erro ao gerar o acesso ao app.');
    } finally {
      setProcessando(false);
    }
  }

  return (
    <Surface variant="card" padding="xl" className="space-y-5 md:col-span-2">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h3 className="font-black text-foreground flex items-center gap-2">
          <KeyRound size={20} className="text-primary-text" /> Acesso ao app
        </h3>
        <Badge tone={info.tone} variant="soft">{info.label}</Badge>
      </div>

      <p className="text-sm text-muted-foreground">{DESCRICAO_ACESSO_APP[status]}</p>

      <div className="flex flex-col md:flex-row md:items-center justify-between gap-4">
        <p className="text-sm text-foreground">
          {semEmail
            ? 'Cadastre um e-mail em "Editar Cadastro" para criar o acesso.'
            : <>Login: <strong className="break-all">{aluno.email}</strong></>}
        </p>
        {status === 'sem_acesso' ? (
          <Button variant="brand" size="md" leftIcon={<KeyRound size={16} />}
            onClick={() => executar('criar')} loading={processando} disabled={processando || semEmail}>
            Criar acesso
          </Button>
        ) : (
          <Button variant={status === 'senha_antiga' ? 'brand' : 'outline'} size="md" leftIcon={<RotateCcw size={16} />}
            onClick={() => setConfirmarNovaSenha(true)} loading={processando} disabled={processando}>
            Gerar nova senha
          </Button>
        )}
      </div>

      <ModalConfirmacao
        aberto={confirmarNovaSenha}
        fechar={() => setConfirmarNovaSenha(false)}
        onConfirm={() => executar('resetar_senha')}
        titulo="Gerar nova senha?"
        mensagem={`A senha atual de ${aluno.nome_completo} deixa de funcionar e as sessões abertas no app são encerradas. A nova senha provisória aparece uma única vez para você repassar.`}
        textoConfirmar="Gerar nova senha"
        tipo="warning"
        loading={processando}
      />

      <ModalCredenciaisAcesso
        aberto={!!credenciais}
        fechar={() => setCredenciais(null)}
        credenciais={credenciais}
        tipo={credenciais?.tipo}
      />
    </Surface>
  );
}

function ModalEditarCadastro({ aluno, alunoId, queryClient, onClose }) {
  const [salvando, setSalvando] = useState(false);
  const [form, setForm] = useState({
    nome_completo:      aluno?.nome_completo      ?? '',
    email:              aluno?.email              ?? '',
    telefone:           aluno?.telefone           ?? '',
    cpf:                aluno?.cpf                ?? '',
    data_nascimento:    aluno?.data_nascimento    ?? '',
    contato_emergencia: aluno?.contato_emergencia ?? '',
    cep:          aluno?.cep          ?? '',
    rua:          aluno?.rua          ?? '',
    numero:       aluno?.numero       ?? '',
    complemento:  aluno?.complemento  ?? '',
    bairro:       aluno?.bairro       ?? '',
    cidade:       aluno?.cidade       ?? '',
  });
  const set = (campo) => (e) => setForm(f => ({ ...f, [campo]: e.target.value }));
  const handleSalvar = async () => {
    if (!form.nome_completo.trim()) {
      showToast.error('Nome completo é obrigatório.');
      return;
    }
    setSalvando(true);
    try {
      await alunosService.atualizar(alunoId, {
        nome_completo:      form.nome_completo.trim(),
        email:              form.email.trim()              || null,
        telefone:           form.telefone.trim()           || null,
        cpf:                form.cpf.trim()                || null,
        data_nascimento:    form.data_nascimento           || null,
        contato_emergencia: form.contato_emergencia.trim() || null,
        cep:                form.cep.trim()                || null,
        rua:                form.rua.trim()                || null,
        numero:             form.numero.trim()             || null,
        complemento:        form.complemento.trim()        || null,
        bairro:             form.bairro.trim()             || null,
        cidade:             form.cidade.trim()             || null,
      });
      queryClient.invalidateQueries({ queryKey: ['aluno', alunoId] });
      // Nome, e-mail e telefone também aparecem na lista de Alunos (staleTime
      // de 5 min): antes ela só se atualizava porque a chamada com array
      // invalidava o cache inteiro (ILU-111).
      queryClient.invalidateQueries({ queryKey: ['alunos'] });
      showToast.success('Cadastro atualizado com sucesso!');
      onClose();
    } catch (err) {
      console.error('[PerfilAluno] Erro ao salvar cadastro:', err);
      // ILU-90: e-mail em uso / troca do e-mail de login recusada.
      showToast.error(err?.mensagemUsuario || 'Erro ao salvar. Tente novamente.');
    } finally {
      setSalvando(false);
    }
  };
  const buscarCep = async (cep) => {
    const cepLimpo = cep.replace(/\D/g, '');
    if (cepLimpo.length !== 8) return;
    try {
      const res = await fetch(`https://viacep.com.br/ws/${cepLimpo}/json/`);
      const data = await res.json();
      if (!data.erro) {
        setForm(f => ({
          ...f,
          rua:    data.logradouro || f.rua,
          bairro: data.bairro     || f.bairro,
          cidade: data.localidade || f.cidade,
        }));
      }
    } catch (err) {
      console.error('[PerfilAluno] buscarCep:', err);
    }
  };
  const labelClass = 'text-[10px] uppercase font-black text-muted-foreground tracking-widest block mb-1.5';
  const inputClass = 'w-full border border-border rounded-xl px-4 py-2.5 text-sm font-medium text-foreground bg-background focus:outline-none focus:ring-2 focus:ring-primary placeholder:text-muted-foreground';
  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/50 backdrop-blur-sm animate-in fade-in duration-200"
      onClick={(e) => { if (e.target === e.currentTarget) onClose(); }}
    >
      <div className="bg-background rounded-3xl shadow-2xl w-full max-w-2xl max-h-[90vh] flex flex-col animate-in zoom-in-95 duration-200">
        <div className="flex items-center justify-between px-8 py-6 border-b border-border shrink-0">
          <div>
            <h2 className="text-xl font-black text-foreground">Editar Cadastro</h2>
            <p className="text-muted-foreground text-sm font-medium mt-0.5">{aluno?.nome_completo}</p>
          </div>
          <button onClick={onClose}
            className="w-10 h-10 rounded-2xl flex items-center justify-center text-muted-foreground hover:bg-muted hover:text-foreground transition-colors">
            <X size={20} />
          </button>
        </div>
        <div className="overflow-y-auto flex-1 px-8 py-6 space-y-8">
          <div className="space-y-5">
            <h3 className="font-black text-foreground flex items-center gap-2 text-sm uppercase tracking-wider text-muted-foreground">
              <User size={16} /> Dados Pessoais
            </h3>
            <div className="grid grid-cols-1 gap-4">
              <div>
                <label className={labelClass}>Nome Completo *</label>
                <input className={inputClass} value={form.nome_completo} onChange={set('nome_completo')} placeholder="Nome completo do aluno" />
              </div>
            </div>
            <div className="grid grid-cols-2 gap-4">
              <div>
                <label className={labelClass}>Data de Nascimento</label>
                <input type="date" className={inputClass} value={form.data_nascimento} onChange={set('data_nascimento')} />
              </div>
              <div>
                <label className={labelClass}>CPF</label>
                <input className={inputClass} value={form.cpf} onChange={set('cpf')} placeholder="000.000.000-00" />
              </div>
            </div>
            <div>
              <label className={labelClass}>Contato de Emergência</label>
              <input className={inputClass} value={form.contato_emergencia} onChange={set('contato_emergencia')} placeholder="Nome — (51) 9 0000-0000" />
            </div>
          </div>
          <div className="space-y-5">
            <h3 className="font-black text-foreground flex items-center gap-2 text-sm uppercase tracking-wider text-muted-foreground">
              <Phone size={16} /> Contato
            </h3>
            <div className="grid grid-cols-2 gap-4">
              <div>
                <label className={labelClass}>E-mail</label>
                <input type="email" className={inputClass} value={form.email} onChange={set('email')} placeholder="email@exemplo.com" />
              </div>
              <div>
                <label className={labelClass}>Telefone / WhatsApp</label>
                <input className={inputClass} value={form.telefone} onChange={set('telefone')} placeholder="(51) 9 0000-0000" />
              </div>
            </div>
          </div>
          <div className="space-y-5">
            <h3 className="font-black text-foreground flex items-center gap-2 text-sm uppercase tracking-wider text-muted-foreground">
              <MapPin size={16} /> Endereço
            </h3>
            <div className="grid grid-cols-3 gap-4">
              <div>
                <label className={labelClass}>CEP</label>
                <input className={inputClass} value={form.cep} onChange={set('cep')}
                  onBlur={(e) => buscarCep(e.target.value)} placeholder="00000-000" maxLength={9} />
              </div>
              <div className="col-span-2">
                <label className={labelClass}>Logradouro</label>
                <input className={inputClass} value={form.rua} onChange={set('rua')} placeholder="Rua, Avenida..." />
              </div>
            </div>
            <div className="grid grid-cols-3 gap-4">
              <div>
                <label className={labelClass}>Número</label>
                <input className={inputClass} value={form.numero} onChange={set('numero')} placeholder="123" />
              </div>
              <div className="col-span-2">
                <label className={labelClass}>Complemento</label>
                <input className={inputClass} value={form.complemento} onChange={set('complemento')} placeholder="Apto, Bloco..." />
              </div>
            </div>
            <div className="grid grid-cols-2 gap-4">
              <div>
                <label className={labelClass}>Bairro</label>
                <input className={inputClass} value={form.bairro} onChange={set('bairro')} placeholder="Bairro" />
              </div>
              <div>
                <label className={labelClass}>Cidade</label>
                <input className={inputClass} value={form.cidade} onChange={set('cidade')} placeholder="Cidade" />
              </div>
            </div>
          </div>
        </div>
        <div className="flex items-center justify-end gap-3 px-8 py-5 border-t border-border shrink-0">
          <Button variant="ghost" size="md" onClick={onClose} disabled={salvando}>Cancelar</Button>
          <Button variant="brand" size="md" leftIcon={<Save size={16} />} onClick={handleSalvar} disabled={salvando}>
            {salvando ? 'Salvando...' : 'Salvar Alterações'}
          </Button>
        </div>
      </div>
    </div>
  );
}

// ─────────────────────────────────────────────────────────────
// Card Uso do Plano
// ─────────────────────────────────────────────────────────────
// ILU-127: mostra o plano principal do aluno (`planoAluno`, primeiro dos
// válidos) e os ciclos dele (`planos`). `planoAluno` undefined: carregando.
function CardUsoPlan({ planoAluno, planos, frequencia, pausas }) {
  if (planoAluno === undefined) {
    return <div className="bg-muted rounded-3xl min-h-[140px] border border-border animate-pulse" />;
  }
  if (!planoAluno) {
    return (
      <div className="bg-muted p-8 rounded-3xl relative overflow-hidden flex flex-col justify-center min-h-[140px] border border-border">
        <div className="relative z-10">
          <p className="text-muted-foreground text-xs font-bold uppercase tracking-wider mb-2">Uso do Plano</p>
          <h3 className="text-2xl font-black text-muted-foreground">Sem plano</h3>
          <p className="text-muted-foreground/60 text-xs font-medium mt-2">Nenhum plano ativo vinculado</p>
        </div>
      </div>
    );
  }
  const planoAtivo = derivarPlanoVigente(planos);
  if (!planoAtivo) {
    return (
      <div className="bg-warning/10 border border-warning/30 p-8 rounded-3xl relative overflow-hidden flex flex-col justify-center min-h-[140px]">
        <div className="relative z-10">
          <p className="text-foreground/80 text-xs font-bold uppercase tracking-wider mb-2">Uso do Plano</p>
          <h3 className="text-xl font-black text-foreground leading-tight">Histórico pendente</h3>
          <p className="text-foreground/80 text-xs font-medium mt-2">
            Acesse "Planos" e clique em Renovar para registrar o ciclo atual
          </p>
        </div>
      </div>
    );
  }
  const inicio = new Date(planoAtivo.data_inicio + 'T00:00:00');
  const fim    = new Date(planoAtivo.data_fim    + 'T23:59:59');
  const diffDays     = Math.ceil(Math.abs(fim - inicio) / (1000 * 60 * 60 * 24));
  // ILU-114: os dias devolvidos por uma pausa alongam o ciclo, mas não são aulas a mais.
  const totalSemanas = Math.ceil((diffDays - diasDevolvidosNoCiclo(pausas, planoAtivo.id)) / 7) || 1;
  let limiteSemanal = 0;
  let isLivre       = false;
  const regras = planoAtivo.planos?.regras_acesso;
  if (Array.isArray(regras)) {
    regras.forEach(r => {
      const l = parseInt(r.limite);
      if (l >= 99) isLivre = true;
      else limiteSemanal += l;
    });
  }
  const aulasUsadas = (frequencia ?? []).filter(f => {
    const d = new Date(f.data_checkin);
    return d >= inicio && d <= fim;
  }).length;
  let textoFrequencia, subtituloFrequencia, percentualUso;
  if (isLivre) {
    textoFrequencia     = `${aulasUsadas} aulas`;
    subtituloFrequencia = 'Acesso Livre / Ilimitado';
    percentualUso       = 100;
  } else {
    const totalAulas = limiteSemanal * totalSemanas;
    textoFrequencia     = `${aulasUsadas} de ${totalAulas}`;
    subtituloFrequencia = `Ciclo de ${totalSemanas} sem. • ${limiteSemanal}×/sem`;
    percentualUso       = totalAulas > 0 ? Math.min((aulasUsadas / totalAulas) * 100, 100) : 0;
  }
  const [num, ...rest] = textoFrequencia.split(' ');
  return (
    <div className="bg-primary p-8 rounded-3xl text-primary-foreground relative overflow-hidden flex flex-col justify-center min-h-[140px]">
      <div className="relative z-10">
        <p className="text-primary-foreground/70 text-xs font-bold uppercase tracking-wider">Uso do Plano</p>
        <h3 className="text-4xl font-black mt-1 flex items-baseline gap-2">
          {num}
          <span className="text-lg font-medium text-primary-foreground/60">{rest.join(' ')}</span>
        </h3>
        <p className="text-primary-foreground/60 text-xs font-medium mt-2">
          {planoAluno.pausado_desde ? `Pausado desde ${formatarDataBR(planoAluno.pausado_desde)}` : subtituloFrequencia}
        </p>
      </div>
      <div className="absolute bottom-0 left-0 w-full h-2 bg-black/10">
        <div className="h-full bg-white/40 transition-all duration-1000 ease-out" style={{ width: `${percentualUso}%` }} />
      </div>
    </div>
  );
}

// ─────────────────────────────────────────────────────────────
// Heatmap Frequência
// ─────────────────────────────────────────────────────────────
function HeatmapFrequencia({ frequencia, planoAtivo, pausado }) {
  // ILU-66: ancorado em hojeBrasilia() ao meio-dia (em vez de `new Date()`
  // "agora", que perto da meia-noite em Brasília já pode ser o dia
  // seguinte em UTC) para que a célula "hoje" não fique errada à noite.
  const hoje      = new Date(`${hojeBrasilia()}T12:00:00`);
  const SEMANAS   = 12;
  const totalDias = SEMANAS * 7;
  const ancor = new Date(hoje);
  ancor.setDate(hoje.getDate() - totalDias + 1);
  ancor.setDate(ancor.getDate() - ancor.getDay());
  const datasComPresenca = new Set(
    (frequencia ?? []).map(f => new Date(f.data_checkin).toISOString().split('T')[0])
  );
  const cells = Array.from({ length: SEMANAS * 7 }, (_, i) => {
    const d   = new Date(ancor);
    d.setDate(ancor.getDate() + i);
    const iso = d.toISOString().split('T')[0];
    return {
      iso,
      hasPresence: datasComPresenca.has(iso),
      isToday:     iso === hojeBrasilia(),
      isFuture:    d > hoje,
    };
  });
  const mesesLabel = Array.from({ length: SEMANAS }, (_, s) => {
    const d = new Date(ancor);
    d.setDate(ancor.getDate() + s * 7);
    return s === 0 || d.getDate() <= 7
      ? d.toLocaleString('pt-BR', { month: 'short' })
      : '';
  });
  let badgeTone  = 'neutral';
  let badgeLabel = 'Sem dados de plano';
  let BadgeIcon  = Minus;
  if (pausado) {
    badgeLabel = 'Plano pausado';
  } else if (planoAtivo?.data_inicio && planoAtivo?.data_fim) {
    const pInicio = new Date(planoAtivo.data_inicio + 'T00:00:00');
    const pFim    = new Date(planoAtivo.data_fim    + 'T23:59:59');
    const regras  = planoAtivo.planos?.regras_acesso;
    let limiteSemanal = 0;
    let isLivre       = false;
    if (Array.isArray(regras)) {
      regras.forEach(r => {
        const l = parseInt(r.limite);
        if (l >= 99) isLivre = true;
        else limiteSemanal += l;
      });
    }
    if (isLivre) {
      badgeTone  = 'success';
      badgeLabel = 'Acesso Livre';
      BadgeIcon  = TrendingUp;
    } else if (limiteSemanal > 0) {
      const quatroSemanas = new Date(hoje);
      quatroSemanas.setDate(hoje.getDate() - 28);
      const aulasRecentes = (frequencia ?? []).filter(f => {
        const d = new Date(f.data_checkin);
        return d >= quatroSemanas && d <= hoje && d >= pInicio && d <= pFim;
      }).length;
      const meta = limiteSemanal * 4;
      const taxa = meta > 0 ? aulasRecentes / meta : 0;
      if (taxa >= 0.85)      { badgeTone = 'success'; badgeLabel = 'Em dia';          BadgeIcon = TrendingUp;   }
      else if (taxa >= 0.5)  { badgeTone = 'warning'; badgeLabel = 'Atenção';         BadgeIcon = Minus;        }
      else                   { badgeTone = 'danger';  badgeLabel = 'Abaixo da meta';  BadgeIcon = TrendingDown; }
    }
  }
  const toneClass = {
    success: 'bg-emerald-100 text-emerald-700 dark:bg-emerald-900/30 dark:text-emerald-400',
    warning: 'bg-amber-100 text-amber-700 dark:bg-amber-900/30 dark:text-amber-400',
    danger:  'bg-rose-100 text-rose-700 dark:bg-rose-900/30 dark:text-rose-400',
    neutral: 'bg-muted text-muted-foreground',
  };
  const diasLabel = ['D','S','T','Q','Q','S','S'];
  return (
    <div className="space-y-3">
      <div className="flex items-center justify-between">
        <p className="text-[10px] uppercase font-black text-muted-foreground tracking-widest">
          Últimas {SEMANAS} semanas
        </p>
        <span className={`inline-flex items-center gap-1.5 px-3 py-1 rounded-full text-xs font-bold ${toneClass[badgeTone]}`}>
          <BadgeIcon size={12} />
          {badgeLabel}
        </span>
      </div>
      <div className="overflow-x-auto">
        <div
          style={{ display: 'grid', gridTemplateColumns: `20px repeat(${SEMANAS}, 1fr)`, gap: '3px', minWidth: 340 }}
        >
          <div className="flex flex-col gap-[3px]">
            <div style={{ height: 14 }} />
            {diasLabel.map((d, i) => (
              <div key={i} style={{ height: 14 }}
                className="text-[9px] font-bold text-muted-foreground flex items-center justify-end pr-1">
                {i % 2 === 1 ? d : ''}
              </div>
            ))}
          </div>
          {Array.from({ length: SEMANAS }, (_, s) => (
            <div key={s} className="flex flex-col gap-[3px]">
              <div style={{ height: 14 }} className="text-[9px] font-bold text-muted-foreground truncate">
                {mesesLabel[s]}
              </div>
              {Array.from({ length: 7 }, (_, dow) => {
                const cell = cells[s * 7 + dow];
                if (!cell) return <div key={dow} style={{ height: 14, borderRadius: 3 }} />;
                return (
                  <div key={dow} title={cell.iso} style={{ height: 14, borderRadius: 3 }}
                    className={`transition-colors ${
                      cell.isFuture
                        ? 'bg-muted/30'
                        : cell.hasPresence
                          ? 'bg-primary opacity-90'
                          : 'bg-muted'
                    } ${cell.isToday ? 'ring-2 ring-primary ring-offset-1 ring-offset-background' : ''}`}
                  />
                );
              })}
            </div>
          ))}
        </div>
      </div>
      <div className="flex items-center gap-4 text-[10px] text-muted-foreground font-medium">
        <div className="flex items-center gap-1.5">
          <div className="w-3 h-3 rounded-sm bg-muted" /> Sem aula
        </div>
        <div className="flex items-center gap-1.5">
          <div className="w-3 h-3 rounded-sm bg-primary opacity-90" /> Presente
        </div>
      </div>
    </div>
  );
}

// ─────────────────────────────────────────────────────────────
// Aba Anamnese
// ─────────────────────────────────────────────────────────────
function AbaAnamnese({ aluno, alunoId, queryClient, observacoesMedicas, setObservacoesMedicas, salvandoMedico, setSalvandoMedico }) {
  const [editandoLink, setEditandoLink] = useState(false);
  const [novoLink, setNovoLink]         = useState(aluno?.link_anamnese ?? '');
  const [salvandoLink, setSalvandoLink] = useState(false);
  React.useEffect(() => {
    setNovoLink(aluno?.link_anamnese ?? '');
  }, [aluno?.link_anamnese]);
  const handleSalvarLink = async () => {
    if (salvandoLink) return;
    setSalvandoLink(true);
    try {
      await alunosService.atualizar(alunoId, { link_anamnese: novoLink.trim() || null });
      queryClient.invalidateQueries({ queryKey: ['aluno', alunoId] });
      showToast.success('Link da anamnese atualizado!');
      setEditandoLink(false);
    } catch (err) {
      console.error('[PerfilAluno] Erro ao salvar link_anamnese:', err);
      showToast.error('Erro ao salvar o link. Tente novamente.');
    } finally {
      setSalvandoLink(false);
    }
  };
  const handleSalvarObservacoesMedicas = async () => {
    if (salvandoMedico) return;
    setSalvandoMedico(true);
    try {
      await alunosService.atualizar(alunoId, { observacoes_medicas: observacoesMedicas });
      showToast.success('Resumo médico salvo com sucesso!');
    } catch (err) {
      console.error('[PerfilAluno] Erro ao salvar observações médicas:', err);
      showToast.error('Erro ao salvar. Tente novamente.');
    } finally {
      setSalvandoMedico(false);
    }
  };
  const linkValido = novoLink.trim() && /^https?:\/\/.+/.test(novoLink.trim());
  return (
    <div className="max-w-2xl space-y-6 animate-in slide-in-from-bottom-4">
      <Surface variant="card" padding="lg" className="bg-primary-soft border-primary/20 space-y-5">
        <div className="flex items-start justify-between gap-4">
          <div>
            <h3 className="font-black text-primary-text mb-1">Ficha Médica Externa (Forms)</h3>
            <p className="text-primary-text text-sm leading-relaxed">
              Link para o formulário de anamnese preenchido pelo aluno.
            </p>
          </div>
          <button onClick={() => setEditandoLink(v => !v)}
            className="shrink-0 flex items-center gap-1.5 px-3 py-1.5 rounded-xl text-xs font-bold text-primary-text border border-primary/30 hover:bg-primary/10 transition-colors">
            <Link2 size={13} />
            {editandoLink ? 'Cancelar' : (aluno?.link_anamnese ? 'Editar link' : 'Vincular link')}
          </button>
        </div>
        {editandoLink && (
          <div className="space-y-3 animate-in slide-in-from-top-2">
            <input type="url" placeholder="https://forms.google.com/..."
              value={novoLink} onChange={e => setNovoLink(e.target.value)}
              className="w-full border border-border rounded-xl px-4 py-2.5 text-sm font-medium text-foreground bg-background focus:outline-none focus:ring-2 focus:ring-primary placeholder:text-muted-foreground" />
            {novoLink && !linkValido && (
              <p className="text-xs font-medium text-destructive flex items-center gap-1">
                <AlertTriangle size={12} /> URL inválida — deve começar com https://
              </p>
            )}
            {linkValido && (
              <div className="flex items-center gap-2 p-3 bg-muted rounded-xl text-xs font-medium text-muted-foreground border border-border">
                <ExternalLink size={12} className="shrink-0 text-primary-text" />
                <span className="truncate">{novoLink.trim()}</span>
              </div>
            )}
            <div className="flex gap-3">
              <Button variant="brand" size="sm" leftIcon={<Save size={14} />}
                onClick={handleSalvarLink} disabled={salvandoLink || (!!novoLink && !linkValido)}>
                {salvandoLink ? 'Salvando...' : 'Salvar link'}
              </Button>
              {aluno?.link_anamnese && (
                <button onClick={() => setNovoLink('')}
                  className="text-xs font-bold text-destructive hover:underline">
                  Remover link
                </button>
              )}
            </div>
          </div>
        )}
        {!editandoLink && (
          aluno?.link_anamnese ? (
            <div className="flex flex-col gap-3">
              <div className="flex items-center gap-2 p-3 bg-muted/60 rounded-xl text-xs font-medium text-muted-foreground border border-border">
                <Link2 size={12} className="shrink-0 text-primary-text" />
                <span className="truncate flex-1">{aluno.link_anamnese}</span>
                <a href={aluno.link_anamnese} target="_blank" rel="noreferrer"
                  className="shrink-0 text-primary-text hover:underline flex items-center gap-1">
                  <ExternalLink size={12} /> Abrir
                </a>
              </div>
            </div>
          ) : (
            <p className="text-sm font-medium text-muted-foreground italic">
              Nenhum formulário vinculado ainda.
            </p>
          )
        )}
      </Surface>
      <Surface variant="card" padding="xl" className="space-y-4">
        <h3 className="font-black text-foreground flex items-center gap-2">
          <Activity size={20} className="text-destructive" />
          Observações Médicas Rápidas
        </h3>
        <Input as="textarea" rows={6}
          placeholder="Lesões, restrições, alergias, medicamentos em uso..."
          value={observacoesMedicas}
          onChange={(e) => setObservacoesMedicas(e.target.value)} />
        <Button variant="brand" size="sm" leftIcon={<Save size={14} />}
          onClick={handleSalvarObservacoesMedicas} disabled={salvandoMedico}>
          {salvandoMedico ? 'Salvando...' : 'Salvar Observações'}
        </Button>
      </Surface>
    </div>
  );
}

// ─────────────────────────────────────────────────────────────
// Aba Modalidades
// ─────────────────────────────────────────────────────────────
function AbaModalidades({ alunoId, queryClient, planosAluno }) {
  const [modalidades, setModalidades] = useState([]);
  const [contagem, setContagem] = useState({});
  const [planoPorModalidade, setPlanoPorModalidade] = useState({});
  const [salvando, setSalvando] = useState(false);

  const hoje = hojeBrasilia();
  const carregouPlanos = planosAluno !== undefined;
  const validos = React.useMemo(() => planosValidos(planosAluno, hoje), [planosAluno, hoje]);
  const planosTodos = planosAluno || [];
  const varios = validos.length > 1;
  const semPlano = carregouPlanos && validos.length === 0;

  const { data: ligadas, isError: erroLigadas } = useQuery({
    queryKey: ['aluno-modalidades', alunoId],
    queryFn: () => alunosService.listarModalidadesLigadas(alunoId),
    enabled: !!alunoId,
  });
  // Sem carregar as ligações e os planos, salvar mandaria [] e apagaria tudo.
  const carregando = ligadas === undefined || !carregouPlanos;

  React.useEffect(() => {
    supabase.from('modalidades').select('id, nome, area').order('area').order('nome')
      .then(({ data }) => setModalidades(data || []));
  }, []);

  React.useEffect(() => {
    if (!ligadas) return;
    const c = {};
    const p = {};
    ligadas.forEach((l) => {
      c[l.modalidade_id] = l.vezes;
      p[l.modalidade_id] = l.plano_aluno_id;
    });
    setContagem(c);
    setPlanoPorModalidade(p);
  }, [ligadas]);

  const areaPorModalidade = React.useMemo(
    () => Object.fromEntries(modalidades.map((m) => [m.id, m.area])),
    [modalidades]
  );

  // Plano efetivo de cada modalidade ativa: a escolha, se ainda válida; com um
  // plano válido só, esse; senão, nenhum (a gestão precisa escolher).
  const planoEfetivo = (modId) => planoSugerido(validos, planoPorModalidade[modId]);
  const efetivoPorModalidade = React.useMemo(() => {
    const m = {};
    Object.keys(contagem).forEach((id) => {
      m[id] = planoSugerido(validos, planoPorModalidade[id]);
    });
    return m;
  }, [contagem, planoPorModalidade, validos]);

  const uso = React.useMemo(
    () => usoPorPlanoEArea(contagem, efetivoPorModalidade, areaPorModalidade),
    [contagem, efetivoPorModalidade, areaPorModalidade]
  );
  const usoDaArea = (planoId, area) => uso.get(planoId)?.get(area) || 0;
  const regraDoPlano = (plano, area) =>
    (plano.planos?.regras_acesso || []).find((r) => r.modalidade === area);

  const areaTemRegra = (area) => validos.some((p) => regraDoPlano(p, area));
  const podeAdicionar = (area) => {
    if (!varios) {
      const plano = validos[0];
      const regra = plano && regraDoPlano(plano, area);
      if (!regra) return false;
      return regra.limite === 999 || usoDaArea(plano.id, area) < regra.limite;
    }
    return areaTemRegra(area);
  };

  const addModalidade = (modId) => {
    setContagem((prev) => ({ ...prev, [modId]: (prev[modId] || 0) + 1 }));
    setPlanoPorModalidade((prev) => (prev[modId] ? prev : { ...prev, [modId]: planoSugerido(validos, null) }));
  };
  const removeModalidade = (modId) =>
    setContagem((prev) => ({ ...prev, [modId]: Math.max(0, (prev[modId] || 0) - 1) }));
  const escolherPlano = (modId, planoId) =>
    setPlanoPorModalidade((prev) => ({ ...prev, [modId]: planoId || null }));

  const modalidadesAgrupadas = modalidades.reduce((acc, mod) => {
    const area = mod.area || 'Outros';
    if (!acc[area]) acc[area] = [];
    acc[area].push(mod);
    return acc;
  }, {});

  const handleSalvar = async () => {
    const erro = validarModalidades({
      contagem,
      planoPorModalidade: efetivoPorModalidade,
      planos: validos,
      areaPorModalidade,
    });
    if (erro) {
      showToast.error(erro);
      return;
    }
    setSalvando(true);
    try {
      await alunosService.salvarModalidades(
        alunoId,
        montarItensModalidades(contagem, efetivoPorModalidade)
      );
      queryClient.invalidateQueries({ queryKey: ['aluno', alunoId] });
      queryClient.invalidateQueries({ queryKey: ['aluno-modalidades', alunoId] });
      showToast.success('Modalidades atualizadas com sucesso!');
    } catch (err) {
      console.error('[PerfilAluno] Erro ao salvar modalidades:', err);
      showToast.error(err?.message || 'Erro ao salvar. Tente novamente.');
    } finally {
      setSalvando(false);
    }
  };

  // Plano antigo (encerrado e já fora da validade) ao qual a modalidade ainda está ligada.
  const planoAntigoDe = (modId) => {
    const atual = planoPorModalidade[modId];
    if (!atual || validos.some((p) => p.id === atual)) return null;
    return planosTodos.find((p) => p.id === atual) || null;
  };

  if (erroLigadas) {
    return (
      <div className="flex items-start gap-3 p-4 rounded-2xl bg-destructive-soft border border-destructive/30 text-foreground max-w-3xl">
        <AlertTriangle size={18} className="mt-0.5 shrink-0 text-destructive-soft-foreground" />
        <p className="font-bold text-sm">Não foi possível carregar as modalidades do aluno. Recarregue a página e tente de novo.</p>
      </div>
    );
  }

  return (
    <div className="space-y-6 animate-in slide-in-from-bottom-4 max-w-3xl">
      {semPlano && (
        <div className="flex items-start gap-3 p-4 rounded-2xl bg-warning-soft border border-warning/30 text-foreground">
          <AlertTriangle size={18} className="mt-0.5 shrink-0 text-warning-soft-foreground" />
          <div>
            <p className="font-bold text-sm">Cadastre um plano antes de escolher as modalidades.</p>
            <p className="text-xs font-medium mt-0.5 text-foreground/80">
              As modalidades salvas aqui são usadas para controle de turma e repasses.
            </p>
          </div>
        </div>
      )}

      {validos.map((plano) => {
        const regras = plano.planos?.regras_acesso || [];
        if (regras.length === 0) return null;
        return (
          <Surface key={plano.id} variant="card" padding="md" className="bg-info-soft border-info/20">
            <div className="flex items-center gap-2 mb-3">
              <Info size={18} className="text-info-soft-foreground" />
              <h4 className="font-black text-info-soft-foreground text-sm">
                Regras do Plano: {rotuloPlanoAluno(plano, validos)}
              </h4>
            </div>
            <div className="flex flex-wrap gap-2">
              {regras.map((r, i) => {
                const usoAtual   = usoDaArea(plano.id, r.modalidade);
                const limiteText = r.limite === 999 ? 'Ilimitado' : `${r.limite}x`;
                const isFull     = r.limite !== 999 && usoAtual >= r.limite;
                return (
                  <span key={i} className={`border px-3 py-1.5 rounded-xl font-bold text-xs transition-colors
                    ${isFull
                      ? 'bg-info text-info-soft-foreground border-info'
                      : 'bg-background text-info border-info/30'}`}>
                    {limiteText} em {r.modalidade}
                    {isFull && <CheckCircle size={12} className="inline ml-1" />}
                  </span>
                );
              })}
            </div>
          </Surface>
        );
      })}

      <div className="space-y-4">
        {Object.entries(modalidadesAgrupadas).map(([areaNome, modsArea]) => {
          const isAreaBloqueada = !areaTemRegra(areaNome);
          const regraUnica = !varios && validos[0] ? regraDoPlano(validos[0], areaNome) : null;
          return (
            <Surface
              key={areaNome}
              variant="card"
              padding="md"
              className={isAreaBloqueada ? 'opacity-50' : ''}
            >
              <div className="flex items-center justify-between mb-4">
                <h4 className="font-black text-foreground text-sm uppercase tracking-widest flex items-center gap-2">
                  <BookOpen size={14} className="text-primary-text" />
                  {areaNome}
                  {isAreaBloqueada && <Lock size={13} className="text-muted-foreground" />}
                </h4>
                {regraUnica && regraUnica.limite !== 999 && (
                  <span className="text-xs font-bold text-info-soft-foreground bg-info-soft px-2 py-1 rounded-lg">
                    {usoDaArea(validos[0].id, areaNome)} / {regraUnica.limite} usados
                  </span>
                )}
              </div>
              <div className="grid grid-cols-1 md:grid-cols-2 gap-3">
                {modsArea.map(mod => {
                  const count    = contagem[mod.id] || 0;
                  const isAtivo  = count > 0;
                  const allowAdd = podeAdicionar(areaNome);
                  const antigo   = isAtivo ? planoAntigoDe(mod.id) : null;
                  return (
                    <div key={mod.id} className={`p-3 rounded-xl border transition-all
                      ${isAreaBloqueada && !isAtivo
                        ? 'bg-muted border-border'
                        : isAtivo
                          ? 'bg-primary-soft border-primary/20'
                          : 'bg-background border-border hover:border-primary/30'}`}>
                      <div className="flex items-center justify-between">
                        <span className={`text-sm font-bold ${isAtivo ? 'text-primary-text' : 'text-muted-foreground'}`}>
                          {mod.nome}
                        </span>
                        <div className="flex items-center gap-2">
                          <button
                            type="button"
                            onClick={() => removeModalidade(mod.id)}
                            disabled={!isAtivo || carregando}
                            className="w-7 h-7 flex items-center justify-center rounded-lg bg-background shadow-sm text-muted-foreground font-black hover:bg-destructive-soft hover:text-destructive-soft-foreground disabled:opacity-30 disabled:shadow-none transition-colors"
                          >
                            −
                          </button>
                          <span className={`font-black w-5 text-center text-sm ${isAtivo ? 'text-primary-text' : 'text-muted-foreground/40'}`}>
                            {count}x
                          </span>
                          <button
                            type="button"
                            onClick={() => addModalidade(mod.id)}
                            disabled={!allowAdd || semPlano || carregando}
                            className="w-7 h-7 flex items-center justify-center rounded-lg bg-background shadow-sm font-black transition-colors text-info-soft-foreground hover:bg-info-soft disabled:opacity-30 disabled:shadow-none disabled:cursor-not-allowed"
                          >
                            +
                          </button>
                        </div>
                      </div>
                      {isAtivo && varios && (
                        <div className="mt-2">
                          <label className="block text-[11px] font-bold text-muted-foreground mb-1" htmlFor={`plano-${mod.id}`}>
                            Plano
                          </label>
                          <select
                            id={`plano-${mod.id}`}
                            value={planoEfetivo(mod.id) || ''}
                            onChange={(e) => escolherPlano(mod.id, e.target.value)}
                            className="w-full rounded-lg border border-border bg-background px-2 py-1.5 text-xs font-bold text-foreground"
                          >
                            {!planoEfetivo(mod.id) && <option value="">Escolha o plano…</option>}
                            {validos.map((p) => (
                              <option key={p.id} value={p.id}>{rotuloPlanoAluno(p, validos)}</option>
                            ))}
                          </select>
                          {antigo && (
                            <p className="text-[11px] text-muted-foreground mt-1">
                              Ligada ao plano {rotuloPlanoAluno(antigo, planosTodos)} (encerrado)
                            </p>
                          )}
                        </div>
                      )}
                      {isAtivo && !varios && antigo && (
                        <p className="text-[11px] text-muted-foreground mt-1">
                          Estava ligada ao plano {rotuloPlanoAluno(antigo, planosTodos)} (encerrado)
                        </p>
                      )}
                    </div>
                  );
                })}
              </div>
            </Surface>
          );
        })}
      </div>

      {!semPlano && (
        <div className="flex justify-end pt-2">
          <Button variant="brand" size="lg" leftIcon={<Save size={16} />}
            onClick={handleSalvar} disabled={salvando || carregando || erroLigadas}>
            {salvando ? 'Salvando...' : 'Salvar Modalidades'}
          </Button>
        </div>
      )}
    </div>
  );
}

// ─────────────────────────────────────────────────────────────
// Aba Agenda Fixa
// ─────────────────────────────────────────────────────────────
const DIAS_ABREV = {
  'Domingo': 'Dom', 'Segunda-feira': 'Seg', 'Terça-feira': 'Ter',
  'Quarta-feira': 'Qua', 'Quinta-feira': 'Qui', 'Sexta-feira': 'Sex', 'Sábado': 'Sáb',
};
 
 
function AbaAgendaFixa({ alunoId }) {
  const [aulasGrade, setAulasGrade]           = useState([]);
  const [matriculasAluno, setMatriculasAluno] = useState([]);
  const [loading, setLoading]                 = useState(true);
  // BP-01 – substituição de window.confirm
  const [confirmModal, setConfirmModal]       = useState(null);
  // Modalidade cujo modal de turmas está aberto (id) | null
  const [modalidadeAberta, setModalidadeAberta] = useState(null);
  // Filtro de dia da semana dentro do modal ('todos' | nome do dia)
  const [diaFiltro, setDiaFiltro]              = useState('todos');
  // Modalidades ligadas aos planos do aluno (mesma chave da aba Modalidades).
  const { data: ligadas, isLoading: carregandoLigadas } = useQuery({
    queryKey: ['aluno-modalidades', alunoId],
    queryFn: () => alunosService.listarModalidadesLigadas(alunoId),
    enabled: !!alunoId,
  });
 
  const carregarAgendaFixa = React.useCallback(async () => {
    setLoading(true);
    try {
      const { data: aulas } = await supabase
        .from('agenda')
        .select('*, modalidades(id, nome)')
        .eq('eh_recorrente', true);
      // Padroniza o dia_semana (o banco tem valores inconsistentes, ex:
      // "Qui" e "Quinta-feira" para o mesmo dia) antes de agrupar/ordenar
      const aulasNormalizadas = (aulas || []).map(a => ({
        ...a,
        dia_semana: normalizarDiaSemana(a.dia_semana),
      }));
      setAulasGrade(
        aulasNormalizadas.sort((a, b) => {
          if (ordemDiaSemana(a.dia_semana) !== ordemDiaSemana(b.dia_semana))
            return ordemDiaSemana(a.dia_semana) - ordemDiaSemana(b.dia_semana);
          return a.horario.localeCompare(b.horario);
        })
      );
      const { data: matriculas } = await supabase
        .from('agenda_fixa')
        .select('aula_id')
        .eq('aluno_id', alunoId);
      setMatriculasAluno(matriculas?.map(m => m.aula_id) || []);
    } catch {
      showToast.error('Erro ao carregar grade fixa.');
    } finally {
      setLoading(false);
    }
  }, [alunoId]);

  React.useEffect(() => {
    carregarAgendaFixa();
  }, [carregarAgendaFixa]);
 
  // Conta quantas vezes uma modalidade (id) aparece nas modalidades ligadas do aluno
  const getCountModEspecifica = (modId) =>
    (ligadas || []).find(l => l.modalidade_id === modId)?.vezes ?? 0;
 
  const countUsoModNaGrade = (modId) =>
    matriculasAluno.filter(aulaId =>
      aulasGrade.find(a => a.id === aulaId)?.modalidades?.id === modId
    ).length;
 
  async function executarMatricula(aula) {
    try {
      const { error } = await supabase.from('agenda_fixa')
        .insert({ aluno_id: alunoId, aula_id: aula.id });
      if (error) throw error;
      showToast.success('Aluno matriculado na turma!');
      carregarAgendaFixa();
    } catch (err) {
      console.error('[PerfilAluno] executarMatricula:', err);
      showToast.error('Erro ao matricular na turma.');
    }
  }

  async function executarRemocao(aula) {
    try {
      const { error } = await supabase.from('agenda_fixa')
        .delete().match({ aluno_id: alunoId, aula_id: aula.id });
      if (error) throw error;
      showToast.success('Aluno removido da turma.');
      carregarAgendaFixa();
    } catch (err) {
      console.error('[PerfilAluno] executarRemocao:', err);
      showToast.error('Erro ao remover da turma.');
    }
  }
 
  function toggleMatriculaFixa(aula) {
    const isMatriculado = matriculasAluno.includes(aula.id);
    if (!isMatriculado) {
      const limiteSelecionado = getCountModEspecifica(aula.modalidades?.id);
      const usado             = countUsoModNaGrade(aula.modalidades?.id);
      if (limiteSelecionado > 0 && usado >= limiteSelecionado) {
        setConfirmModal({
          mensagem: `ATENÇÃO: Apenas ${limiteSelecionado}x de "${aula.modalidades?.nome}" definido no perfil.\n\nDeseja abrir uma exceção e matricular na ${usado + 1}ª turma?`,
          onConfirmar: () => executarMatricula(aula),
        });
        return;
      }
      executarMatricula(aula);
    } else {
      setConfirmModal({
        mensagem: `Deseja remover o aluno da turma de ${aula.dia_semana} às ${aula.horario}?`,
        onConfirmar: () => executarRemocao(aula),
      });
    }
  }
 
  if (loading || carregandoLigadas) {
    return (
      <div className="flex justify-center p-16">
        <RefreshCw className="animate-spin text-muted-foreground" size={32} />
      </div>
    );
  }
 
  // Agrupa as aulas disponíveis por modalidade (somente as ligadas aos planos do aluno)
  // Se o aluno não tiver modalidades definidas, exibe todas as aulas
  const modIdsDoAluno = [...new Set((ligadas || []).map(l => l.modalidade_id))];
  const aulasDoAluno = modIdsDoAluno.length > 0
    ? aulasGrade.filter(a => modIdsDoAluno.includes(a.modalidades?.id))
    : aulasGrade;
 
  // Agrupa por modalidade
  const aulasAgrupadasPorMod = aulasDoAluno.reduce((acc, aula) => {
    const modId   = aula.modalidades?.id   || 'sem-mod';
    const modNome = aula.modalidades?.nome || 'Sem Modalidade';
    if (!acc[modId]) acc[modId] = { nome: modNome, aulas: [] };
    acc[modId].aulas.push(aula);
    return acc;
  }, {});
 
  const semModalidades = modIdsDoAluno.length === 0;
 
  // Dados da modalidade cujo modal está aberto
  const grupoAberto = modalidadeAberta ? aulasAgrupadasPorMod[modalidadeAberta] : null;
  const diasDisponiveisNoGrupo = grupoAberto
    ? [...new Set(grupoAberto.aulas.map(a => a.dia_semana))]
        .sort((a, b) => ordemDiaSemana(a) - ordemDiaSemana(b))
    : [];
  const turmasFiltradas = grupoAberto
    ? (diaFiltro === 'todos'
        ? grupoAberto.aulas
        : grupoAberto.aulas.filter(a => a.dia_semana === diaFiltro))
    : [];
 
  function abrirModalidade(modId) {
    setDiaFiltro('todos');
    setModalidadeAberta(modId);
  }
 
  return (
    <>
      <div className="space-y-6 animate-in slide-in-from-bottom-4">
        <div className="flex items-start gap-3 p-4 rounded-2xl bg-primary-soft border border-primary/20">
          <CalendarDays size={18} className="mt-0.5 shrink-0 text-primary-text" />
          <div>
            <p className="font-bold text-sm text-foreground">Turmas Fixas</p>
            <p className="text-xs font-medium mt-0.5 text-muted-foreground">
              Matricule o aluno nas turmas regulares.
              {semModalidades
                ? ' As modalidades do aluno ainda não foram definidas — todas as turmas estão visíveis.'
                : ' Exibindo apenas as turmas das modalidades selecionadas no perfil.'}
            </p>
          </div>
        </div>
 
        {Object.keys(aulasAgrupadasPorMod).length === 0 ? (
          <Surface variant="card" padding="xl" className="text-center">
            <CalendarDays size={32} className="text-muted-foreground/30 mx-auto mb-3" />
            <p className="text-muted-foreground font-medium">
              Nenhuma turma disponível para as modalidades selecionadas.
            </p>
            <p className="text-xs text-muted-foreground mt-1">
              Verifique a aba <strong>Modalidades</strong> e a grade de aulas.
            </p>
          </Surface>
        ) : (
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-3">
            {Object.entries(aulasAgrupadasPorMod).map(([modId, { nome: modNome, aulas: turmas }]) => {
              const limite = getCountModEspecifica(modId === 'sem-mod' ? null : modId);
              const usado  = countUsoModNaGrade(modId === 'sem-mod' ? null : modId);
              const isFull = limite > 0 && usado >= limite;
              const matriculadoNestaMod = turmas.filter(a => matriculasAluno.includes(a.id)).length;
              return (
                <button
                  key={modId}
                  type="button"
                  onClick={() => abrirModalidade(modId)}
                  className="text-left bg-card border border-border rounded-3xl overflow-hidden shadow-sm hover:border-primary/40 hover:shadow-md transition-all p-4 flex flex-col gap-3"
                >
                  <div className="flex items-start justify-between gap-2">
                    <h3 className="font-black text-foreground text-base leading-tight">{modNome}</h3>
                    {limite > 0 && (
                      <span className={`shrink-0 px-2.5 py-1 rounded-lg font-black text-[10px] uppercase tracking-wider
                        ${isFull ? 'bg-warning-soft text-foreground' : 'bg-success-soft text-success-soft-foreground'}`}>
                        {usado}/{limite}
                      </span>
                    )}
                  </div>
                  <div className="flex items-center justify-between text-xs font-medium text-muted-foreground">
                    <span>{turmas.length} turma{turmas.length !== 1 ? 's' : ''} disponíve{turmas.length !== 1 ? 'is' : 'l'}</span>
                    {matriculadoNestaMod > 0 && (
                      <span className="inline-flex items-center gap-1 text-success font-bold">
                        <CheckCircle size={12} /> {matriculadoNestaMod} ativa{matriculadoNestaMod !== 1 ? 's' : ''}
                      </span>
                    )}
                  </div>
                  <span className="mt-1 inline-flex items-center justify-center gap-1.5 py-2 rounded-xl bg-muted text-muted-foreground font-black text-xs uppercase tracking-wide group-hover:bg-primary-soft">
                    Ver turmas
                  </span>
                </button>
              );
            })}
          </div>
        )}
      </div>
 
      {/* Modal com as turmas da modalidade selecionada */}
      <Modal
        aberto={!!modalidadeAberta}
        fechar={() => setModalidadeAberta(null)}
        title={grupoAberto?.nome}
        description="Selecione o dia da semana e marque as turmas."
        size="lg"
      >
        {grupoAberto && (
          <div className="space-y-4">
            {/* Chips de filtro por dia */}
            <div className="flex flex-wrap gap-2">
              <button
                type="button"
                onClick={() => setDiaFiltro('todos')}
                className={`px-3 py-1.5 rounded-xl text-xs font-black uppercase tracking-wide transition-colors
                  ${diaFiltro === 'todos'
                    ? 'bg-primary text-primary-foreground'
                    : 'bg-muted text-muted-foreground hover:bg-muted/70'}`}
              >
                Todos
              </button>
              {diasDisponiveisNoGrupo.map(dia => (
                <button
                  key={dia}
                  type="button"
                  onClick={() => setDiaFiltro(dia)}
                  className={`px-3 py-1.5 rounded-xl text-xs font-black uppercase tracking-wide transition-colors
                    ${diaFiltro === dia
                      ? 'bg-primary text-primary-foreground'
                      : 'bg-muted text-muted-foreground hover:bg-muted/70'}`}
                >
                  {DIAS_ABREV[dia] || dia}
                </button>
              ))}
            </div>
 
            {/* Lista de turmas filtradas */}
            <div className="grid grid-cols-1 md:grid-cols-2 gap-3">
              {turmasFiltradas.map(aula => {
                const isMatriculado = matriculasAluno.includes(aula.id);
                return (
                  <div key={aula.id} className={`p-4 rounded-2xl border-2 flex justify-between items-center transition-all
                    ${isMatriculado
                      ? 'border-success/30 bg-success-soft/30'
                      : 'border-border bg-background hover:border-primary/30'}`}>
                    <div>
                      <p className="font-black text-foreground">{aula.dia_semana}</p>
                      <p className="text-sm font-medium text-muted-foreground">
                        {aula.horario.slice(0, 5)} — {aula.atividade}
                      </p>
                    </div>
                    <button
                      onClick={() => toggleMatriculaFixa(aula)}
                      className={`w-10 h-10 shrink-0 rounded-xl flex items-center justify-center transition-colors
                        ${isMatriculado
                          ? 'bg-destructive-soft text-destructive-soft-foreground hover:bg-destructive hover:text-destructive-foreground'
                          : 'bg-muted text-muted-foreground hover:bg-success hover:text-success-foreground'}`}
                      title={isMatriculado ? 'Remover da turma' : 'Matricular na turma'}
                    >
                      {isMatriculado ? <Trash2 size={18} /> : <Plus size={18} />}
                    </button>
                  </div>
                );
              })}
              {turmasFiltradas.length === 0 && (
                <p className="col-span-full text-center text-sm text-muted-foreground py-8">
                  Nenhuma turma neste dia.
                </p>
              )}
            </div>
          </div>
        )}
      </Modal>
 
      {/* BP-01 – Modal de confirmação (substitui window.confirm) */}
      {confirmModal && (
        <div
          className="fixed inset-0 z-[60] flex items-center justify-center p-4 bg-black/50 backdrop-blur-sm animate-in fade-in duration-200"
          onClick={(e) => { if (e.target === e.currentTarget) setConfirmModal(null); }}
        >
          <div className="bg-background rounded-3xl shadow-2xl w-full max-w-sm p-8 animate-in zoom-in-95 duration-200">
            <h3 className="font-black text-foreground text-lg mb-4">Confirmação</h3>
            <p className="text-muted-foreground font-medium mb-8 whitespace-pre-line leading-relaxed">
              {confirmModal.mensagem}
            </p>
            <div className="flex gap-3">
              <button
                onClick={() => setConfirmModal(null)}
                className="flex-1 py-3 rounded-2xl font-black text-muted-foreground bg-muted hover:bg-muted/80 transition-colors"
              >
                Cancelar
              </button>
              <button
                onClick={() => { confirmModal.onConfirmar(); setConfirmModal(null); }}
                className="flex-1 py-3 rounded-2xl font-black text-primary-foreground bg-primary hover:opacity-90 transition-all"
              >
                Confirmar
              </button>
            </div>
          </div>
        </div>
      )}
    </>
  );
}

// ─────────────────────────────────────────────────────────────
// Modal Editar Registro do Histórico de Planos
// ─────────────────────────────────────────────────────────────
function ModalEditarHistoricoPlano({ registro, planosList, alunoId, queryClient, onClose }) {
  const [salvando, setSalvando] = useState(false);
  const [form, setForm] = useState({
    plano_id:          registro?.plano_id          ?? '',
    data_inicio:       registro?.data_inicio        ?? '',
    data_fim:          registro?.data_fim           ?? '',
    valor_pago:        registro?.valor_pago         ?? '',
    status:            registro?.status             ?? 'finalizado',
    forma_recebimento: registro?.forma_recebimento  ?? 'recorrente',
  });

  // ILU-70: editar um ciclo para "À vista" não remove sozinho as cobranças de
  // plano já geradas dentro do período — a cobrança integral do próprio ciclo
  // pode estar legitimamente pendente, então não dá para distinguir com
  // segurança. Listamos as que estão em aberto e o admin marca quais remover.
  const [idsMarcados, setIdsMarcados] = useState([]);
  const verificaCobrancas =
    form.forma_recebimento === 'a_vista' &&
    !!form.data_inicio && !!form.data_fim && form.data_inicio <= form.data_fim;
  const { data: cobrancasEmAberto = [], isLoading: carregandoCobrancas } = useQuery({
    queryKey: ['aluno-cobrancas-em-aberto', alunoId, form.data_inicio, form.data_fim, registro?.plano_aluno_id],
    queryFn: () => financeiroService.listarCobrancasPlanoEmAberto(alunoId, form.data_inicio, form.data_fim, registro?.plano_aluno_id),
    enabled: !!alunoId && verificaCobrancas,
  });
  // Só valem as marcações que continuam na lista do período atual.
  const idsParaRemover = verificaCobrancas
    ? idsMarcados.filter(id => cobrancasEmAberto.some(c => c.id === id))
    : [];
  const idsMensais = cobrancasEmAberto.filter(c => !ehCobrancaIntegralDoCiclo(c)).map(c => c.id);
  const alternarCobranca = (id) => setIdsMarcados(ids => (
    ids.includes(id) ? ids.filter(x => x !== id) : [...ids, id]
  ));

  const removerCobrancasMarcadas = async () => {
    if (idsParaRemover.length === 0) return null;
    try {
      const removidas = await financeiroService.excluirCobrancasEmAberto(idsParaRemover);
      queryClient.invalidateQueries({ queryKey: ['aluno-cobrancas-em-aberto', alunoId] });
      queryClient.invalidateQueries({ queryKey: ['financeiro'] });
      queryClient.invalidateQueries({ queryKey: ['dashboard'] });
      const ignoradas = idsParaRemover.length - removidas;
      return {
        sucesso: `${removidas} cobrança(s) removida(s).`,
        aviso: ignoradas > 0
          ? `${ignoradas} cobrança(s) não foram removidas porque já não estavam em aberto.`
          : null,
      };
    } catch (err) {
      console.error('[PerfilAluno] Erro ao remover cobranças em aberto:', err);
      return { aviso: 'O histórico foi salvo, mas as cobranças marcadas não puderam ser removidas. Remova-as pelo Financeiro.' };
    }
  };

  const handleSalvar = async () => {
    if (!form.plano_id || !form.data_inicio || !form.data_fim) {
      showToast.error('Preencha todos os campos obrigatórios.');
      return;
    }
    setSalvando(true);
    try {
      const { error } = await supabase
        .from('historico_planos')
        .update({
          plano_id:          Number(form.plano_id),
          data_inicio:       form.data_inicio,
          data_fim:          form.data_fim,
          valor_pago:        Number(form.valor_pago) || 0,
          status:            form.status,
          forma_recebimento: form.forma_recebimento,
        })
        .eq('id', registro.id);
      if (error) throw error;
      // ILU-127: o servidor refaz plano, início e fim do plano do aluno a
      // partir dos ciclos dele (mesma regra da ILU-108: depois de uma
      // renovação antecipada, plano e fim continuam os do ciclo novo). Uma
      // falha aqui não desfaz a edição do ciclo.
      if (registro?.plano_aluno_id) {
        try {
          await alunosService.recalcularPlanoAluno(registro.plano_aluno_id);
        } catch (errRecalculo) {
          console.error('[PerfilAluno] Erro ao recalcular o plano do aluno:', errRecalculo);
          showToast.error(errRecalculo.message);
        }
      }
      // ILU-111: antes eram chamadas com array, que invalidavam o cache
      // inteiro. Editar plano, datas, valor ou status do ciclo muda também o
      // resumo de frequência, a lista de Alunos (vencimento) e as telas
      // financeiras e de comissões (valor pago do ciclo à vista).
      ['aluno-planos', 'aluno-planos-aluno', 'aluno', 'aluno-resumo-frequencia']
        .forEach((chave) => queryClient.invalidateQueries({ queryKey: [chave, alunoId] }));
      queryClient.invalidateQueries({ queryKey: ['alunos'] });
      invalidarConsultasFinanceiras(queryClient);
      // Só depois do histórico salvo: uma falha aqui não desfaz a edição,
      // vira um aviso.
      const resultadoCobrancas = await removerCobrancasMarcadas();
      showToast.success(resultadoCobrancas?.sucesso
        ? `Histórico atualizado. ${resultadoCobrancas.sucesso}`
        : 'Histórico atualizado com sucesso!');
      if (resultadoCobrancas?.aviso) showToast.warning(resultadoCobrancas.aviso);
      // ILU-122: ciclo à vista precisa da cobrança integral ligada para gerar
      // as comissões dos meses seguintes. Nunca desfaz o salvamento.
      if (form.forma_recebimento === 'a_vista') {
        try {
          const vinculada = await alunosService.vincularCobrancaIntegral(registro.id);
          if (vinculada == null) showToast.warning(AVISO_CICLO_A_VISTA_SEM_COBRANCA);
        } catch (errVinculo) {
          console.warn('[PerfilAluno] Não foi possível ligar a cobrança integral ao ciclo:', errVinculo);
          showToast.warning(AVISO_CICLO_A_VISTA_SEM_COBRANCA);
        }
      }
      onClose();
    } catch (err) {
      console.error('[PerfilAluno] Erro ao editar histórico:', err);
      showToast.error('Erro ao salvar. Tente novamente.');
    } finally {
      setSalvando(false);
    }
  };

  const labelClass = 'text-[10px] uppercase font-black text-muted-foreground tracking-widest block mb-1.5';
  const inputClass = 'w-full border border-border rounded-xl px-4 py-2.5 text-sm font-medium text-foreground bg-background focus:outline-none focus:ring-2 focus:ring-primary';

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/50 backdrop-blur-sm animate-in fade-in duration-200"
      onClick={(e) => { if (e.target === e.currentTarget) onClose(); }}
    >
      <div className="bg-background rounded-3xl shadow-2xl w-full max-w-md animate-in zoom-in-95 duration-200">
        <div className="flex items-center justify-between px-8 py-6 border-b border-border">
          <div>
            <h2 className="text-xl font-black text-foreground">Editar Registro de Plano</h2>
            <p className="text-muted-foreground text-sm font-medium mt-0.5">ID #{registro?.id}</p>
          </div>
          <button onClick={onClose}
            className="w-10 h-10 rounded-2xl flex items-center justify-center text-muted-foreground hover:bg-muted hover:text-foreground transition-colors">
            <X size={20} />
          </button>
        </div>
        <div className="px-8 py-6 space-y-5">
          <div>
            <label className={labelClass}>Plano *</label>
            <select
              className={inputClass}
              value={form.plano_id}
              onChange={e => setForm(f => ({ ...f, plano_id: e.target.value }))}
            >
              <option value="">Selecione...</option>
              {(planosList || []).map(p => (
                <option key={p.id} value={p.id}>{p.nome}</option>
              ))}
            </select>
          </div>
          <div className="grid grid-cols-2 gap-4">
            <div>
              <label className={labelClass}>Data Início *</label>
              <input type="date" className={inputClass}
                value={form.data_inicio}
                onChange={e => setForm(f => ({ ...f, data_inicio: e.target.value }))} />
            </div>
            <div>
              <label className={labelClass}>Data Fim *</label>
              <input type="date" className={inputClass}
                value={form.data_fim}
                onChange={e => setForm(f => ({ ...f, data_fim: e.target.value }))} />
            </div>
          </div>
          <div className="grid grid-cols-2 gap-4">
            <div>
              <label className={labelClass}>Valor Pago (R$)</label>
              <input type="number" step="0.01" className={inputClass}
                value={form.valor_pago}
                onChange={e => setForm(f => ({ ...f, valor_pago: e.target.value }))} />
            </div>
            <div>
              <label className={labelClass}>Status</label>
              <select className={inputClass}
                value={form.status}
                onChange={e => setForm(f => ({ ...f, status: e.target.value }))}>
                <option value="ativo">ativo</option>
                <option value="finalizado">finalizado</option>
                <option value="cancelado">cancelado</option>
              </select>
            </div>
          </div>
          <div>
            <label className={labelClass}>Forma de Recebimento</label>
            <select className={inputClass}
              value={form.forma_recebimento}
              onChange={e => setForm(f => ({ ...f, forma_recebimento: e.target.value }))}>
              <option value="recorrente">Recorrente (mensal)</option>
              <option value="a_vista">À vista</option>
            </select>
          </div>
          {verificaCobrancas && (
            <div className="space-y-3 p-3 rounded-xl bg-warning-soft border border-warning/30">
              {carregandoCobrancas ? (
                <p className="text-xs font-medium text-foreground/80">Verificando cobranças em aberto no período...</p>
              ) : cobrancasEmAberto.length === 0 ? (
                <p className="text-xs font-medium text-foreground/80">Nenhuma cobrança de plano em aberto neste período.</p>
              ) : (
                <>
                  <div className="flex items-start gap-2 text-xs font-medium text-foreground">
                    <AlertTriangle size={14} className="shrink-0 mt-0.5 text-warning" />
                    <span>
                      {cobrancasEmAberto.length === 1
                        ? 'Há 1 cobrança de plano em aberto dentro deste período.'
                        : `Há ${cobrancasEmAberto.length} cobranças de plano em aberto dentro deste período.`}
                      {' '}O ciclo à vista não gera novas mensalidades, mas as já criadas continuam.
                      Marque as que devem ser removidas ao salvar.
                    </span>
                  </div>
                  <ul className="space-y-1.5 max-h-48 overflow-y-auto">
                    {cobrancasEmAberto.map(c => (
                      <li key={c.id}>
                        <label className="flex items-center gap-3 px-3 py-2 rounded-lg bg-background border border-border text-sm cursor-pointer">
                          <input
                            type="checkbox"
                            className="accent-primary"
                            checked={idsParaRemover.includes(c.id)}
                            onChange={() => alternarCobranca(c.id)}
                          />
                          <span className="font-bold text-foreground">{formatarDataBR(c.data_vencimento)}</span>
                          <span className="text-muted-foreground">{formatarMoeda(valorDevidoMensalidade(c))}</span>
                          <span className="ml-auto text-[10px] uppercase font-black text-muted-foreground tracking-wider">
                            {ehCobrancaIntegralDoCiclo(c) ? 'Integral do ciclo' : c.status}
                          </span>
                        </label>
                      </li>
                    ))}
                  </ul>
                  {idsMensais.length > 0 && (
                    <button
                      type="button"
                      className="text-xs font-bold text-foreground underline hover:no-underline"
                      onClick={() => setIdsMarcados(idsMensais)}
                    >
                      Marcar todas as mensais
                    </button>
                  )}
                </>
              )}
            </div>
          )}
          {form.status === 'ativo' && (
            <div className="flex items-start gap-2 p-3 rounded-xl bg-warning-soft border border-warning/30 text-xs font-medium text-foreground">
              <AlertTriangle size={14} className="shrink-0 mt-0.5 text-warning-soft-foreground" />
              Marcar como ativo também atualizará o plano e datas do aluno.
            </div>
          )}
        </div>
        <div className="flex items-center justify-end gap-3 px-8 py-5 border-t border-border">
          <Button variant="ghost" size="md" onClick={onClose} disabled={salvando}>Cancelar</Button>
          <Button variant="brand" size="md" leftIcon={<Save size={16} />}
            onClick={handleSalvar} disabled={salvando}>
            {salvando
              ? 'Salvando...'
              : idsParaRemover.length > 0 ? `Salvar e remover ${idsParaRemover.length}` : 'Salvar'}
          </Button>
        </div>
      </div>
    </div>
  );
}

// ─────────────────────────────────────────────────────────────
// ─────────────────────────────────────────────────────────────
// ILU-8: Resumo de frequência (aulas previstas x feitas, faltas,
// reposições) do período do plano vigente.
// ─────────────────────────────────────────────────────────────
const ICON_TONE_FREQ = {
  brand:   'bg-primary-soft text-primary-text',
  info:    'bg-info-soft text-info-soft-foreground',
  success: 'bg-success-soft text-success-soft-foreground',
  warning: 'bg-warning-soft text-warning-soft-foreground',
  destructive: 'bg-destructive-soft text-destructive-soft-foreground',
};

function CardMetricaFrequencia({ titulo, valor, subtitulo, icone, tone = 'brand' }) {
  return (
    <Surface variant="card" padding="lg" className="rounded-[32px]">
      <div className={`${ICON_TONE_FREQ[tone]} w-12 h-12 rounded-2xl flex items-center justify-center mb-4`}>
        {icone}
      </div>
      <p className="text-xs text-muted-foreground font-bold uppercase tracking-wider mb-2">{titulo}</p>
      <h2 className="text-3xl font-black text-foreground mb-1">{valor}</h2>
      {subtitulo && <p className="text-xs text-muted-foreground font-medium">{subtitulo}</p>}
    </Surface>
  );
}

function ResumoFrequenciaAluno({ alunoId, planos }) {
  const validosResumo = React.useMemo(() => planosValidos(planos, hojeBrasilia()), [planos]);
  const variosResumo = validosResumo.length > 1;
  const [planoEscolhido, setPlanoEscolhido] = React.useState(null);
  // Começa no principal; se o escolhido deixar de valer, volta a ele.
  const planoSelecionado = variosResumo
    ? (validosResumo.find((p) => String(p.id) === String(planoEscolhido)) ?? validosResumo[0])
    : null;
  const planoAlunoId = planoSelecionado?.id;

  const { data: resumo, isLoading } = useQuery({
    queryKey: ['aluno-resumo-frequencia', alunoId, planoAlunoId ?? null],
    queryFn: () => (planoAlunoId
      ? alunosService.buscarResumoFrequencia(alunoId, planoAlunoId)
      : alunosService.buscarResumoFrequencia(alunoId)),
    enabled: !!alunoId,
  });

  const seletorPlano = variosResumo && (
    <select
      aria-label="Plano do resumo de frequência"
      value={planoAlunoId}
      onChange={(e) => setPlanoEscolhido(e.target.value)}
      className="rounded-xl border border-border bg-background px-3 py-2 text-sm font-bold"
    >
      {validosResumo.map((p) => (
        <option key={p.id} value={p.id}>{rotuloPlanoAluno(p, validosResumo)}</option>
      ))}
    </select>
  );

  if (isLoading) {
    return (
      <div className="space-y-3">
        {seletorPlano}
        <div className="grid grid-cols-2 md:grid-cols-5 gap-4">
          {Array.from({ length: 5 }).map((_, i) => (
            <Surface key={i} variant="card" padding="lg" className="rounded-[32px] h-32 animate-pulse" />
          ))}
        </div>
      </div>
    );
  }

  if (!resumo?.periodo_inicio) {
    return (
      <div className="space-y-3">
        {seletorPlano}
        <Surface variant="card" padding="lg" className="flex items-center gap-3 text-muted-foreground">
          <Info size={18} className="shrink-0" />
          <p className="text-sm font-medium">
            Este aluno ainda não tem um plano com vigência definida — não é possível calcular o resumo de frequência.
          </p>
        </Surface>
      </div>
    );
  }

  const {
    periodo_inicio, periodo_fim, aulas_previstas, aulas_feitas,
    faltas, reposicoes_feitas, reposicoes_pendentes,
  } = resumo;

  return (
    <div className="space-y-3">
      {seletorPlano}
      <p className="text-xs font-bold text-muted-foreground uppercase tracking-widest">
        Período do plano vigente: {formatarDataBR(periodo_inicio)} – {formatarDataBR(periodo_fim)}
      </p>
      <div className="grid grid-cols-2 md:grid-cols-5 gap-4">
        {/* ILU-71: plano livre não tem meta — a função devolve NULL. */}
        <CardMetricaFrequencia
          titulo="Aulas Previstas"
          valor={aulas_previstas ?? 'Livre'}
          subtitulo={aulas_previstas == null ? 'plano sem limite semanal' : undefined}
          icone={<Clock size={20} />}
          tone="brand"
        />
        <CardMetricaFrequencia
          titulo="Aulas Feitas"
          valor={aulas_feitas}
          icone={<CalendarCheck size={20} />}
          tone="success"
        />
        <CardMetricaFrequencia
          titulo="Faltas"
          valor={faltas}
          icone={<CalendarX size={20} />}
          tone="destructive"
        />
        <CardMetricaFrequencia
          titulo="Reposições Feitas"
          valor={reposicoes_feitas}
          icone={<RotateCcw size={20} />}
          tone="info"
        />
        <CardMetricaFrequencia
          titulo="Reposições Pendentes"
          valor={reposicoes_pendentes}
          subtitulo={reposicoes_pendentes > 0 ? 'aguardando reposição' : undefined}
          icone={<AlertTriangle size={20} />}
          tone={reposicoes_pendentes > 0 ? 'warning' : 'brand'}
        />
      </div>
    </div>
  );
}

function formatarDataBR(iso) {
  if (!iso) return '—';
  const [ano, mes, dia] = iso.split('-');
  return `${dia}/${mes}/${ano}`;
}

// ─────────────────────────────────────────────────────────────
// ILU-114: aviso de plano pausado, no topo de todas as abas. A previsão de volta
// é só um lembrete: quando chega, pede para retomar ou ajustar a data.
// ─────────────────────────────────────────────────────────────
function AvisoPlanoPausado({ pausa, rotuloPlano, onRetomar, onAjustar }) {
  const previsaoChegou = pausa.data_prevista_volta <= hojeBrasilia();
  return (
    <div className={`flex flex-wrap items-center justify-between gap-4 p-4 rounded-2xl border text-foreground ${
      previsaoChegou ? 'bg-warning-soft border-warning/30' : 'bg-info-soft border-info/30'
    }`}>
      <div className="flex items-start gap-3 min-w-0">
        <Pause size={18} className={`mt-0.5 shrink-0 ${previsaoChegou ? 'text-warning-soft-foreground' : 'text-info-soft-foreground'}`} />
        <div className="min-w-0">
          <p className="font-bold text-sm">
            {rotuloPlano ? `Plano ${rotuloPlano} pausado` : 'Plano pausado'} desde {formatarDataBR(pausa.data_inicio)}
          </p>
          <p className="text-xs font-medium mt-0.5 text-foreground/80">
            {previsaoChegou
              ? `A previsão de volta era ${formatarDataBR(pausa.data_prevista_volta)}. Retome o plano ou ajuste a data.`
              : `Previsão de volta: ${formatarDataBR(pausa.data_prevista_volta)}.`}
            {' '}Motivo: {pausa.motivo}
          </p>
        </div>
      </div>
      <div className="flex items-center gap-2">
        <Button variant="ghost" size="sm" onClick={onAjustar}>Ajustar previsão</Button>
        <Button variant="brand" size="sm" leftIcon={<Play size={14} />} onClick={onRetomar}>Retomar plano</Button>
      </div>
    </div>
  );
}

// Abas que outra tela pode pedir via location.state.aba.
const ABAS_PERFIL = ['resumo', 'modalidades', 'agenda', 'planos', 'financeiro', 'frequencia', 'anamnese'];

// ─────────────────────────────────────────────────────────────
// Deriva o ciclo de plano "vigente" a partir do histórico por DATA,
// em vez de confiar apenas no campo `status` armazenado — que pode
// ficar dessincronizado se uma renovação não finalizar corretamente
// o ciclo anterior (ver correção de renovar_plano_aluno / ILU-8).
// ─────────────────────────────────────────────────────────────
export default function PerfilAluno() {
  const { id } = useParams();
  const navigate = useNavigate();
  const location = useLocation();
  const queryClient = useQueryClient();
  // A edição do cadastro (NovoAluno) manda para cá quem quer trocar o plano.
  // Com vários planos não há um só para renovar: abre só a aba Planos.
  // Ela também pode pedir outra aba pelo nome (ex.: { aba: 'modalidades' }).
  const abrirRenovarPlano = !!location.state?.abrirRenovarPlano;
  const abaPedida = location.state?.aba;
  const [abaAtiva, setAbaAtiva] = useState(() => {
    if (abrirRenovarPlano) return 'planos';
    if (typeof abaPedida === 'string' && ABAS_PERFIL.includes(abaPedida)) return abaPedida;
    return 'resumo';
  });
  const [modalEditarAberto, setModalEditarAberto] = useState(false);
  // ILU-127: modal de um plano do aluno.
  // { tipo: 'renovar' | 'adicionar' | 'pausar' | 'retomar' | 'ajustar', planoAluno, rotulo }
  const [modalPlano, setModalPlano] = useState(null);
  const [observacoesMedicas, setObservacoesMedicas] = useState('');
  const [salvandoMedico, setSalvandoMedico] = useState(false);
  const [registroEditando, setRegistroEditando] = useState(null);
  const [confirmDeleteId, setConfirmDeleteId]   = useState(null);
  const [deletando, setDeletando]               = useState(false);

  const hoje = new Date(`${hojeBrasilia()}T12:00:00`);
  const noventa = new Date(hoje);
  noventa.setDate(hoje.getDate() - 90);
  const fmt = (d) => d.toISOString().split('T')[0];
  const [filtroInicio, setFiltroInicio] = useState(fmt(noventa));
  const [filtroFim,    setFiltroFim]    = useState(fmt(hoje));

  const { data: aluno, isLoading: loadingAluno } = useQuery({
    queryKey: ['aluno', id],
    queryFn: () => alunosService.buscarPerfilCompleto(id),
  });
  const { data: planos } = useQuery({
    queryKey: ['aluno-planos', id],
    queryFn: () => alunosService.buscarHistoricoPlanos(id),
    enabled: !!aluno,
  });
  const { data: frequencia } = useQuery({
    queryKey: ['aluno-frequencia', id],
    queryFn: () => alunosService.buscarHistoricoFrequencia(id),
    enabled: !!aluno,
  });
  const { data: pausas } = useQuery({
    queryKey: ['aluno-pausas', id],
    queryFn: () => alunosService.listarPausas(id),
    enabled: !!aluno,
  });
  const { data: planosAluno } = useQuery({
    queryKey: ['aluno-planos-aluno', id],
    queryFn: () => alunosService.listarPlanosDoAluno(id),
    enabled: !!aluno,
  });

  React.useEffect(() => {
    if (aluno?.observacoes_medicas !== undefined) {
      setObservacoesMedicas(aluno.observacoes_medicas ?? '');
    }
  }, [aluno?.observacoes_medicas]);

  // Consome o pedido de abrir a aba Planos (ou outra aba) — o state do
  // histórico sobrevive a um F5, e a aba não deve reabrir sozinha depois.
  React.useEffect(() => {
    if (location.state?.abrirRenovarPlano || location.state?.aba) {
      navigate(location.pathname, { replace: true, state: null });
    }
  }, [location.state, location.pathname, navigate]);

  const handleRenovacaoSucesso = () => {
    queryClient.invalidateQueries({ queryKey: ['aluno', id] });
    queryClient.invalidateQueries({ queryKey: ['aluno-planos', id] });
    queryClient.invalidateQueries({ queryKey: ['aluno-planos-aluno', id] });
    queryClient.invalidateQueries({ queryKey: ['aluno-resumo-frequencia', id] });
    // Plano e vencimento aparecem na lista de Alunos (staleTime de 5 min):
    // ela ficava com "Sem Plano" depois de adicionar um plano (ILU-111).
    queryClient.invalidateQueries({ queryKey: ['alunos'] });
    // A renovação cria a mensalidade do novo ciclo.
    invalidarConsultasFinanceiras(queryClient);
  };

  // ILU-114: pausar/retomar mexe no vencimento, nas cobranças, na grade e nos
  // avisos. ILU-127: encerrar e desfazer o encerramento também.
  const handlePausaSucesso = () => {
    consultasAfetadasPelaPausa(id).forEach((queryKey) => queryClient.invalidateQueries({ queryKey }));
  };

  // Lista de planos para o modal de edição
  // ⚠️ DEVE ficar antes de qualquer return condicional (regra dos Hooks)
  const { data: planosList = [] } = useQuery({
    queryKey: ['planos-lista'],
    queryFn: async () => {
      const { data, error } = await supabase.from('planos').select('id, nome').order('nome');
      if (error) throw error;
      return data || [];
    },
    staleTime: 1000 * 60 * 10,
  });

  const handleDeletarHistorico = async (registro) => {
    setDeletando(true);
    try {
      const { error } = await supabase
        .from('historico_planos')
        .delete()
        .eq('id', registro.id);
      if (error) throw error;
      let recalculou = true;
      if (registro.plano_aluno_id) {
        try {
          await alunosService.recalcularPlanoAluno(registro.plano_aluno_id);
        } catch (errRec) {
          recalculou = false;
          console.error('[PerfilAluno] Erro ao recalcular plano após excluir ciclo:', errRec);
        }
      }
      queryClient.invalidateQueries({ queryKey: ['aluno-planos-aluno', id] });
      queryClient.invalidateQueries({ queryKey: ['aluno', id] });
      queryClient.invalidateQueries({ queryKey: ['aluno-planos', id] });
      if (recalculou) showToast.success('Registro removido.');
      else showToast.warning('Ciclo removido, mas as datas do plano não foram recalculadas. Edite um ciclo do plano para refazer.');
    } catch (err) {
      console.error('[PerfilAluno] Erro ao deletar histórico:', err);
      showToast.error('Erro ao remover. Tente novamente.');
    } finally {
      setDeletando(false);
      setConfirmDeleteId(null);
    }
  };

  // Early return APÓS todos os hooks
  if (loadingAluno) return <TableSkeleton />;

  // ILU-127: vários planos por aluno. O principal (primeiro dos válidos) é o
  // que o cartão superior, o uso do plano e o heatmap mostram. O nome do plano
  // só aparece fora dos cartões quando há mais de um válido.
  const hojeStr         = hojeBrasilia();
  const validos         = planosValidos(planosAluno, hojeStr);
  const principal       = planosAluno ? (validos[0] ?? null) : undefined;
  const variosPlanos    = validos.length > 1;
  const ciclosDe        = (planoAlunoId) => (planos ?? []).filter(c => c.plano_aluno_id === planoAlunoId);
  const planoAtivo      = principal ? derivarPlanoVigente(ciclosDe(principal.id)) : null;
  const rotuloDe        = (planoAluno) =>
    rotuloPlanoAluno(planoAluno, validos.some(v => v.id === planoAluno.id) ? validos : planosAluno);
  const planoAlunoPorId = (planoAlunoId) => (planosAluno ?? []).find(pa => pa.id === planoAlunoId) ?? null;
  const rotuloPorId     = (planoAlunoId) => {
    const planoAluno = planoAlunoPorId(planoAlunoId);
    return planoAluno ? rotuloDe(planoAluno) : '—';
  };
  const planosSemCiclo  = Array.isArray(planos) ? validos.filter(pa => ciclosDe(pa.id).length === 0) : [];
  const pausasAbertas   = (pausas ?? []).filter(p => !p.data_retorno);
  const pausaDoPlano    = (planoAluno) => pausasAbertas.find(p => p.plano_aluno_id === planoAluno.id) ?? null;

  const abrirModalPlano  = (tipo, planoAluno, rotulo) => setModalPlano({ tipo, planoAluno, rotulo });
  const fecharModalPlano = () => setModalPlano(null);
  const pausaDoModal     = modalPlano?.planoAluno ? pausaDoPlano(modalPlano.planoAluno) : null;
  const rotuloNoModalDePausa = modalPlano?.planoAluno && variosPlanos ? rotuloDe(modalPlano.planoAluno) : null;

  const abas = [
    { id: 'resumo',      label: 'Dados Gerais',    icon: <FileText size={18} />    },
    { id: 'modalidades', label: 'Modalidades',      icon: <BookOpen size={18} />    },
    { id: 'agenda',      label: 'Agenda Fixa',      icon: <CalendarDays size={18} /> },
    { id: 'planos',      label: 'Planos',           icon: <CreditCard size={18} />  },
    { id: 'financeiro',  label: 'Financeiro',       icon: <Wallet size={18} />      },
    { id: 'frequencia',  label: 'Frequência',      icon: <Calendar size={18} />    },
    { id: 'anamnese',    label: 'Saúde/Anamnese',   icon: <Activity size={18} />    },
  ];

  return (
    <div className="p-8 space-y-6 max-w-7xl mx-auto animate-in fade-in duration-500">
      {/* HEADER */}
      <div className="flex items-center justify-between gap-4">
        <div className="flex items-center gap-4">
          <Button variant="ghost" size="icon" onClick={() => navigate(-1)} aria-label="Voltar">
            <ArrowLeft size={24} />
          </Button>
          <div>
            <h1 className="text-2xl font-black text-foreground tracking-tight flex items-center gap-2">
              {aluno?.nome_completo}
              {/* ILU-11: sinaliza no perfil que o aluno não é cobrado */}
              {aluno?.bolsista && (
                <Badge tone="brand" variant="soft">Bolsista</Badge>
              )}
              {pausasAbertas.map(p => (
                <Badge key={p.id} tone="info" variant="soft">
                  {variosPlanos && planoAlunoPorId(p.plano_aluno_id)
                    ? `Plano ${rotuloPorId(p.plano_aluno_id)} pausado`
                    : 'Plano pausado'}
                </Badge>
              ))}
            </h1>
            <p className="text-muted-foreground font-medium">Gestão de Aluno</p>
          </div>
        </div>
        <div className="flex items-center gap-3">
          <BotaoWhatsApp aluno={aluno} />
          <Button variant="outline" size="md" leftIcon={<Edit2 size={16} />}
            onClick={() => setModalEditarAberto(true)}>
            Editar Cadastro
          </Button>
        </div>
      </div>

      {pausasAbertas.map(p => {
        const planoDaPausa = planoAlunoPorId(p.plano_aluno_id);
        return (
          <AvisoPlanoPausado
            key={p.id}
            pausa={p}
            rotuloPlano={variosPlanos && planoDaPausa ? rotuloDe(planoDaPausa) : null}
            onRetomar={() => planoDaPausa && abrirModalPlano('retomar', planoDaPausa)}
            onAjustar={() => planoDaPausa && abrirModalPlano('ajustar', planoDaPausa)}
          />
        );
      })}

      {/* Aviso de histórico ausente: plano do aluno sem nenhum ciclo */}
      {planosSemCiclo.length > 0 && (
        <div className="flex items-start gap-3 p-4 rounded-2xl bg-warning-soft border border-warning/30 text-foreground">
          <AlertTriangle size={18} className="mt-0.5 shrink-0 text-warning-soft-foreground" />
          <div>
            <p className="font-bold text-sm">Histórico de plano não registrado</p>
            <p className="text-xs font-medium mt-0.5 text-foreground/80">
              {variosPlanos
                ? `O plano ${planosSemCiclo.map(rotuloDe).join(', ')} não tem nenhum ciclo gravado em `
                : 'Este aluno possui um plano vinculado, mas nenhum ciclo foi gravado em '}
              <code className="font-mono">historico_planos</code>. Use o botão{' '}
              <strong>Renovar</strong> no cartão do plano, na aba Planos, para registrar o ciclo atual.
            </p>
          </div>
        </div>
      )}

      {/* CARDS SUPERIORES */}
      <div className="grid grid-cols-1 lg:grid-cols-3 gap-6">
        <Surface variant="card" padding="lg" className="lg:col-span-2 flex items-center gap-6">
          <AlunoAvatar nome={aluno?.nome_completo} avatarUrl={aluno?.avatar_url} size="lg" />
          <div className="space-y-1">
            <div className="flex items-center gap-2">
              <span className={`w-3 h-3 rounded-full ${aluno?.status === 'ativo' ? 'bg-success' : 'bg-destructive'}`} />
              <span className="font-bold text-muted-foreground uppercase text-xs tracking-widest">
                {aluno?.status}
              </span>
            </div>
            <h2 className="text-xl font-bold text-foreground flex flex-wrap items-baseline gap-2">
              {planoAtivo?.planos?.nome || principal?.planos?.nome || 'Sem plano ativo'}
              {variosPlanos && (
                <span className="text-sm font-bold text-muted-foreground">
                  +{validos.length - 1} plano{validos.length - 1 === 1 ? '' : 's'}
                </span>
              )}
            </h2>
            <p className="text-muted-foreground text-sm">
              Desde {new Date(aluno?.created_at).toLocaleDateString('pt-BR')}
            </p>
          </div>
        </Surface>
        <CardUsoPlan
          planoAluno={principal}
          planos={principal ? ciclosDe(principal.id) : []}
          frequencia={frequencia}
          pausas={pausas}
        />
      </div>

      {/* ABAS */}
      <div className="flex gap-6 border-b border-border overflow-x-auto no-scrollbar">
        {abas.map(aba => (
          <button
            key={aba.id}
            onClick={() => setAbaAtiva(aba.id)}
            className={`pb-4 flex items-center gap-2 font-bold transition-all whitespace-nowrap px-1 ${
              abaAtiva === aba.id
                ? 'border-b-2 border-primary text-primary-text'
                : 'text-muted-foreground hover:text-foreground'
            }`}
          >
            {aba.icon} {aba.label}
          </button>
        ))}
      </div>

      <div className="pb-10">
        {/* ABA: Resumo / Dados Gerais */}
        {abaAtiva === 'resumo' && (
          <div className="grid grid-cols-1 md:grid-cols-2 gap-6 animate-in slide-in-from-bottom-4">
            <Surface variant="card" padding="xl" className="space-y-8">
              <h3 className="font-black text-foreground flex items-center gap-2">
                <User size={20} className="text-primary-text" /> Informações Pessoais
              </h3>
              <div className="grid grid-cols-2 gap-8">
                <LabelDado
                  titulo="Nascimento"
                  valor={
                    aluno?.data_nascimento &&
                    new Date(aluno.data_nascimento + 'T12:00:00').toLocaleDateString('pt-BR')
                  }
                />
                <LabelDado titulo="CPF" valor={aluno?.cpf} />
                <div className="col-span-2">
                  <LabelDado titulo="Contato de Emergência" valor={aluno?.contato_emergencia} />
                </div>
              </div>
            </Surface>
            <Surface variant="card" padding="xl" className="space-y-8">
              <h3 className="font-black text-foreground flex items-center gap-2">
                <MapPin size={20} className="text-primary-text" /> Contato e Localização
              </h3>
              <div className="grid grid-cols-1 gap-6">
                <LabelDado titulo="E-mail"              valor={aluno?.email} />
                <LabelDado titulo="Telefone / WhatsApp" valor={aluno?.telefone} />
                <div className="p-4 bg-muted rounded-2xl border border-border">
                  <label className="text-[10px] uppercase font-black text-muted-foreground tracking-widest block mb-2">
                    Endereço Registrado
                  </label>
                  {aluno?.rua ? (
                    <p className="text-foreground font-bold leading-relaxed">
                      {aluno.rua}, {aluno.numero}
                      {aluno.complemento && ` - ${aluno.complemento}`}
                      <br />
                      {aluno.bairro}{aluno.cidade && `, ${aluno.cidade}`}
                      <br />
                      <span className="text-sm font-medium text-muted-foreground">CEP {aluno.cep}</span>
                    </p>
                  ) : (
                    <p className="text-muted-foreground italic font-medium">Endereço não informado.</p>
                  )}
                </div>
              </div>
            </Surface>
            {/* ILU-76: só contas de aluno — admins não são gerenciados por aqui */}
            {aluno?.role === 'aluno' && (
              <CardAcessoApp aluno={aluno} alunoId={id} queryClient={queryClient} />
            )}
          </div>
        )}

        {/* ABA: Modalidades */}
        {abaAtiva === 'modalidades' && (
          <AbaModalidades alunoId={id} queryClient={queryClient} planosAluno={planosAluno} />
        )}

        {/* ABA: Agenda Fixa */}
        {abaAtiva === 'agenda' && (
          <AbaAgendaFixa alunoId={id} />
        )}

        {/* ABA: Financeiro */}
        {abaAtiva === 'financeiro' && (
          <AbaFinanceiroAluno aluno={aluno} alunoId={id} />
        )}

        {/* ABA: Frequência */}
        {abaAtiva === 'frequencia' && (() => {
          const inicio = new Date(filtroInicio + 'T00:00:00');
          const fim    = new Date(filtroFim    + 'T23:59:59');
          const registros = (frequencia ?? []).filter(item => {
            const d = new Date(item.data_checkin);
            return d >= inicio && d <= fim;
          });
          return (
            <div className="space-y-4 animate-in slide-in-from-bottom-4">
              <ResumoFrequenciaAluno alunoId={id} planos={planosAluno} />
              <Surface variant="card" padding="lg">
                <HeatmapFrequencia frequencia={frequencia} planoAtivo={planoAtivo} pausado={!!principal?.pausado_desde} />
              </Surface>
              <Surface variant="card" padding="md" className="flex flex-wrap items-end gap-4">
                <div className="space-y-1">
                  <label className="text-[10px] uppercase font-black text-muted-foreground tracking-widest block">De</label>
                  <input type="date" value={filtroInicio} onChange={e => setFiltroInicio(e.target.value)}
                    className="border border-border rounded-xl px-3 py-2 text-sm font-medium text-foreground bg-background focus:outline-none focus:ring-2 focus:ring-primary" />
                </div>
                <div className="space-y-1">
                  <label className="text-[10px] uppercase font-black text-muted-foreground tracking-widest block">Até</label>
                  <input type="date" value={filtroFim} onChange={e => setFiltroFim(e.target.value)}
                    className="border border-border rounded-xl px-3 py-2 text-sm font-medium text-foreground bg-background focus:outline-none focus:ring-2 focus:ring-primary" />
                </div>
                <Button variant="ghost" size="sm"
                  onClick={() => { setFiltroInicio(fmt(noventa)); setFiltroFim(fmt(hoje)); }}>
                  Últimos 90 dias
                </Button>
                <span className="ml-auto text-xs font-bold text-muted-foreground self-center">
                  {registros.length} registro{registros.length !== 1 ? 's' : ''} no período
                </span>
              </Surface>
              <Surface variant="card" padding="none" className="overflow-hidden">
                <table className="w-full text-left">
                  <thead className="bg-muted/50">
                    <tr>
                      <Th>Data da Aula</Th>
                      <Th>Modalidade</Th>
                      <Th className="text-right">Status</Th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-border">
                    {registros.map(item => (
                      <tr key={item.id} className="hover:bg-muted/30 transition-colors">
                        <td className="p-5 font-bold text-foreground">
                          {new Date(item.data_checkin).toLocaleDateString('pt-BR')}
                        </td>
                        <td className="p-5 font-medium text-muted-foreground">
                          {item.agenda?.atividade}
                        </td>
                        <td className="p-5 text-right">
                          <Badge tone="success" variant="soft">
                            <CheckCircle size={12} /> Confirmada
                          </Badge>
                        </td>
                      </tr>
                    ))}
                    {registros.length === 0 && (
                      <tr>
                        <td colSpan="3" className="p-8 text-center text-muted-foreground font-medium">
                          Nenhuma frequência no período selecionado.
                        </td>
                      </tr>
                    )}
                  </tbody>
                </table>
              </Surface>
            </div>
          );
        })()}

        {/* ABA: Planos / Histórico */}
        {abaAtiva === 'planos' && (
          <div className="space-y-6 animate-in slide-in-from-bottom-4">
            <PlanosDoAluno
              alunoId={id}
              planosAluno={planosAluno}
              ciclos={planos}
              hoje={hojeStr}
              onAdicionar={() => abrirModalPlano('adicionar', null)}
              onRenovar={(planoAluno, rotulo) => abrirModalPlano('renovar', planoAluno, rotulo)}
              onPausar={(planoAluno) => abrirModalPlano('pausar', planoAluno)}
              onRetomar={(planoAluno) => abrirModalPlano('retomar', planoAluno)}
              onAjustar={(planoAluno) => abrirModalPlano('ajustar', planoAluno)}
              onAlterado={handlePausaSucesso}
            />
            <div>
              <h3 className="font-black text-foreground text-xl">Histórico de ciclos</h3>
              <p className="text-muted-foreground text-sm">
                Visualize, edite ou remova ciclos de plano deste aluno.
              </p>
            </div>
            <Surface variant="card" padding="none" className="overflow-hidden">
              <table className="w-full text-left">
                <thead className="bg-muted/50">
                  <tr>
                    {variosPlanos && <Th>Plano do aluno</Th>}
                    <Th>Plano</Th>
                    <Th>Período</Th>
                    <Th>Status</Th>
                    <Th className="text-right">Ações</Th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-border">
                  {planos?.map(p => (
                    <tr key={p.id} className={`hover:bg-muted/30 transition-colors ${confirmDeleteId === p.id ? 'bg-destructive-soft/30' : ''}`}>
                      {variosPlanos && (
                        <td className="p-5 font-bold text-foreground">{rotuloPorId(p.plano_aluno_id)}</td>
                      )}
                      <td className="p-5">
                        <div className="flex items-center gap-2">
                          <p className="font-bold text-foreground">{p.planos?.nome}</p>
                          <Badge tone={p.forma_recebimento === 'a_vista' ? 'brand' : 'neutral'} variant="soft">
                            {p.forma_recebimento === 'a_vista' ? 'À vista' : 'Recorrente'}
                          </Badge>
                        </div>
                        <p className="text-xs font-medium text-muted-foreground">R$ {p.valor_pago}</p>
                      </td>
                      <td className="p-5">
                        <p className="font-bold text-foreground">
                          {new Date(p.data_inicio + 'T12:00:00').toLocaleDateString('pt-BR')} até{' '}
                          {new Date(p.data_fim + 'T12:00:00').toLocaleDateString('pt-BR')}
                        </p>
                      </td>
                      <td className="p-5">
                        {pausasAbertas.some(pausa => pausa.historico_plano_id === p.id) ? (
                          <Badge tone="info" variant="soft">pausado</Badge>
                        ) : (
                          <Badge tone={p.status === 'ativo' ? 'success' : 'neutral'} variant="soft">
                            {p.status}
                          </Badge>
                        )}
                      </td>
                      <td className="p-5">
                        <div className="flex items-center justify-end gap-2">
                          {confirmDeleteId === p.id ? (
                            <>
                              <span className="text-xs font-bold text-destructive mr-1">Confirmar?</span>
                              <Button variant="destructive" size="sm" disabled={deletando}
                                onClick={() => handleDeletarHistorico(p)}>
                                {deletando ? '...' : 'Sim'}
                              </Button>
                              <Button variant="ghost" size="sm"
                                onClick={() => setConfirmDeleteId(null)}>
                                Não
                              </Button>
                            </>
                          ) : (
                            <>
                              <button
                                onClick={() => setRegistroEditando(p)}
                                className="w-8 h-8 rounded-xl flex items-center justify-center text-muted-foreground hover:bg-muted hover:text-foreground transition-colors"
                                title="Editar registro"
                              >
                                <Edit2 size={15} />
                              </button>
                              <button
                                onClick={() => setConfirmDeleteId(p.id)}
                                className="w-8 h-8 rounded-xl flex items-center justify-center text-muted-foreground hover:bg-destructive-soft hover:text-destructive-soft-foreground transition-colors"
                                title="Remover registro"
                              >
                                <Trash2 size={15} />
                              </button>
                            </>
                          )}
                        </div>
                      </td>
                    </tr>
                  ))}
                  {(!planos || planos.length === 0) && (
                    <tr>
                      <td colSpan={variosPlanos ? 5 : 4} className="p-8 text-center text-muted-foreground font-medium">
                        Nenhum histórico formal de plano encontrado.
                        <br />
                        <span className="text-sm">Use Renovar no cartão do plano para registrar o ciclo atual.</span>
                      </td>
                    </tr>
                  )}
                </tbody>
              </table>
            </Surface>

            {/* ILU-114: histórico das pausas */}
            {pausas?.length > 0 && (
              <div className="space-y-3">
                <h4 className="font-black text-foreground">Pausas do plano</h4>
                <Surface variant="card" padding="none" className="overflow-hidden">
                  <table className="w-full text-left">
                    <thead className="bg-muted/50">
                      <tr>
                        {variosPlanos && <Th>Plano do aluno</Th>}
                        <Th>Período</Th>
                        <Th>Dias devolvidos</Th>
                        <Th>Motivo</Th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-border">
                      {pausas.map(p => (
                        <tr key={p.id} className="hover:bg-muted/30 transition-colors">
                          {variosPlanos && (
                            <td className="p-5 font-bold text-foreground">{rotuloPorId(p.plano_aluno_id)}</td>
                          )}
                          <td className="p-5 font-bold text-foreground">
                            {formatarDataBR(p.data_inicio)} até{' '}
                            {p.data_retorno
                              ? formatarDataBR(p.data_retorno)
                              : <span className="font-medium text-muted-foreground">previsão {formatarDataBR(p.data_prevista_volta)}</span>}
                          </td>
                          <td className="p-5">
                            {p.data_retorno ? (
                              <>
                                <p className="font-bold text-foreground">{p.dias_devolvidos}</p>
                                <p className="text-xs font-medium text-muted-foreground">
                                  Vencimento: {formatarDataBR(p.fim_plano_antes)} → {formatarDataBR(p.fim_plano_depois)}
                                </p>
                              </>
                            ) : (
                              <Badge tone="info" variant="soft">Em aberto</Badge>
                            )}
                          </td>
                          <td className="p-5 font-medium text-muted-foreground">{p.motivo}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </Surface>
              </div>
            )}
          </div>
        )}

        {/* ABA: Saúde / Anamnese */}
        {abaAtiva === 'anamnese' && (
          <AbaAnamnese
            aluno={aluno}
            alunoId={id}
            queryClient={queryClient}
            observacoesMedicas={observacoesMedicas}
            setObservacoesMedicas={setObservacoesMedicas}
            salvandoMedico={salvandoMedico}
            setSalvandoMedico={setSalvandoMedico}
          />
        )}
      </div>

      {/* MODAL: Renovar um plano do aluno ou adicionar outro (ILU-127) */}
      <ModalRenovarPlano
        isOpen={modalPlano?.tipo === 'renovar' || modalPlano?.tipo === 'adicionar'}
        onClose={fecharModalPlano}
        alunoId={id}
        planoAluno={modalPlano?.tipo === 'renovar' ? modalPlano.planoAluno : undefined}
        novoPlano={modalPlano?.tipo === 'adicionar'}
        rotulo={modalPlano?.rotulo}
        onSucesso={handleRenovacaoSucesso}
      />

      {/* MODAIS: Pausa de um plano do aluno (ILU-114 / ILU-127) */}
      {modalPlano?.tipo === 'pausar' && aluno && (
        <ModalPausarPlano aluno={aluno} planoAluno={modalPlano.planoAluno} rotuloPlano={rotuloNoModalDePausa}
          onClose={fecharModalPlano} onSucesso={handlePausaSucesso} />
      )}
      {modalPlano?.tipo === 'retomar' && aluno && pausaDoModal && (
        <ModalRetomarPlano aluno={aluno} planoAluno={modalPlano.planoAluno} rotuloPlano={rotuloNoModalDePausa}
          pausa={pausaDoModal} onClose={fecharModalPlano} onSucesso={handlePausaSucesso} />
      )}
      {modalPlano?.tipo === 'ajustar' && aluno && pausaDoModal && (
        <ModalAjustarPrevisao aluno={aluno} planoAluno={modalPlano.planoAluno} rotuloPlano={rotuloNoModalDePausa}
          pausa={pausaDoModal} onClose={fecharModalPlano} onSucesso={handlePausaSucesso} />
      )}

      {/* MODAL: Editar Cadastro */}
      {modalEditarAberto && aluno && (
        <ModalEditarCadastro
          aluno={aluno}
          alunoId={id}
          queryClient={queryClient}
          onClose={() => setModalEditarAberto(false)}
        />
      )}

      {/* MODAL: Editar Histórico de Plano */}
      {registroEditando && (
        <ModalEditarHistoricoPlano
          registro={registroEditando}
          planosList={planosList}
          alunoId={id}
          queryClient={queryClient}
          onClose={() => setRegistroEditando(null)}
        />
      )}

    </div>
  );
}