import { describe, it, expect, vi } from 'vitest';

vi.mock('./supabase', () => ({ supabase: { auth: { signOut: vi.fn().mockResolvedValue({ error: null }) } } }));

import { supabase } from './supabase';
import { sairDesteAparelho } from './sair';

describe('sairDesteAparelho (ILU-101)', () => {
  it('encerra só a sessão deste aparelho (escopo local)', async () => {
    await sairDesteAparelho();
    expect(supabase.auth.signOut).toHaveBeenCalledWith({ scope: 'local' });
  });
});
