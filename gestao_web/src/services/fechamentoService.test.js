import { describe, it, expect, vi, beforeEach } from 'vitest';
import { criarQueryMock } from '../test/criarQueryMock';

vi.mock('../lib/supabase', () => ({ supabase: { from: vi.fn(), rpc: vi.fn() } }));

import { supabase } from '../lib/supabase';
import { fechamentoService } from './fechamentoService';

describe('fechamentoService', () => {
  beforeEach(() => vi.clearAllMocks());

  it('listar filtra por data_fim >= desde e ordena por data_inicio', async () => {
    const { query, chamadas } = criarQueryMock({ data: [{ id: 1 }], error: null });
    supabase.from.mockReturnValue(query);
    const r = await fechamentoService.listar('2026-11-01');
    expect(supabase.from).toHaveBeenCalledWith('agenda_fechamentos');
    expect(chamadas).toContainEqual(['gte', 'data_fim', '2026-11-01']);
    expect(chamadas).toContainEqual(['order', 'data_inicio', { ascending: true }]);
    expect(r).toEqual([{ id: 1 }]);
  });

  it('listar sobe o erro do Supabase', async () => {
    const erro = new Error('falhou');
    supabase.from.mockReturnValue(criarQueryMock({ data: null, error: erro }).query);
    await expect(fechamentoService.listar('2026-11-01')).rejects.toBe(erro);
  });

  it('criar converte horas vazias em null e usa origem manual', async () => {
    supabase.rpc.mockResolvedValue({ data: { id: 5 }, error: null });
    await fechamentoService.criar({
      dataInicio: '2026-12-24', dataFim: '2026-12-26', horaInicio: '', horaFim: '', motivo: 'Natal',
    });
    expect(supabase.rpc).toHaveBeenCalledWith('criar_fechamento', {
      p_data_inicio: '2026-12-24', p_data_fim: '2026-12-26',
      p_hora_inicio: null, p_hora_fim: null, p_motivo: 'Natal', p_origem: 'manual',
    });
  });

  it('previa chama previa_fechamento', async () => {
    supabase.rpc.mockResolvedValue({ data: [], error: null });
    await fechamentoService.previa({ dataInicio: '2026-12-24', dataFim: '2026-12-24', horaInicio: '18:00', horaFim: '19:00' });
    expect(supabase.rpc).toHaveBeenCalledWith('previa_fechamento', {
      p_data_inicio: '2026-12-24', p_data_fim: '2026-12-24', p_hora_inicio: '18:00', p_hora_fim: '19:00',
    });
  });

  it('reabrir chama reabrir_fechamento com p_id', async () => {
    supabase.rpc.mockResolvedValue({ data: null, error: null });
    await fechamentoService.reabrir(7);
    expect(supabase.rpc).toHaveBeenCalledWith('reabrir_fechamento', { p_id: 7 });
  });

  it('aplicar chama aplicar_fechamento com p_id e devolve as contagens', async () => {
    supabase.rpc.mockResolvedValue({ data: { canceladas: 2, criadas: 1, professores: 1 }, error: null });
    const r = await fechamentoService.aplicar(15);
    expect(supabase.rpc).toHaveBeenCalledWith('aplicar_fechamento', { p_id: 15 });
    expect(r).toEqual({ canceladas: 2, criadas: 1, professores: 1 });
  });

  it('listarComContagens e meusAvisos chamam as rpcs', async () => {
    supabase.rpc.mockResolvedValue({ data: [], error: null });
    await fechamentoService.listarComContagens('2026-11-01');
    expect(supabase.rpc).toHaveBeenCalledWith('listar_fechamentos', { p_desde: '2026-11-01' });
    await fechamentoService.meusAvisos();
    expect(supabase.rpc).toHaveBeenCalledWith('listar_avisos_fechamento_aluno');
  });

  it('erro de rpc sobe', async () => {
    const erro = new Error('sem permissão');
    supabase.rpc.mockResolvedValue({ data: null, error: erro });
    await expect(fechamentoService.reabrir(1)).rejects.toBe(erro);
  });
});
