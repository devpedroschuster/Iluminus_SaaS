// Só busca os feriados nacionais na BrasilAPI; quem grava é o fechamentoService.
export const feriadosService = {
  async buscarFeriadosNacionais(ano) {
    const response = await fetch(`https://brasilapi.com.br/api/feriados/v1/${ano}`);
    if (!response.ok) throw new Error('Falha ao buscar os feriados na Brasil API');
    const feriadosApi = await response.json();
    return feriadosApi.map((f) => ({ data: f.date, nome: f.name }));
  },
};
