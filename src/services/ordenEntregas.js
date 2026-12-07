// Orden de las entregas de una asignación según su numeración (RF017: "Entrega 1", "Entrega 2", ...).
// numero_entrega es texto, así que se extrae el número para no ordenar "Entrega 10" antes de "Entrega 2".
// id_entrega es un UUID y no sirve para ordenar.

export function numeroDeEntrega(entrega) {
  if (entrega?.no_entrega) return Number(entrega.no_entrega);
  const match = String(entrega?.numero_entrega || '').match(/\d+/);
  return match ? Number(match[0]) : Number.MAX_SAFE_INTEGER;
}

export function ordenarEntregas(entregas = []) {
  return [...entregas].sort((a, b) => {
    const diff = numeroDeEntrega(a) - numeroDeEntrega(b);
    if (diff !== 0) return diff;
    // Desempate: fecha y hora límite
    const fa = `${a.fecha_limite || ''}T${a.hora_limite || ''}`;
    const fb = `${b.fecha_limite || ''}T${b.hora_limite || ''}`;
    return fa.localeCompare(fb);
  });
}
