-- =====================================================================
-- Endurecimiento de seguridad (antes del despliegue)
-- Ejecutar en Supabase → SQL Editor DESPUÉS de rls_politicas.sql.
-- Se puede volver a ejecutar.
--
-- Cierra estos huecos (el navegador validaba, la base de datos no):
--   A. El alumno podía entregar después del cierre y poner cualquier fecha_hora_envio.
--   B. El alumno podía cambiar o borrar su envío (y su archivo) después de calificado.
--   C. El alumno podía apuntar ruta_storage al archivo de otro alumno y leerlo o borrarlo.
--   D. Cualquier profesor podía editar o borrar alumnos que no son de sus clases.
--   E. Un alumno con cambio de contraseña pendiente podía usar la API sin cambiarla.
--   F. Cualquier usuario autenticado podía leer la tabla profesor.
--   G. Las funciones auxiliares se podían llamar por RPC sin sesión.
--   H. El bucket no limitaba tamaño ni tipo de archivo.
--   I. El alumno seguía leyendo por la API una clase dada de baja (estado_activacion = false).
--
-- Además, en el Dashboard (no se puede hacer con SQL):
--   · Authentication → Sign In / Providers → desactivar "Allow new users to sign up".
--   · Authentication → Rate Limits: revisar el límite de inicios de sesión.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. E · El alumno con cambio de contraseña pendiente no ve nada por RLS
--    (todas las políticas del alumno pasan por mi_no_control()).
--    Su propia fila de "usuario" y el cambio de contraseña siguen funcionando.
-- ---------------------------------------------------------------------
create or replace function public.mi_no_control() returns text
language sql stable security definer set search_path = public as $$
  select no_control from public.usuario
  where uid = auth.uid() and rol = 'Alumno' and not cambio_contrasena_pendiente;
$$;

-- ---------------------------------------------------------------------
-- 1b. Baja lógica de clase (CP-0003): una clase con estado_activacion = false deja de
--     existir para sus alumnos también en la API (clase, asignaciones, entregas, equipos,
--     envíos y archivos). Los datos se conservan; el profesor los sigue viendo.
-- ---------------------------------------------------------------------
create or replace function public.estoy_inscrito(p_id_clase uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.inscripcion_clase ic
    join public.clase c on c.id_clase = ic.id_clase
    where ic.id_clase = p_id_clase
      and ic.no_control = public.mi_no_control()
      and ic.estado_inscripcion = 'Activa'
      and c.estado_activacion
  );
$$;

-- ---------------------------------------------------------------------
-- 2. A · ¿La entrega sigue abierta para este alumno? (misma regla que
--    verificarEntregaAbiertaParaAlumno en enviosService.js, pero en el servidor)
--    Las fechas y horas de la entrega se interpretan en hora del centro de México.
-- ---------------------------------------------------------------------
create or replace function public.entrega_abierta_para(p_id_entrega text, p_no_control text)
returns boolean
language plpgsql stable security definer set search_path = public as $$
declare
  v_ext timestamptz;
  v_e record;
  v_fecha text;
  v_hora text;
begin
  -- Extensión individual (permiso_extension) vigente
  select coalesce(fecha_hora_cierre_ext, fecha_hora_limite_ext)::timestamptz into v_ext
  from public.permiso_extension
  where id_entrega::text = p_id_entrega and no_control = p_no_control
  limit 1;

  if v_ext is not null and now() <= v_ext then
    return true;
  end if;

  select * into v_e from public.entrega where id_entrega::text = p_id_entrega;
  if not found then
    return false;
  end if;

  if coalesce(v_e.estado_cierre::text, '') in ('true', 't') then
    return false;
  end if;

  v_fecha := coalesce(nullif(v_e.fecha_cierre::text, ''), nullif(v_e.fecha_limite::text, ''));
  if v_fecha is null then
    return true;
  end if;
  v_hora := left(coalesce(nullif(v_e.hora_cierre::text, ''), nullif(v_e.hora_limite::text, ''), '23:59'), 5);

  return now() <= ((v_fecha || ' ' || v_hora || ':59')::timestamp at time zone 'America/Mexico_City');
end;
$$;

-- ---------------------------------------------------------------------
-- 3. A, B, C · Trigger sobre ENVIO para el alumno
--    (el profesor y el SQL Editor —sin auth.uid()— no se ven afectados)
-- ---------------------------------------------------------------------
create or replace function public.proteger_envio_alumno() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_nc text;
  v_prefijo text;
begin
  if auth.uid() is null or public.es_profesor() then
    return coalesce(new, old);
  end if;

  v_nc := public.mi_no_control();
  if v_nc is null then
    raise exception 'No autorizado';
  end if;

  -- B · El alumno nunca borra filas de envío (la app usa "Sin enviar" para deshacer)
  if tg_op = 'DELETE' then
    raise exception 'No se puede eliminar un envío';
  end if;

  if tg_op = 'UPDATE' then
    -- B · Una vez calificado, el envío queda fijo
    if old.calificacion is not null then
      raise exception 'El envío ya fue calificado y no admite cambios';
    end if;
    if new.id_entrega is distinct from old.id_entrega or new.no_control is distinct from old.no_control then
      raise exception 'No se puede mover un envío a otra entrega o alumno';
    end if;
    new.id_equipo := old.id_equipo;
  end if;

  -- A · Fecha de cierre validada en el servidor (incluye extensión individual)
  if not public.entrega_abierta_para(new.id_entrega::text, v_nc) then
    raise exception 'La entrega ya está cerrada y no admite cambios en el envío';
  end if;

  if new.estado_envio is null or new.estado_envio not in ('Enviado', 'Sin enviar') then
    raise exception 'Estado de envío no válido';
  end if;

  -- C · El archivo debe estar en la carpeta del propio alumno para esa entrega
  --     (solo se revisa cuando cambia, para no afectar archivos de alumnos con no. de control editado)
  if tg_op = 'INSERT' or new.ruta_storage is distinct from old.ruta_storage then
    v_prefijo := 'entrega_' || new.id_entrega::text || '/' || v_nc || '/';
    if new.ruta_storage is null
       or left(new.ruta_storage, length(v_prefijo)) <> v_prefijo
       or position('..' in new.ruta_storage) > 0 then
      raise exception 'Ruta de archivo no válida';
    end if;
  end if;

  -- A · La fecha y el número de envío los pone el servidor
  if tg_op = 'INSERT' then
    if new.id_equipo is not null and not exists (
      select 1 from public.integrantes_equipo
      where id_equipo = new.id_equipo and no_control = v_nc
    ) then
      raise exception 'No perteneces a ese equipo';
    end if;
    new.no_envio := 1;
    new.fecha_hora_envio := now();
  else
    new.no_envio := case when new.ruta_storage is distinct from old.ruta_storage
                         then coalesce(old.no_envio, 0) + 1 else old.no_envio end;
    new.fecha_hora_envio := case when new.estado_envio = 'Enviado'
                                 then now() else old.fecha_hora_envio end;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_proteger_envio_alumno on public.envio;
create trigger trg_proteger_envio_alumno
  before insert or update or delete on public.envio
  for each row execute function public.proteger_envio_alumno();

-- ---------------------------------------------------------------------
-- 4. A, B · Storage: el alumno solo sube/cambia/borra mientras la entrega está abierta,
--    y nunca borra el archivo de un envío calificado
-- ---------------------------------------------------------------------
drop policy if exists entregas_alumno_sube on storage.objects;
create policy entregas_alumno_sube on storage.objects for insert to authenticated
  with check (
    bucket_id = 'entregas'
    and (storage.foldername(name))[2] = public.mi_no_control()
    and public.estoy_inscrito(public.clase_de_entrega(substring((storage.foldername(name))[1] from 9)))
    and public.entrega_abierta_para(substring((storage.foldername(name))[1] from 9), public.mi_no_control())
  );

drop policy if exists entregas_alumno_actualiza on storage.objects;
create policy entregas_alumno_actualiza on storage.objects for update to authenticated
  using (
    bucket_id = 'entregas'
    and (storage.foldername(name))[2] = public.mi_no_control()
    and public.entrega_abierta_para(substring((storage.foldername(name))[1] from 9), public.mi_no_control())
  )
  with check (
    bucket_id = 'entregas'
    and (storage.foldername(name))[2] = public.mi_no_control()
  );

-- La condición "exists envio ... ruta_storage = name" se conserva para alumnos con no. de control
-- editado (RF009): sus archivos siguen en la carpeta anterior. Ya es segura porque el trigger
-- impide que el alumno ponga en ruta_storage una ruta fuera de su carpeta.
drop policy if exists entregas_alumno_borra on storage.objects;
create policy entregas_alumno_borra on storage.objects for delete to authenticated
  using (
    bucket_id = 'entregas'
    and ((storage.foldername(name))[2] = public.mi_no_control()
         or exists (select 1 from public.envio e
                    where e.ruta_storage = name and e.no_control = public.mi_no_control()))
    and public.entrega_abierta_para(substring((storage.foldername(name))[1] from 9), public.mi_no_control())
    and not exists (select 1 from public.envio e
                    where e.ruta_storage = name and e.calificacion is not null)
  );

-- ---------------------------------------------------------------------
-- 5. H · Límites del bucket (10 MB, solo PDF y DOCX), validados por Supabase
-- ---------------------------------------------------------------------
update storage.buckets
set public = false,
    file_size_limit = 10485760,
    allowed_mime_types = array[
      'application/pdf',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
    ]
where id = 'entregas';

-- ---------------------------------------------------------------------
-- 6. D · ALUMNO: el profesor puede buscar y registrar a cualquier alumno
--    (para no duplicar no. de control), pero solo edita o borra a los de sus clases
--    (o a uno recién creado que todavía no está inscrito en ninguna)
-- ---------------------------------------------------------------------
create or replace function public.alumno_gestionable(p_no_control text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
           select 1 from public.inscripcion_clase ic
           join public.clase c on c.id_clase = ic.id_clase
           where ic.no_control = p_no_control and c.uid_profesor = auth.uid()::text)
      or not exists (
           select 1 from public.inscripcion_clase ic where ic.no_control = p_no_control);
$$;

drop policy if exists alumno_profesor on public.alumno;
drop policy if exists alumno_profesor_lee on public.alumno;
drop policy if exists alumno_profesor_crea on public.alumno;
drop policy if exists alumno_profesor_modifica on public.alumno;
drop policy if exists alumno_profesor_borra on public.alumno;

create policy alumno_profesor_lee on public.alumno for select to authenticated
  using (public.es_profesor());
create policy alumno_profesor_crea on public.alumno for insert to authenticated
  with check (public.es_profesor());
create policy alumno_profesor_modifica on public.alumno for update to authenticated
  using (public.es_profesor() and public.alumno_gestionable(no_control))
  with check (public.es_profesor());
create policy alumno_profesor_borra on public.alumno for delete to authenticated
  using (public.es_profesor() and public.alumno_gestionable(no_control));

-- ---------------------------------------------------------------------
-- 7. F · PROFESOR: cada quien ve su propia fila; el alumno ve a los profesores de sus clases
-- ---------------------------------------------------------------------
create or replace function public.es_profesor_de_mis_clases(p_uid text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.clase c
    where c.uid_profesor = p_uid and public.estoy_inscrito(c.id_clase)
  );
$$;

drop policy if exists profesor_lee on public.profesor;
create policy profesor_lee on public.profesor for select to authenticated
  using (uid = auth.uid()::text or public.es_profesor_de_mis_clases(uid));

-- ---------------------------------------------------------------------
-- 8. G · Las funciones auxiliares solo las ejecuta un usuario con sesión
-- ---------------------------------------------------------------------
revoke execute on function public.es_profesor()                       from public, anon;
revoke execute on function public.mi_no_control()                     from public, anon;
revoke execute on function public.es_mi_clase(uuid)                   from public, anon;
revoke execute on function public.estoy_inscrito(uuid)                from public, anon;
revoke execute on function public.clase_de_asignacion(text)           from public, anon;
revoke execute on function public.clase_de_entrega(text)              from public, anon;
revoke execute on function public.clase_de_equipo(text)               from public, anon;
revoke execute on function public.comparte_equipo(text)               from public, anon;
revoke execute on function public.entrega_abierta_para(text, text)    from public, anon;
revoke execute on function public.alumno_gestionable(text)            from public, anon;
revoke execute on function public.es_profesor_de_mis_clases(text)     from public, anon;
revoke execute on function public.proteger_envio_alumno()             from public, anon, authenticated;
revoke execute on function public.proteger_calificacion()             from public, anon, authenticated;

grant execute on function public.es_profesor()                        to authenticated;
grant execute on function public.mi_no_control()                      to authenticated;
grant execute on function public.es_mi_clase(uuid)                    to authenticated;
grant execute on function public.estoy_inscrito(uuid)                 to authenticated;
grant execute on function public.clase_de_asignacion(text)            to authenticated;
grant execute on function public.clase_de_entrega(text)               to authenticated;
grant execute on function public.clase_de_equipo(text)                to authenticated;
grant execute on function public.comparte_equipo(text)                to authenticated;
grant execute on function public.entrega_abierta_para(text, text)     to authenticated;
grant execute on function public.alumno_gestionable(text)             to authenticated;
grant execute on function public.es_profesor_de_mis_clases(text)      to authenticated;

commit;

-- =====================================================================
-- Pruebas (opcional): ejecutar cada bloque por separado en el SQL Editor.
-- Simulan la sesión de un alumno y terminan en ROLLBACK (no cambian nada).
-- Reemplaza <UID_ALUMNO> por el uid de un alumno sin cambio pendiente
-- (select uid, no_control from usuario where rol = 'Alumno' and not cambio_contrasena_pendiente;)
-- y <ID_ENVIO> por un envío suyo.
--
-- begin;
--   set local role authenticated;
--   select set_config('request.jwt.claims', '{"sub":"<UID_ALUMNO>","role":"authenticated"}', true);
--   update envio set fecha_hora_envio = '2000-01-01' where id_envio = '<ID_ENVIO>';
--   -- Esperado: la fecha NO queda en 2000 (el servidor pone now()), o error si la entrega está cerrada
--   select fecha_hora_envio from envio where id_envio = '<ID_ENVIO>';
-- rollback;
--
-- begin;
--   set local role authenticated;
--   select set_config('request.jwt.claims', '{"sub":"<UID_ALUMNO>","role":"authenticated"}', true);
--   update envio set ruta_storage = 'entrega_x/OTRO/archivo.pdf' where id_envio = '<ID_ENVIO>';
--   -- Esperado: ERROR "Ruta de archivo no válida" (o "ya fue calificado" / "ya está cerrada")
-- rollback;
--
-- begin;
--   set local role authenticated;
--   select set_config('request.jwt.claims', '{"sub":"<UID_ALUMNO>","role":"authenticated"}', true);
--   delete from envio where id_envio = '<ID_ENVIO>';
--   -- Esperado: ERROR "No se puede eliminar un envío"
-- rollback;
-- =====================================================================
