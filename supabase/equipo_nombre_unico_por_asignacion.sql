-- C.U.13: los equipos son por ASIGNACIÓN, así que el nombre ("Equipo 1", "Equipo 2", ...)
-- debe ser único dentro de la asignación, no dentro de la clase.
-- La restricción original (id_clase, nombre_numero_equipo) impedía crear "Equipo 1"
-- en una segunda asignación de la misma clase:
--   duplicate key value violates unique constraint "equipo_id_clase_nombre_numero_equipo_key"

-- 1) Diagnóstico: restricciones e índices actuales de la tabla equipo
select conname, pg_get_constraintdef(oid) as definicion
from pg_constraint
where conrelid = 'public.equipo'::regclass;

select indexname, indexdef
from pg_indexes
where schemaname = 'public' and tablename = 'equipo';

-- 2) Quitar TODA restricción o índice único que incluya id_clase (sin importar su nombre)
do $$
declare r record;
begin
  for r in
    select c.conname
    from pg_constraint c
    where c.conrelid = 'public.equipo'::regclass
      and c.contype = 'u'
      and pg_get_constraintdef(c.oid) ilike '%id_clase%'
  loop
    execute format('alter table public.equipo drop constraint %I', r.conname);
    raise notice 'Restricción eliminada: %', r.conname;
  end loop;

  for r in
    select i.indexname
    from pg_indexes i
    where i.schemaname = 'public' and i.tablename = 'equipo'
      and i.indexdef ilike 'create unique index%'
      and i.indexdef ilike '%id_clase%'
  loop
    execute format('drop index if exists public.%I', r.indexname);
    raise notice 'Índice eliminado: %', r.indexname;
  end loop;
end $$;

-- 3) Único por asignación y sin distinguir mayúsculas (igual que la validación de equiposService con ilike)
create unique index if not exists equipo_id_asignacion_nombre_unico
  on public.equipo (id_asignacion, lower(trim(nombre_numero_equipo)));

-- 4) Verificación: ya no debe aparecer ninguna restricción/índice único con id_clase
select indexname, indexdef
from pg_indexes
where schemaname = 'public' and tablename = 'equipo';
