import { supabase } from '../lib/supabase';
import { hojeBrasilia } from '../lib/utils';
import { MOTIVO_CANCELAMENTO_PAUSA } from '../lib/pausaPlano';
import { gerarRepassesDaMensalidade } from './repasseService';
import { montarItensModalidades, planosValidos, faltasPendentesPorPlano } from '../lib/planosAluno';

// ILU-24: `filtros.busca` (campo de busca livre) era interpolado direto na
// string crua do filtro `.or()` do PostgREST — um termo contendo vírgula ou
// parênteses (ex.: "x,id.neq.0") quebrava a intenção do OR e era
// interpretado como cláusulas de filtro adicionais. Envolver o valor em
// aspas duplas (sintaxe de valor escapado do PostgREST) e escapar
// barra-invertida/aspas internas neutraliza qualquer caractere reservado
// (`,`, `(`, `)`) do termo de busca do usuário.
function escaparValorFiltroOr(valor) {
  return String(valor).replace(/\\/g, '\\\\').replace(/"/g, '\\"');
}

// ILU-76: chama a Edge Function `criar_usuario` (só admin) e devolve as
// credenciais provisórias. Quando a função responde não-2xx, o supabase-js
// só entrega um FunctionsHttpError — a mensagem real do servidor (ex.: "Este
// e-mail já possui um acesso.") fica no corpo da resposta e era trocada por
// um genérico "Falha na comunicação".
async function chamarCriarUsuario(body) {
  const { data, error } = await supabase.functions.invoke('criar_usuario', { body });
  if (error) {
    let mensagem = null;
    try {
      mensagem = (await error.context?.json?.())?.error ?? null;
    } catch {
      // corpo ausente ou não-JSON: fica a mensagem genérica
    }
    throw new Error(mensagem || 'Falha na comunicação com o servidor seguro.');
  }
  if (data?.error) throw new Error(data.error);
  return data;
}

async function invocarCriarUsuario(body) {
  const data = await chamarCriarUsuario(body);
  if (!data?.senha_temporaria) throw new Error('O servidor não devolveu a senha provisória.');
  return { email: data.email, senha: data.senha_temporaria };
}

// Erro com texto pronto para o usuário (a tela mostra `mensagemUsuario` no
// lugar do genérico "Erro ao salvar").
function erroParaUsuario(mensagem) {
  const erro = new Error(mensagem);
  erro.mensagemUsuario = mensagem;
  return erro;
}

export const MSG_EMAIL_EM_USO = 'Este e-mail já está cadastrado para outro aluno.';

// ILU-90: quando o e-mail de um aluno que já tem login muda, o login
// (auth.users.email) precisa mudar junto — senão o aluno entra com um e-mail
// e vê outro, e a recuperação de senha vai para o antigo. A troca passa pela
// Edge Function (só admin), que muda o login e o cadastro e trata e-mail em
// uso. Devolve true se trocou pelo servidor.
async function trocarEmailDoLoginSePreciso(id, emailInformado) {
  const { data: atual, error } = await supabase
    .from('alunos')
    .select('email, auth_id, role')
    .eq('id', id)
    .single();
  if (error) throw error;
  if (!atual?.auth_id || atual.role !== 'aluno') return false;

  const emailNovo = String(emailInformado ?? '').trim().toLowerCase();
  if (emailNovo === String(atual.email ?? '').trim().toLowerCase()) return false;
  if (!emailNovo) {
    throw erroParaUsuario('Este aluno tem acesso ao app: o e-mail não pode ficar vazio.');
  }

  try {
    await chamarCriarUsuario({ acao: 'trocar_email', aluno_id: id, email: emailNovo });
  } catch (e) {
    throw erroParaUsuario(e.message);
  }
  return true;
}

export const AVISO_CICLO_A_VISTA_SEM_COBRANCA =
  'Ciclo à vista sem a cobrança integral ligada: as comissões dos meses seguintes não vão ser geradas. Lance a cobrança integral do ciclo.';

export const alunosService = {
  async listar(filtros = {}, paginacao = {}) {
    try {
      const { pagina = 1, tamanho = 25 } = paginacao;
      const inicio = (pagina - 1) * tamanho;
      const fim    = inicio + tamanho - 1;

      let query = supabase
        .from('alunos')
        .select(
          '*, planos_aluno(id, plano_id, data_inicio, data_fim, pausado_desde, encerrado_em, encerramento_efetivado, created_at, planos(nome))',
          { count: 'exact' }
        );

      if (filtros.role && filtros.role !== 'todos')
        query = query.eq('role', filtros.role);

      if (filtros.busca) {
        const busca = escaparValorFiltroOr(filtros.busca);
        query = query.or(`nome_completo.ilike."%${busca}%",email.ilike."%${busca}%"`);
      }

      if (filtros.letraInicial)
        query = query.ilike('nome_completo', `${filtros.letraInicial}%`);

      // ILU-76: status de acesso ao app — mesmas regras de statusAcessoApp.
      if (filtros.acesso === 'sem_acesso') {
        query = query.is('auth_id', null);
      } else if (filtros.acesso === 'ativo') {
        query = query.not('auth_id', 'is', null).eq('primeiro_acesso', false);
      } else if (filtros.acesso === 'senha_antiga' || filtros.acesso === 'provisoria') {
        query = query.not('auth_id', 'is', null).eq('primeiro_acesso', true);
        query = filtros.acesso === 'provisoria'
          ? query.not('acesso_gerado_em', 'is', null)
          : query.is('acesso_gerado_em', null);
      }

      const { data, error, count } = await query
        .order('nome_completo')
        .range(inicio, fim);

      if (error) throw error;
      return { data, count };
    } catch (error) {
      console.error('[alunosService.listar]', error);
      throw error;
    }
  },

  async listarAtivos() {
    try {
      const { data, error } = await supabase
        .from('alunos')
        .select('id, nome_completo')
        .eq('ativo', true)
        .eq('role', 'aluno')
        .order('nome_completo');

      if (error) throw error;
      return data ?? [];
    } catch (error) {
      console.error('[alunosService.listarAtivos]', error);
      throw error;
    }
  },

  async criar(dados) {
    try {
      const { data, error } = await supabase
        .from('alunos')
        .insert([dados])
        .select()
        .single();

      if (error) throw error;
      return data;
    } catch (error) {
      console.error('[alunosService.criar]', error);
      throw error;
    }
  },

  async atualizar(id, dados) {
    try {
      let campos = dados;
      if (Object.prototype.hasOwnProperty.call(dados, 'email')) {
        const trocouPeloServidor = await trocarEmailDoLoginSePreciso(id, dados.email);
        // O servidor já gravou o e-mail (normalizado) no cadastro.
        if (trocouPeloServidor) {
          campos = { ...dados };
          delete campos.email;
        }
      }

      const { data, error } = await supabase
        .from('alunos')
        .update(campos)
        .eq('id', id)
        .select()
        .single();

      if (error) {
        if (error.code === '23505' && /email/i.test(error.message ?? '')) throw erroParaUsuario(MSG_EMAIL_EM_USO);
        throw error;
      }
      return data;
    } catch (error) {
      console.error('[alunosService.atualizar]', error);
      throw error;
    }
  },

  async excluir(id) {
    try {
      const { error } = await supabase
        .from('alunos')
        .delete()
        .eq('id', id);

      if (error) throw error;
      return true;
    } catch (error) {
      console.error('[alunosService.excluir]', error);
      throw error;
    }
  },

  async alterarStatus(id, novoStatus) {
    try {
      // ILU-13: `.update()` sem `.select()` retorna sucesso mesmo quando
      // 0 linhas são afetadas (ex.: RLS bloqueando silenciosamente). Sem
      // conferir a linha retornada, a UI mostrava "Aluno desativado com
      // sucesso" mesmo quando `ativo` nunca mudou no banco.
      const { data, error } = await supabase
        .from('alunos')
        .update({ ativo: novoStatus })
        .eq('id', id)
        .select('id, ativo')
        .single();

      if (error) throw error;
      if (data.ativo !== novoStatus) {
        throw new Error('A atualização não foi aplicada. Verifique suas permissões.');
      }
      return true;
    } catch (error) {
      console.error('[alunosService.alterarStatus]', error);
      throw error;
    }
  },

  async listarAniversariantes() {
    const { data, error } = await supabase
      .from('alunos')
      .select('id, nome_completo, data_nascimento, telefone, planos_aluno(id, data_inicio, encerrado_em, encerramento_efetivado, created_at, planos(nome))')
      .not('data_nascimento', 'is', null);

    if (error) throw error;
    // ILU-127: a tela segue mostrando um nome só: o do plano principal, e
    // " +N" quando há outros planos válidos.
    const hoje = hojeBrasilia();
    return (data ?? []).map(({ planos_aluno: planos, ...aluno }) => {
      const validos = planosValidos(planos, hoje);
      const nome = validos[0]?.planos?.nome;
      return {
        ...aluno,
        planos: nome ? { nome: nome + (validos.length > 1 ? ` +${validos.length - 1}` : '') } : null,
      };
    });
  },

  // ILU-120: página "Matrículas" — alunos cadastrados nos últimos `dias` dias
  // de calendário (incluindo hoje), do mais recente para o mais antigo. A
  // janela começa à meia-noite de Brasília; o offset fixo -03:00 vale porque
  // o Brasil não tem horário de verão desde 2019. Desativados continuam na
  // lista: a matrícula fechou naquele dia.
  async listarMatriculasRecentes({ dias, hoje = hojeBrasilia() }) {
    try {
      const [ano, mes, dia] = hoje.split('-').map(Number);
      const inicio = new Date(Date.UTC(ano, mes - 1, dia - (dias - 1)))
        .toISOString().slice(0, 10);

      const { data, error } = await supabase
        .from('alunos')
        .select('id, nome_completo, created_at')
        .eq('role', 'aluno')
        .gte('created_at', `${inicio}T00:00:00-03:00`)
        .order('created_at', { ascending: false });

      if (error) throw error;
      return data ?? [];
    } catch (error) {
      console.error('[alunosService.listarMatriculasRecentes]', error);
      throw error;
    }
  },

  async buscarPerfilCompleto(alunoId) {
    const { data, error } = await supabase
      .from('alunos')
      .select('*')
      .eq('id', alunoId)
      .single();

    if (error) throw error;
    return data;
  },

  async buscarHistoricoPlanos(alunoId) {
    const { data, error } = await supabase
      .from('historico_planos')
      .select(`
        *,
        planos (nome, regras_acesso)
      `)
      .eq('aluno_id', alunoId)
      .order('data_inicio', { ascending: false });

    if (error) throw error;
    return data;
  },

  async buscarHistoricoFrequencia(alunoId) {
    // ILU-37: limitada aos check-ins mais recentes — a tela de perfil só
    // exibe uma janela de ~90 dias (heatmap de 12 semanas + filtro de data),
    // então buscar todo o histórico sem limite cresce sem necessidade para
    // alunos antigos.
    const { data, error } = await supabase
      .from('presencas')
      .select(`
        *,
        agenda (atividade)
      `)
      .eq('aluno_id', alunoId)
      .order('data_checkin', { ascending: false })
      .limit(500);

    if (error) throw error;
    return data;
  },

  // ─────────────────────────────────────────────────────────────
  // BP-01 FIX: operações encadeadas substituídas por RPC atômica.
  // Todas as escritas ocorrem dentro de uma única transação
  // Postgres — se qualquer etapa falhar, o banco faz rollback
  // automático e nenhuma escrita parcial é persistida.
  //
  // ILU-69: a RPC `matricular_aluno` sempre cria a mensalidade como
  // 'pendente', sem data_pagamento. `renovar_plano_aluno` também, a não ser
  // que o pagamento já tenha sido recebido na renovação (p_ja_recebido). O
  // repasse ao professor é gerado quando há pagamento confirmado
  // (financeiroService.confirmarPagamento / adicionarPagamentoManual, ou
  // aqui em renovarPlano, com o id que a RPC devolve). A antiga etapa REP-08,
  // que procurava a mensalidade logo após a RPC para disparar o repasse,
  // nunca encontrava nada (ordenava por `mensalidades.created_at`, coluna que
  // não existe, e filtrava por uma data_pagamento que a RPC não grava) — só
  // gerava um 400 e um aviso falso. Foi removida.
  //
  // ILU-73: o wrapper `matricular` (RPC `matricular_aluno`) foi removido —
  // não tinha chamadores; o cadastro de aluno (NovoAluno.jsx) grava
  // histórico e primeira mensalidade por conta própria.
  // ─────────────────────────────────────────────────────────────

  /**
   * ILU-122: liga o ciclo à vista à sua cobrança integral, para a apuração
   * dos repasses dos meses seguintes. renovar_plano_aluno já faz isso sozinha;
   * este atalho serve ao cadastro de aluno e à edição do histórico.
   *
   * @param {string} historicoId
   * @returns {Promise<number|null>} id da cobrança ligada, ou null se não há o que ligar
   */
  async vincularCobrancaIntegral(historicoId) {
    const { data, error } = await supabase.rpc('vincular_cobranca_integral', {
      p_historico_id: historicoId,
    });
    if (error) throw error;
    return data ?? null;
  },

  /**
   * Renova o plano de um aluno de forma atômica via RPC.
   * Função SQL correspondente: renovar_plano_aluno()
   *
   * @returns {{ sucesso: true, mensalidade_id: number, pago: boolean, plano_aluno_id?: string, avisosRepasse?: string[], avisoRepasse?: string }}
   *   avisosRepasse: o aviso e os avisos da geração do repasse (pagamento já recebido);
   *   avisoRepasse: a geração do repasse falhou.
   */
  async renovarPlano(alunoId, dadosRenovacao) {
    try {
      const jaRecebido = !!dadosRenovacao.ja_recebido;
      const { data, error } = await supabase.rpc('renovar_plano_aluno', {
        p_aluno_id:          alunoId,
        p_plano_id:          dadosRenovacao.plano_id,
        p_data_inicio:       dadosRenovacao.data_inicio,
        p_data_fim:          dadosRenovacao.data_fim,
        p_valor_pago:        dadosRenovacao.valor_pago ?? 0,
        p_forma_recebimento: dadosRenovacao.forma_recebimento ?? 'recorrente',
        p_ja_recebido:       jaRecebido,
        p_forma_pagamento:   jaRecebido ? dadosRenovacao.forma_pagamento : null,
        p_data_pagamento:    jaRecebido ? dadosRenovacao.data_pagamento : null,
        // ILU-127: só vão quando informados (aluno com um plano só não muda nada).
        ...(dadosRenovacao.plano_aluno_id ? { p_plano_aluno_id: dadosRenovacao.plano_aluno_id } : {}),
        ...(dadosRenovacao.novo_plano ? { p_novo_plano: true } : {}),
      });

      if (error) throw error;

      const resultado = {
        sucesso: true,
        mensalidade_id: data?.mensalidade_id,
        pago: !!data?.pago,
        plano_aluno_id: data?.plano_aluno_id,
      };

      // Mesmo padrão não-bloqueante de financeiroService.confirmarPagamento:
      // a renovação/pagamento nunca é desfeita por falha no repasse.
      if (resultado.pago) {
        try {
          const repasse = await gerarRepassesDaMensalidade(resultado.mensalidade_id);
          const avisosRepasse = [repasse?.aviso, ...(repasse?.avisos ?? [])].filter(Boolean);
          return { ...resultado, avisosRepasse };
        } catch (repasseError) {
          console.warn('[alunosService.renovarPlano] Repasse não gerado automaticamente.', repasseError);
          return { ...resultado, avisoRepasse: 'Repasse do professor não gerado automaticamente. Verifique na aba "Reprocessar" das Comissões.' };
        }
      }

      return resultado;
    } catch (error) {
      console.error('[alunosService.renovarPlano]', error);
      throw error;
    }
  },

  // ─────────────────────────────────────────────────────────────
  // ILU-8: resumo de frequência do aluno (aulas previstas x feitas,
  // faltas, reposições feitas/pendentes) para o período do plano vigente.
  // ─────────────────────────────────────────────────────────────

  async buscarResumoFrequencia(alunoId, planoAlunoId) {
    const { data, error } = await supabase
      .rpc('fn_resumo_frequencia_aluno', {
        p_aluno_id: alunoId,
        ...(planoAlunoId ? { p_plano_aluno_id: planoAlunoId } : {}),
      })
      .single();

    if (error) throw error;
    return data;
  },

  // Faltas (sem ou com aviso) do aluno, dentro do período do plano de cada falta (com um só plano válido, o período desse plano),
  // que ainda não têm uma reposição vinculada. Usado para popular o seletor
  // "é reposição de qual falta" ao marcar presença numa aula avulsa.
  async listarFaltasPendentesReposicao(alunoId) {
    const [planos, vinculos] = await Promise.all([
      this.listarPlanosDoAluno(alunoId),
      this.listarModalidadesLigadas(alunoId),
    ]);
    const validos = planosValidos(planos, hojeBrasilia());

    let inicio;
    let fim;
    let periodos = null;
    if (validos.length > 1) {
      // ILU-127: um período por plano; a busca cobre todos e o filtro por plano
      // tira as faltas que caem fora do período do plano da modalidade.
      const resumos = await Promise.all(validos.map((p) => this.buscarResumoFrequencia(alunoId, p.id)));
      periodos = new Map();
      validos.forEach((p, i) => {
        if (resumos[i]?.periodo_inicio) {
          periodos.set(p.id, { inicio: resumos[i].periodo_inicio, fim: resumos[i].periodo_fim });
        }
      });
      const lista = [...periodos.values()];
      if (lista.length === 0) return [];
      inicio = lista.map((x) => x.inicio).reduce((a, b) => (a < b ? a : b));
      fim = lista.map((x) => x.fim).reduce((a, b) => (a > b ? a : b));
    } else {
      const resumo = await this.buscarResumoFrequencia(alunoId, validos[0]?.id);
      if (!resumo?.periodo_inicio) return [];
      inicio = resumo.periodo_inicio;
      fim = resumo.periodo_fim;
    }

    const { data: faltasBrutas, error } = await supabase
      .from('presencas')
      .select('id, data_aula, status, cancelado_motivo, agenda ( atividade, modalidade_id )')
      .eq('aluno_id', alunoId)
      .in('status', ['falta', 'cancelado'])
      .gte('data_aula', inicio)
      .lte('data_aula', fim)
      .order('data_aula', { ascending: false });

    if (error) throw error;
    const faltas = periodos
      ? faltasPendentesPorPlano(faltasBrutas, periodos, vinculos, validos[0].id)
      : faltasBrutas;

    // ILU-114: reserva cancelada pela pausa não foi falta: os dias já voltam na
    // retomada, e não há o que repor.
    const faltasReais = (faltas ?? []).filter(f => f.cancelado_motivo !== MOTIVO_CANCELAMENTO_PAUSA);

    const { data: reposicoesExistentes, error: errRep } = await supabase
      .from('presencas')
      .select('reposicao_de_id')
      .not('reposicao_de_id', 'is', null)
      .in('reposicao_de_id', faltasReais.map(f => f.id));

    if (errRep) throw errRep;

    const jaRepostaIds = new Set((reposicoesExistentes ?? []).map(r => r.reposicao_de_id));
    return faltasReais.filter(f => !jaRepostaIds.has(f.id));
  },

  // ─────────────────────────────────────────────────────────────
  // ILU-114: pausa do plano. As regras ficam no servidor: quem pode, datas
  // válidas, quais cobranças podem sair e os dias devolvidos na volta.
  // ─────────────────────────────────────────────────────────────

  async pausarPlano(alunoId, dados) {
    try {
      const { data, error } = await supabase.rpc('pausar_plano_aluno', {
        p_aluno_id:            alunoId,
        p_data_inicio:         dados.data_inicio,
        p_data_prevista_volta: dados.data_prevista_volta,
        p_motivo:              dados.motivo,
        p_cobrancas_remover:   dados.cobrancas_remover ?? [],
        ...(dados.plano_aluno_id ? { p_plano_aluno_id: dados.plano_aluno_id } : {}),
      });
      if (error) throw error;
      return data;
    } catch (error) {
      console.error('[alunosService.pausarPlano]', error);
      throw error;
    }
  },

  async retomarPlano(alunoId, dados) {
    try {
      const { data, error } = await supabase.rpc('retomar_plano_aluno', {
        p_aluno_id:          alunoId,
        p_data_retorno:      dados.data_retorno,
        p_cobrancas_remover: dados.cobrancas_remover ?? [],
        ...(dados.plano_aluno_id ? { p_plano_aluno_id: dados.plano_aluno_id } : {}),
      });
      if (error) throw error;
      return data;
    } catch (error) {
      console.error('[alunosService.retomarPlano]', error);
      throw error;
    }
  },

  async ajustarPrevisaoPausa(alunoId, dataPrevista, planoAlunoId) {
    const { data, error } = await supabase.rpc('ajustar_previsao_pausa', {
      p_aluno_id:            alunoId,
      p_data_prevista_volta: dataPrevista,
      ...(planoAlunoId ? { p_plano_aluno_id: planoAlunoId } : {}),
    });
    if (error) throw error;
    return data;
  },

  async listarPausas(alunoId) {
    const { data, error } = await supabase
      .from('pausas_plano')
      .select('*')
      .eq('aluno_id', alunoId)
      .order('data_inicio', { ascending: false });

    if (error) throw error;
    return data;
  },

  // ─────────────────────────────────────────────────────────────
  // ILU-127: vários planos por aluno. Cada plano é uma linha de
  // `planos_aluno`; as modalidades ligam-se a um plano.
  // ─────────────────────────────────────────────────────────────

  async listarPlanosDoAluno(alunoId) {
    const { data, error } = await supabase
      .from('planos_aluno')
      .select('id, plano_id, data_inicio, data_fim, pausado_desde, encerrado_em, encerramento_efetivado, created_at, planos(nome, regras_acesso, is_plano_livre, preco, duracao_meses)')
      .eq('aluno_id', alunoId)
      .order('created_at', { ascending: true })
      .order('id', { ascending: true });
    if (error) throw error;
    return data ?? [];
  },

  async listarPlanosDeAlunos(alunoIds) {
    if (!alunoIds?.length) return [];
    const { data, error } = await supabase
      .from('planos_aluno')
      .select('id, aluno_id, plano_id, data_inicio, data_fim, pausado_desde, encerrado_em, encerramento_efetivado, created_at, planos(nome, regras_acesso, is_plano_livre, preco, duracao_meses)')
      .in('aluno_id', alunoIds)
      .order('created_at', { ascending: true })
      .order('id', { ascending: true });
    if (error) throw error;
    return data ?? [];
  },

  async listarModalidadesLigadas(alunoId) {
    const { data, error } = await supabase
      .from('alunos_modalidades')
      .select('modalidade_id, vezes, plano_aluno_id')
      .eq('aluno_id', alunoId);
    if (error) throw error;
    return data ?? [];
  },

  async salvarModalidades(alunoId, itens) {
    const { error } = await supabase.rpc('salvar_modalidades_aluno', {
      p_aluno_id: alunoId,
      p_itens: itens,
    });
    if (error) throw error;
  },

  async encerrarPlano(planoAlunoId) {
    const { data, error } = await supabase.rpc('encerrar_plano_aluno', { p_plano_aluno_id: planoAlunoId });
    if (error) throw error;
    return data;
  },

  async desfazerEncerramento(planoAlunoId) {
    const { data, error } = await supabase.rpc('desfazer_encerramento_plano', { p_plano_aluno_id: planoAlunoId });
    if (error) throw error;
    return data;
  },

  async recalcularPlanoAluno(planoAlunoId) {
    const { data, error } = await supabase.rpc('recalcular_plano_aluno', { p_plano_aluno_id: planoAlunoId });
    if (error) throw error;
    return data;
  },

  /**
   * Cadastro do primeiro plano + modalidades. Idempotente: se um passo
   * anterior já criou o plano (ex.: salvar falhou e o usuário tenta de novo),
   * usa o primeiro plano do aluno (ordem created_at, id) sem nova cobrança.
   *
   * @param {number} alunoId
   * @param {{ plano_id, data_inicio, data_fim, valor_pago, forma_recebimento, modalidades: Object<string, number> }} dados
   * @returns {Promise<{ plano_aluno_id: string, mensalidade_id: number|null }>}
   */
  async criarPrimeiroPlano(alunoId, dados) {
    try {
      const existentes = await this.listarPlanosDoAluno(alunoId);
      let planoAlunoId;
      let mensalidadeId = null;

      if (existentes.length > 0) {
        planoAlunoId = existentes[0].id;
      } else {
        const r = await this.renovarPlano(alunoId, {
          plano_id: dados.plano_id,
          data_inicio: dados.data_inicio,
          data_fim: dados.data_fim,
          valor_pago: dados.valor_pago,
          forma_recebimento: dados.forma_recebimento,
          novo_plano: true,
        });
        planoAlunoId = r.plano_aluno_id;
        mensalidadeId = r.mensalidade_id ?? null;
      }

      const mapa = Object.fromEntries(Object.keys(dados.modalidades || {}).map((id) => [id, planoAlunoId]));
      const itens = montarItensModalidades(dados.modalidades, mapa);
      // Plano recém-criado não tem vínculos a limpar: sem modalidades, nada a salvar.
      if (itens.length > 0) await this.salvarModalidades(alunoId, itens);

      return { plano_aluno_id: planoAlunoId, mensalidade_id: mensalidadeId };
    } catch (error) {
      console.error('[alunosService.criarPrimeiroPlano]', error);
      throw error;
    }
  },

  // ─────────────────────────────────────────────────────────────
  // ILU-11: marca/desmarca um aluno como bolsista (matriculado, mas
  // não paga mensalidade), independente do plano que ele tiver.
  //
  // Ao ATIVAR (bolsista = true):
  //   1) seta alunos.bolsista = true;
  //   2) zera IMEDIATAMENTE todas as mensalidades em aberto
  //      (pendente/atrasado) do aluno — valor_pago = 0, status = 'pago',
  //      forma_pagamento = 'bolsa' — independente do valor do plano
  //      vinculado. Não dispara geração de repasse (comissão), já que
  //      não há pagamento real associado.
  //
  // Ao DESATIVAR (bolsista = false):
  //   apenas remove a flag. Não recria cobranças; as próximas são
  //   lançadas à mão pela gestão.
  //
  // @param {string} alunoId
  // @param {boolean} bolsista
  // @returns {{ aluno: object, mensalidadesZeradas: number }}
  // ─────────────────────────────────────────────────────────────
  async definirBolsista(alunoId, bolsista) {
    try {
      const { data: aluno, error: errUpdate } = await supabase
        .from('alunos')
        .update({ bolsista: !!bolsista })
        .eq('id', alunoId)
        .select()
        .single();

      if (errUpdate) throw errUpdate;

      let mensalidadesZeradas = 0;

      if (bolsista) {
        const { data: zeradas, error: errZerar } = await supabase
          .from('mensalidades')
          .update({
            valor_pago: 0,
            status: 'pago',
            forma_pagamento: 'bolsa',
            // ILU-19: hojeBrasilia() em vez de UTC.
            data_pagamento: hojeBrasilia(),
          })
          .eq('aluno_id', alunoId)
          .in('status', ['pendente', 'atrasado'])
          .select('id');

        if (errZerar) throw errZerar;
        mensalidadesZeradas = zeradas?.length ?? 0;
      }

      return { aluno, mensalidadesZeradas };
    } catch (error) {
      console.error('[alunosService.definirBolsista]', error);
      throw error;
    }
  },

  // ILU-76: cria o login do app para um aluno já cadastrado. O servidor
  // vincula o login ao aluno e marca primeiro_acesso; a senha provisória só
  // existe nesta resposta (mostrar uma única vez ao admin).
  async criarAcessoApp(alunoId) {
    return invocarCriarUsuario({ acao: 'criar', aluno_id: alunoId });
  },

  // ILU-76/ILU-77: gera uma nova senha provisória para quem já tem login — a
  // senha anterior deixa de valer e as sessões abertas do aluno são derrubadas.
  async gerarNovaSenhaApp(alunoId) {
    return invocarCriarUsuario({ acao: 'resetar_senha', aluno_id: alunoId });
  },
};