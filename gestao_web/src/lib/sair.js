import { supabase } from './supabase';

// ILU-101: o botão "Sair" desconecta só este aparelho. O `signOut()` sem
// argumento do supabase-js v2 usa o escopo global e derrubava a conta em
// todos os aparelhos (sair no computador desconectava o celular). O kick-out
// de conta desativada/sem perfil (AuthProvider) continua global de propósito.
export function sairDesteAparelho() {
  return supabase.auth.signOut({ scope: 'local' });
}
