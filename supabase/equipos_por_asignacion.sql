-- =====================================================================
-- Equipos por ASIGNACIÓN (RF037–RF041)
-- Cada equipo pertenece a una asignación. Se conserva id_clase para las políticas RLS.
-- Ejecutar en Supabase → SQL Editor. La tabla equipo estaba vacía al hacer este cambio.
-- =====================================================================

alter table public.equipo
  add column if not exists id_asignacion uuid
  references public.asignacion (id_asignacion) on delete cascade;

alter table public.equipo alter column id_asignacion set not null;

create index if not exists equipo_id_asignacion_idx on public.equipo (id_asignacion);

-- Nombre de equipo único dentro de la asignación (sin distinguir mayúsculas)
create unique index if not exists equipo_nombre_unico_por_asignacion
  on public.equipo (id_asignacion, lower(nombre_numero_equipo));
