import React from 'react';
import { useQuery } from '@tanstack/react-query';
import { fechamentoService } from '../../services/fechamentoService';
import { textoAvisoFechamento } from '../../lib/fechamentoAgenda';

// Avisa a aluna dos fechamentos da agenda que desmarcaram aulas dela.
export default function AvisoFechamentoAgenda() {
  const { data: avisos } = useQuery({
    queryKey: ['aluno', 'avisos-fechamento'],
    queryFn: fechamentoService.meusAvisos,
  });

  if (!avisos?.length) return null;

  return (
    <>
      {avisos.map((a) => (
        <div key={a.fechamento_id} className="mb-6 p-4 rounded-2xl border bg-amber-50 border-amber-200 text-amber-800">
          <p className="font-bold text-sm">{textoAvisoFechamento(a)}</p>
        </div>
      ))}
    </>
  );
}
