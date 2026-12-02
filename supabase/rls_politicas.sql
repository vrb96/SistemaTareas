-- =====================================================================
-- Seguridad a nivel de fila (RLS) · Profesor y Alumno
-- Ejecutar en Supabase → SQL Editor (después de cu14_auth.sql y rf009_editar_alumno.sql).
-- Se puede volver a ejecutar: borra las políticas anteriores de estas tablas y las vuelve a crear.
--
-- Reglas:
--   Profesor → todo lo de SUS clases (clase.uid_profesor = su uid).
--   Alumno   → solo lectura de las clases donde tiene inscripción Activa,
--              y lectura/escritura únicamente de SUS envíos y archivos.
--   Sin sesión → nada.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Funciones auxiliares (security definer → evitan recursión entre políticas)
-- ---------------------------------------------------------------------
create or replace function public.es_profesor() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.usuario where uid = auth.uid() and rol = 'Profesor');
$$;

create or replace function public.mi_no_control() returns text
language sql stable security definer set search_path = public as $$
  select no_control from public.usuario where uid = auth.uid() and rol = 'Alumno';
$$;

create or replace function public.es_mi_clase(p_id_clase uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.clase
    where id_clase = p_id_clase and uid_profesor = auth.uid()::text
  );
$$;

create or replace function public.estoy_inscrito(p_id_clase uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.inscripcion_clase
    where id_clase = p_id_clase
      and no_control = public.mi_no_control()
      and estado_inscripcion = 'Activa'
  );
$$;

create or replace function public.clase_de_asignacion(p_id text) returns uuid
language sql stable security definer set search_path = public as $$
  select id_clase from public.asignacion where id_asignacion::text = p_id;
$$;

create or replace function public.clase_de_entrega(p_id text) returns uuid
language sql stable security definer set search_path = public as $$
  select a.id_clase
  from public.entrega e join public.asignacion a on a.id_asignacion = e.id_asignacion
  where e.id_entrega::text = p_id;
$$;

create or replace function public.clase_de_equipo(p_id text) returns uuid
language sql stable security definer set search_path = public as $$
  select id_clase from public.equipo where id_equipo::text = p_id;
$$;

-- El alumno en sesión comparte equipo con p_no_control (para ver nombres de compañeros)
create or replace function public.comparte_equipo(p_no_control text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.integrantes_equipo yo
    join public.integrantes_equipo otro on otro.id_equipo = yo.id_equipo
    where yo.no_control = public.mi_no_control() and otro.no_control = p_no_control
  );
$$;

-- ---------------------------------------------------------------------
-- 2. Borrar políticas anteriores (p. ej. "permitir todo") de las tablas del sistema
-- ---------------------------------------------------------------------
do $$
declare
  p record;
begin
  for p in
    select policyname, tablename from pg_policies
    where schemaname = 'public'
      and tablename in ('clase', 'profesor', 'alumno', 'inscripcion_clase', 'asignacion', 'entrega',
                        'envio', 'comentario_entrega', 'permiso_extension', 'equipo', 'integrantes_equipo')
  loop
    execute format('drop policy %I on public.%I', p.policyname, p.tablename);
  end loop;
end;
$$;

alter table public.clase               enable row level security;
alter table public.profesor            enable row level security;
alter table public.alumno              enable row level security;
alter table public.inscripcion_clase   enable row level security;
alter table public.asignacion          enable row level security;
alter table public.entrega             enable row level security;
alter table public.envio               enable row level security;
alter table public.comentario_entrega  enable row level security;
alter table public.permiso_extension   enable row level security;
alter table public.equipo              enable row level security;
alter table public.integrantes_equipo  enable row level security;

-- ---------------------------------------------------------------------
-- 3. Políticas
-- ---------------------------------------------------------------------

-- CLASE
create policy clase_profesor on public.clase for all to authenticated
  using (uid_profesor = auth.uid()::text)
  with check (uid_profesor = auth.uid()::text);
create policy clase_alumno_lee on public.clase for select to authenticated
  using (public.estoy_inscrito(id_clase));

-- PROFESOR (el alumno ve el nombre del profesor de sus clases)
create policy profesor_lee on public.profesor for select to authenticated using (true);
create policy profesor_edita_propio on public.profesor for update to authenticated
  using (uid = auth.uid()::text) with check (uid = auth.uid()::text);

-- ALUMNO (el profesor necesita buscar números de control al registrar/importar)
create policy alumno_profesor on public.alumno for all to authenticated
  using (public.es_profesor()) with check (public.es_profesor());
create policy alumno_lee_propio_y_equipo on public.alumno for select to authenticated
  using (no_control = public.mi_no_control() or public.comparte_equipo(no_control));

-- INSCRIPCION_CLASE
create policy inscripcion_profesor on public.inscripcion_clase for all to authenticated
  using (public.es_mi_clase(id_clase)) with check (public.es_mi_clase(id_clase));
create policy inscripcion_alumno_lee on public.inscripcion_clase for select to authenticated
  using (no_control = public.mi_no_control());

-- ASIGNACION
create policy asignacion_profesor on public.asignacion for all to authenticated
  using (public.es_mi_clase(id_clase)) with check (public.es_mi_clase(id_clase));
create policy asignacion_alumno_lee on public.asignacion for select to authenticated
  using (public.estoy_inscrito(id_clase));

-- ENTREGA
create policy entrega_profesor on public.entrega for all to authenticated
  using (public.es_mi_clase(public.clase_de_asignacion(id_asignacion::text)))
  with check (public.es_mi_clase(public.clase_de_asignacion(id_asignacion::text)));
create policy entrega_alumno_lee on public.entrega for select to authenticated
  using (public.estoy_inscrito(public.clase_de_asignacion(id_asignacion::text)));

-- ENVIO
create policy envio_profesor on public.envio for all to authenticated
  using (public.es_mi_clase(public.clase_de_entrega(id_entrega::text)))
  with check (public.es_mi_clase(public.clase_de_entrega(id_entrega::text)));
create policy envio_alumno_propio on public.envio for all to authenticated
  using (no_control = public.mi_no_control()
         and public.estoy_inscrito(public.clase_de_entrega(id_entrega::text)))
  with check (no_control = public.mi_no_control()
              and public.estoy_inscrito(public.clase_de_entrega(id_entrega::text)));

-- COMENTARIO_ENTREGA
create policy comentario_profesor on public.comentario_entrega for all to authenticated
  using (public.es_mi_clase(public.clase_de_entrega(id_entrega::text)))
  with check (public.es_mi_clase(public.clase_de_entrega(id_entrega::text)));
create policy comentario_alumno_lee on public.comentario_entrega for select to authenticated
  using (no_control = public.mi_no_control());

-- PERMISO_EXTENSION
create policy extension_profesor on public.permiso_extension for all to authenticated
  using (public.es_mi_clase(public.clase_de_entrega(id_entrega::text)))
  with check (public.es_mi_clase(public.clase_de_entrega(id_entrega::text)));
create policy extension_alumno_lee on public.permiso_extension for select to authenticated
  using (no_control = public.mi_no_control());

-- EQUIPO
create policy equipo_profesor on public.equipo for all to authenticated
  using (public.es_mi_clase(id_clase)) with check (public.es_mi_clase(id_clase));
create policy equipo_alumno_lee on public.equipo for select to authenticated
  using (public.estoy_inscrito(id_clase));

-- INTEGRANTES_EQUIPO
create policy integrantes_profesor on public.integrantes_equipo for all to authenticated
  using (public.es_mi_clase(public.clase_de_equipo(id_equipo::text)))
  with check (public.es_mi_clase(public.clase_de_equipo(id_equipo::text)));
create policy integrantes_alumno_lee on public.integrantes_equipo for select to authenticated
  using (public.estoy_inscrito(public.clase_de_equipo(id_equipo::text)));

-- ---------------------------------------------------------------------
-- 4. El alumno no puede ponerse calificación (puede editar su fila de envío, no esa columna)
-- ---------------------------------------------------------------------
create or replace function public.proteger_calificacion() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not public.es_profesor() and auth.uid() is not null then
    if tg_op = 'INSERT' and new.calificacion is not null then
      raise exception 'Solo el profesor puede registrar calificaciones';
    end if;
    if tg_op = 'UPDATE' and new.calificacion is distinct from old.calificacion then
      raise exception 'Solo el profesor puede registrar calificaciones';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_proteger_calificacion on public.envio;
create trigger trg_proteger_calificacion
  before insert or update on public.envio
  for each row execute function public.proteger_calificacion();

-- ---------------------------------------------------------------------
-- 5. Storage: bucket "entregas" (rutas: entrega_<id_entrega>/<no_control>/<archivo>)
-- ---------------------------------------------------------------------
update storage.buckets set public = false where id = 'entregas';

do $$
declare
  p record;
begin
  for p in
    select policyname from pg_policies
    where schemaname = 'storage' and tablename = 'objects'
      and (coalesce(qual, '') ilike '%entregas%' or coalesce(with_check, '') ilike '%entregas%')
  loop
    execute format('drop policy %I on storage.objects', p.policyname);
  end loop;
end;
$$;

-- Alumno: sube, lee y borra solo dentro de su carpeta (o archivos de sus envíos)
create policy entregas_alumno_sube on storage.objects for insert to authenticated
  with check (
    bucket_id = 'entregas'
    and (storage.foldername(name))[2] = public.mi_no_control()
    and public.estoy_inscrito(public.clase_de_entrega(substring((storage.foldername(name))[1] from 9)))
  );

create policy entregas_alumno_propios on storage.objects for select to authenticated
  using (
    bucket_id = 'entregas'
    and ((storage.foldername(name))[2] = public.mi_no_control()
         or exists (select 1 from public.envio e
                    where e.ruta_storage = name and e.no_control = public.mi_no_control()))
  );

create policy entregas_alumno_borra on storage.objects for delete to authenticated
  using (
    bucket_id = 'entregas'
    and ((storage.foldername(name))[2] = public.mi_no_control()
         or exists (select 1 from public.envio e
                    where e.ruta_storage = name and e.no_control = public.mi_no_control()))
  );

create policy entregas_alumno_actualiza on storage.objects for update to authenticated
  using (bucket_id = 'entregas' and (storage.foldername(name))[2] = public.mi_no_control())
  with check (bucket_id = 'entregas' and (storage.foldername(name))[2] = public.mi_no_control());

-- Profesor: lee (descarga/compara) los archivos de entregas de sus clases
create policy entregas_profesor_lee on storage.objects for select to authenticated
  using (
    bucket_id = 'entregas'
    and public.es_mi_clase(public.clase_de_entrega(substring((storage.foldername(name))[1] from 9)))
  );
