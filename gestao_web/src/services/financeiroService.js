import { supabase } from '../lib/supabase';
import { gerarRepassesDaMensalidade } from './repasseService';
import { hojeBrasilia } from '../lib/utils';
import { ErroLancamento } from '../lib/mensalidades';

const SELECT_MENSALIDADE = `
      *,
      alunos (nome_completo),
      planos (nome, preco, is_plano_livre),
      plano_aluno:plano_aluno_id (id, data_inicio, planos (nome)),
      modalidades:modalidade_id (id, nome)
    `;

const TIPOS_SEM_REPASSE = ['produto', 'evento'];

// 'AAAA-MM-DD' + n dias, sem fuso.
function somarDias(data, dias) {
  const [a, m, d] = String(data).slice(0, 10).split('-').map(Number);
  return new Date(Date.UTC(a, m - 1, d + dias)).toISOString().slice(0, 10);
}

// Mensagem real da falha do repasse, sem o ponto final (o aviso continua a frase).
function motivoDaFalha(erro) {
  return String(erro?.message || erro || 'erro desconhecido').replace(/[.\s]+$/, '');
}

/**
 * ILU-125: "este pagamento cobre o ciclo inteiro". Liga a cobrança ao ciclo
 * como integral antes de gerar os repasses, para a apuração contar os meses
 * do ciclo. Nunca desfaz o pagamento: a falha vira aviso. Sem ciclo
 * escolhido, não faz nada (devolve null).
 */
async function ligarAoCicloEscolhido(mensalidadeId, cicloId) {
  if (!cicloId) return null;
  try {
    const ciclo = await financeiroService.ligarPagamentoAoCiclo(mensalidadeId, cicloId);
    const removidas = Number(ciclo?.cobrancas_removidas) || 0;
    return {
      ciclo,
      avisos: removidas > 0
        ? [`${removidas} mensalidade(s) em aberto que o ciclo já cobre foram removidas.`]
        : [],
    };
  } catch (erro) {
    console.warn('[financeiroService] Pagamento não ligado ao ciclo.', erro);
    return {
      ciclo: null,
      avisos: [`O pagamento foi salvo, mas não foi ligado ao ciclo (${motivoDaFalha(erro)}): ele conta só para o mês do vencimento.`],
    };
  }
}

// Junta o resultado da ligação ao ciclo (se houve) ao da geração de repasses.
function comLigacaoAoCiclo(resultado, ligacao) {
  if (!ligacao) return resultado;
  return {
    ...resultado,
    ciclo: ligacao.ciclo,
    avisos: [...(resultado?.avisos ?? []), ...ligacao.avisos],
  };
}

export const financeiroService = {
  /**
   * Lançamentos do mês [inicio, fim] da tela Financeiro: os pagos entram no
   * mês em que foram pagos (data_pagamento) e os em aberto no mês do
   * vencimento. Pagos antigos sem data de pagamento ficam no vencimento.
   */
  async listarMensalidades(inicio, fim) {
  const { data, error } = await supabase
    .from('mensalidades')
    .select(SELECT_MENSALIDADE)
    .or([
      `and(status.eq.pago,data_pagamento.gte.${inicio},data_pagamento.lte.${fim})`,
      `and(status.eq.pago,data_pagamento.is.null,data_vencimento.gte.${inicio},data_vencimento.lte.${fim})`,
      `and(status.neq.pago,data_vencimento.gte.${inicio},data_vencimento.lte.${fim})`,
    ].join(','))
    .order('data_vencimento', { ascending: true });

  if (error) throw error;
  return data;
},

/**
 * Retorna as modalidades vinculadas a um aluno (para popular o select de
 * referência). Usa os vínculos de `alunos_modalidades`, não a lista
 * completa da escola — só o que o aluno realmente está matriculado.
 */
async listarModalidadesDoAluno(alunoId) {
  if (!alunoId) return [];
  const { data: ligadas, error: errAluno } = await supabase
    .from('alunos_modalidades')
    .select('modalidade_id')
    .eq('aluno_id', alunoId);
  if (errAluno) throw errAluno;

  const ids = [...new Set((ligadas ?? []).map((l) => l.modalidade_id))];
  if (ids.length === 0) return [];

  const { data: mods, error: errMods } = await supabase
    .from('modalidades')
    .select('id, nome')
    .in('id', ids)
    .order('nome');
  if (errMods) throw errMods;
  return mods ?? [];
},

  /** Todas as cobranças do aluno (qualquer data), da mais recente para a mais antiga. */
  async listarMensalidadesDoAluno(alunoId) {
    const { data, error } = await supabase
      .from('mensalidades')
      .select(SELECT_MENSALIDADE)
      .eq('aluno_id', alunoId)
      .order('data_vencimento', { ascending: false });
    if (error) throw error;
    return data;
  },

  /**
   * Atualiza campos de um lançamento; o payload vem de `montarPayloadEdicao`.
   * `paga` é o status que a tela viu: só grava se a linha continua assim
   * (paga, ou em aberto). Se ela foi recebida ou revertida em outra tela, o
   * payload montado para o outro status não é gravado.
   */
  async atualizarLancamento(id, payload, paga) {
    let query = supabase.from('mensalidades').update(payload).eq('id', id);
    query = paga ? query.eq('status', 'pago') : query.in('status', ['pendente', 'atrasado']);
    const { data: atualizadas, error } = await query.select('id');
    if (error) throw error;
    if (!atualizadas?.length) {
      throw new ErroLancamento('Este lançamento mudou em outra tela. Atualize a tela e tente de novo.');
    }
  },

  async listarComissoesDaMensalidade(mensalidadeId) {
    const { data, error } = await supabase.rpc('listar_comissoes_da_mensalidade', {
      p_mensalidade_id: mensalidadeId,
    });
    if (error) throw error;
    return data ?? [];
  },

  async reverterPagamento(mensalidadeId, comissoesARemover = []) {
    const { data, error } = await supabase.rpc('reverter_pagamento_mensalidade', {
      p_mensalidade_id: mensalidadeId,
      p_comissoes_a_remover: comissoesARemover,
    });
    if (error) throw error;
    return data;
  },

  async excluirLancamento(mensalidadeId, comissoesARemover = []) {
    const { data, error } = await supabase.rpc('excluir_mensalidade', {
      p_mensalidade_id: mensalidadeId,
      p_comissoes_a_remover: comissoesARemover,
    });
    if (error) throw error;
    return data;
  },

  async adicionarPagamentoManual(dados) {
    const status = dados.status || 'pago';
    const emAberto = status === 'pendente';

    if (emAberto) {
      if (!dados.aluno_id) {
        throw new ErroLancamento('Cobrança em aberto precisa de um aluno cadastrado.');
      }
      if (!(Number(dados.valor_esperado) > 0)) {
        throw new ErroLancamento('Informe o valor a receber.');
      }
    }

    const payload = {
      aluno_id: dados.aluno_id ? dados.aluno_id : null,
      nome_visitante: dados.nome_visitante ? dados.nome_visitante : null,
      plano_id: dados.plano_id ? dados.plano_id : null,
      professor_id: dados.professor_id ? dados.professor_id : null,
      modalidade_nome: dados.modalidade_nome ? dados.modalidade_nome : null,
      modalidade_id: dados.tipo_aula === 'regular' ? (dados.modalidade_id || null) : null,

      tipo_aula: dados.tipo_aula,
      valor_pago: emAberto ? null : Number(dados.valor_pago),
      status,

      forma_pagamento: emAberto ? null : dados.forma_pagamento,

      data_vencimento: dados.data_vencimento,
      data_pagamento: status === 'pago' ? (dados.data_pagamento ?? dados.data_vencimento) : null,
    };
    if (emAberto) payload.valor_esperado = Number(dados.valor_esperado);
    // ILU-127: a cobrança de plano pertence a um plano do aluno.
    if (['regular', 'plano_livre'].includes(dados.tipo_aula)) {
      payload.plano_aluno_id = dados.plano_aluno_id || null;
    }

    const { data, error } = await supabase
      .from('mensalidades')
      .insert([payload])
      .select()
      .single();

    if (error) {
      console.error("Erro detalhado do Supabase:", error);
      throw error;
    }

    // ILU-125: "cobre o ciclo inteiro" — liga antes de gerar os repasses.
    // Em aberto também: quando for recebida, ela já é a integral do ciclo.
    const ligacao = ['regular', 'plano_livre'].includes(dados.tipo_aula)
      ? await ligarAoCicloEscolhido(data.id, dados.ciclo_id)
      : null;
    const avisosCiclo = ligacao?.avisos ?? [];
    const extrasCiclo = ligacao ? { _ciclo: ligacao.ciclo } : {};

    // Venda de produto e evento não remuneram professor — não há repasse a
    // calcular (gerar-repasses não tem regra para esses tipos).
    if (status === 'pago' && !TIPOS_SEM_REPASSE.includes(dados.tipo_aula)) {
      try {
        const resultado = await gerarRepassesDaMensalidade(data.id);
        const avisos = [resultado?.aviso, ...(resultado?.avisos ?? []), ...avisosCiclo].filter(Boolean);
        return { ...data, _avisosRepasse: avisos, ...extrasCiclo };
      } catch (repasseError) {
        // Pagamento salvo com sucesso; apenas o repasse falhou.
        // Sinaliza ao chamador sem lançar exceção (não reverter o pagamento).
        console.warn('[financeiroService] Repasse não gerado automaticamente.', repasseError);
        const avisoRepasse = `Pagamento registrado, mas o repasse não pôde ser gerado: ${motivoDaFalha(repasseError)}. Verifique na aba "Reprocessar".`;
        return ligacao
          ? { ...data, _avisosRepasse: [avisoRepasse, ...avisosCiclo], ...extrasCiclo }
          : { ...data, _avisoRepasse: avisoRepasse };
      }
    }
    return ligacao ? { ...data, _avisosRepasse: avisosCiclo, ...extrasCiclo } : data;
  },

  /**
   * REP-09 FIX (auditoria 2026-07): antes, a chamada a
   * `gerarRepassesDaMensalidade(id)` não tinha try/catch. Se a Edge
   * Function falhasse (timeout, erro 500, config ausente, etc.), a
   * exceção subia depois que a mensalidade JÁ havia sido marcada como
   * 'pago' no banco — o operador via um erro genérico na tela
   * ("Erro ao processar pagamento"), mas o pagamento tinha sido
   * confirmado mesmo assim, deixando o repasse pendente sem qualquer
   * sinalização visível. Agora seguimos o mesmo padrão não-bloqueante
   * já usado em `adicionarPagamentoManual`: o pagamento nunca é
   * revertido por causa de uma falha no repasse, e o aviso é sempre
   * retornado ao chamador (em vez de lançado como exceção) para que a
   * UI possa exibi-lo claramente.
   */
  async confirmarPagamento(id, dados) {
  const payload = {
    status: 'pago',
    valor_pago: dados.valor_pago,
    forma_pagamento: dados.forma_pagamento,
    tipo_aula: dados.tipo_aula || 'regular',
    professor_id: dados.professor_id || null,
    modalidade_nome: dados.modalidade_nome || null,
    // NOVO: referência explícita da modalidade quando tipo_aula === 'regular'
    // e o pagamento cobre só uma delas. Nulo preserva o rateio de sempre.
    modalidade_id: dados.tipo_aula === 'regular' ? (dados.modalidade_id || null) : null,
    // ILU-19: `hojeBrasilia()` em vez de UTC — perto da meia-noite em
    // Brasília, `toISOString()` já rendia o dia seguinte.
    data_pagamento: dados.data_pagamento || hojeBrasilia(),
  };

    // Só confirma linha ainda em aberto: se outra aba já pagou, não sobrescreve.
    const { data: atualizadas, error } = await supabase
      .from('mensalidades')
      .update(payload)
      .eq('id', id)
      .in('status', ['pendente', 'atrasado'])
      .select('id');
    if (error) throw error;
    if (!atualizadas?.length) {
      throw new ErroLancamento('Este lançamento já está pago. Atualize a tela para ver a situação atual.');
    }

    // ILU-125: "cobre o ciclo inteiro" — liga antes de gerar os repasses.
    const ligacao = ['regular', 'plano_livre'].includes(payload.tipo_aula)
      ? await ligarAoCicloEscolhido(id, dados.ciclo_id)
      : null;

    // Produto e evento não remuneram professor.
    if (TIPOS_SEM_REPASSE.includes(dados.tipo_aula)) {
      return { ok: true, resultado: { gerados: 0, itens: [], avisos: [] } };
    }

    // Comissão mantida na reversão de um pagamento anterior: não gera outra.
    // Só conta a que tem valor (ILU-124): uma de R$ 0,00 não paga nada ao
    // professor, e a geração abaixo a apaga e grava a comissão de verdade.
    const { data: comissoesLigadas, error: errComissoes } = await supabase
      .from('repasses_lancamentos')
      .select('id')
      .eq('mensalidade_id', id)
      .gt('valor', 0)
      .limit(1);
    if (errComissoes) {
      // O pagamento já foi gravado: não lança, avisa (mesmo padrão do REP-09).
      console.warn('[financeiroService.confirmarPagamento] Não foi possível verificar as comissões.', errComissoes);
      return {
        ok: true,
        resultado: comLigacaoAoCiclo({
          gerados: 0,
          itens: [],
          avisos: [],
          aviso: 'Pagamento confirmado, mas não foi possível verificar as comissões. Verifique na aba "Reprocessar".',
        }, ligacao),
      };
    }
    // Só avulsa/experimental reaproveitam a comissão mantida; regular e plano
    // livre sempre passam pela apuração, que não duplica.
    if (comissoesLigadas?.length && ['avulsa', 'experimental'].includes(dados.tipo_aula)) {
      return {
        ok: true,
        resultado: {
          gerados: 0,
          itens: [],
          avisos: ['A comissão mantida na reversão foi reaproveitada; nenhuma comissão nova foi gerada.'],
        },
      };
    }

    try {
      const resultado = await gerarRepassesDaMensalidade(id);
      return { ok: true, resultado: comLigacaoAoCiclo(resultado, ligacao) };
    } catch (repasseError) {
      console.warn('[financeiroService.confirmarPagamento] Repasse não gerado automaticamente.', repasseError);
      return {
        ok: true,
        resultado: comLigacaoAoCiclo({
          aviso: `Pagamento confirmado, mas o repasse não pôde ser gerado: ${motivoDaFalha(repasseError)}. Verifique na aba "Reprocessar".`,
          gerados: 0,
        }, ligacao),
      };
    }
  },

  /**
   * ILU-70: cobranças de plano em aberto do aluno com vencimento dentro do
   * período — mesmo critério que matricular_aluno / renovar_plano_aluno
   * usam para limpar as mensais que um ciclo à vista já cobre. Usado ao
   * editar um ciclo existente para à vista, onde a limpeza não é automática
   * (a própria cobrança integral do ciclo pode estar legitimamente
   * pendente), então o admin escolhe o que remover.
   */
  async listarCobrancasPlanoEmAberto(alunoId, inicio, fim, planoAlunoId) {
    let query = supabase
      .from('mensalidades')
      .select('id, data_vencimento, status, descricao, valor_esperado, planos(preco)')
      .eq('aluno_id', alunoId)
      .in('status', ['pendente', 'atrasado'])
      .in('tipo_aula', ['regular', 'plano_livre'])
      .gte('data_vencimento', inicio)
      .lte('data_vencimento', fim)
      .order('data_vencimento', { ascending: true });
    if (planoAlunoId) query = query.eq('plano_aluno_id', planoAlunoId);
    const { data, error } = await query;
    if (error) throw error;
    return data || [];
  },

  /**
   * Cobranças de plano em aberto do aluno, da mais recente para a mais
   * antiga. Usado em "Novo Lançamento": um pagamento de mensalidade deve
   * quitar a cobrança que a renovação/cadastro já criou, em vez de lançar
   * outra ao lado dela (que deixava a original atrasada para sempre, ou era
   * recusada pelo índice único aluno + plano + vencimento).
   */
  async listarCobrancasEmAbertoDoAluno(alunoId, planoAlunoId) {
    let query = supabase
      .from('mensalidades')
      .select('id, data_vencimento, status, descricao, tipo_aula, valor_esperado, valor_pago, planos(nome, preco)')
      .eq('aluno_id', alunoId)
      .in('status', ['pendente', 'atrasado'])
      .in('tipo_aula', ['regular', 'plano_livre'])
      .order('data_vencimento', { ascending: false });
    // Vários planos: só as cobranças do plano escolhido.
    if (planoAlunoId) query = query.eq('plano_aluno_id', planoAlunoId);
    const { data, error } = await query;
    if (error) throw error;
    return data || [];
  },

  /**
   * ILU-70: remove as cobranças selecionadas, mas só as que continuam em
   * aberto — uma que tenha sido paga entre abrir o modal e salvar é
   * preservada. Retorna quantas foram de fato removidas.
   */
  /**
   * ILU-125: o ciclo do aluno em que cai uma mensalidade com este vencimento
   * (de 15 dias antes do início até o fim, a mesma janela do banco), o mais
   * recente. É ele que o "cobre o ciclo inteiro" do recebimento liga.
   */
  async buscarCicloDoVencimento(alunoId, vencimento, planoAlunoId) {
    if (!alunoId || !vencimento) return null;
    let query = supabase
      .from('historico_planos')
      .select('id, data_inicio, data_fim, status, forma_recebimento, cobranca_integral_id, valor_pago, planos(nome, preco)')
      .eq('aluno_id', alunoId)
      .in('status', ['ativo', 'agendado', 'finalizado'])
      .lte('data_inicio', somarDias(vencimento, 15))
      .gte('data_fim', vencimento)
      .order('data_inicio', { ascending: false })
      .limit(1);
    if (planoAlunoId) query = query.eq('plano_aluno_id', planoAlunoId);
    const { data, error } = await query;
    if (error) throw error;
    return data?.[0] ?? null;
  },

  /** ILU-125: liga a cobrança ao ciclo como integral (RPC ligar_pagamento_ao_ciclo). */
  async ligarPagamentoAoCiclo(mensalidadeId, historicoId) {
    const { data, error } = await supabase.rpc('ligar_pagamento_ao_ciclo', {
      p_mensalidade_id: mensalidadeId,
      p_historico_id: historicoId,
    });
    if (error) throw error;
    return data;
  },

  /** Meses de plano recorrente sem mensalidade lançada, de todos ou de um aluno. */
  async listarARegistrar(alunoId = null) {
    const { data, error } = await supabase.rpc('listar_mensalidades_a_registrar', {
      p_aluno_id: alunoId ? Number(alunoId) : null,
    });
    if (error) throw error;
    return data ?? [];
  },

  async dispensarMes(planoAlunoId, competencia, motivo) {
    const { error } = await supabase.rpc('dispensar_mensalidade', {
      p_plano_aluno_id: planoAlunoId, p_competencia: competencia, p_motivo: motivo,
    });
    if (error) throw error;
  },

  async desfazerDispensa(planoAlunoId, competencia) {
    const { error } = await supabase.rpc('desfazer_dispensa_mensalidade', {
      p_plano_aluno_id: planoAlunoId, p_competencia: competencia,
    });
    if (error) throw error;
  },

  /** Aluno e plano de cada cobrança de plano em aberto já vencida. */
  async listarPlanosAtrasados(hoje) {
    const { data, error } = await supabase
      .from('mensalidades')
      .select('aluno_id, plano_aluno_id')
      .in('tipo_aula', ['regular', 'plano_livre'])
      .in('status', ['pendente', 'atrasado'])
      .lt('data_vencimento', hoje);
    if (error) throw error;
    return data ?? [];
  },

  async excluirCobrancasEmAberto(ids) {
    if (!ids?.length) return 0;
    const { data, error } = await supabase
      .from('mensalidades')
      .delete()
      .in('id', ids)
      .in('status', ['pendente', 'atrasado'])
      .select('id');
    if (error) throw error;
    return data?.length ?? 0;
  },
};