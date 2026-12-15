-- Programación operaciones Fin de año: esquema de Supabase.
-- Idempotente: se puede correr varias veces.
-- Solo entran los correos de la tabla usuarios. Los datos (conductores, cédulas, OS) no están en GitHub:
-- viven aquí y solo los leen usuarios con sesión iniciada.

create table if not exists public.usuarios (
  email text primary key,
  nombre text,
  puede_editar boolean not null default true,
  creado timestamptz not null default now()
);

create or replace function public.correo() returns text
language sql stable as $$ select lower(coalesce(auth.jwt() ->> 'email', '')) $$;

create or replace function public.es_usuario() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from usuarios where lower(email) = public.correo())
$$;

create or replace function public.puede_editar() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from usuarios where lower(email) = public.correo() and puede_editar)
$$;

-- Listados de referencia (conductores, vehículos, flota, consulta de TM Land). Los escribe el script local.
create table if not exists public.datos (
  clave text primary key,
  valor jsonb not null,
  act timestamptz not null default now()
);

-- Lo que registran los gestores: una fila por documento de cada colección de la app.
create table if not exists public.docs (
  col text not null check (col in ('prog', 'asig', 'especiales', 'dispVeh', 'dispCond')),
  id text not null,
  data jsonb not null,
  updated_at timestamptz not null default now(),
  updated_by text,
  primary key (col, id)
);

-- Historial de cambios: solo se agregan filas.
create table if not exists public.cambios (
  id bigint generated always as identity primary key,
  ts bigint not null,
  email text,
  modulo text,
  accion text,
  cedula text,
  nombre text,
  antes jsonb,
  despues jsonb,
  creado timestamptz not null default now()
);

-- El correo lo pone el servidor, no el navegador: así el historial no se puede falsear.
create or replace function public.firmar_doc() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  if public.correo() <> '' then
    new.updated_by := public.correo();
    new.data := jsonb_set(new.data, '{porEmail}', to_jsonb(public.correo()));
  end if;
  return new;
end $$;
drop trigger if exists firmar_doc on public.docs;
create trigger firmar_doc before insert or update on public.docs for each row execute function public.firmar_doc();

create or replace function public.firmar_cambio() returns trigger
language plpgsql as $$
begin
  if public.correo() <> '' then new.email := public.correo(); end if;
  return new;
end $$;
drop trigger if exists firmar_cambio on public.cambios;
create trigger firmar_cambio before insert on public.cambios for each row execute function public.firmar_cambio();

alter table public.usuarios enable row level security;
alter table public.datos enable row level security;
alter table public.docs enable row level security;
alter table public.cambios enable row level security;

drop policy if exists usuarios_propio on public.usuarios;
create policy usuarios_propio on public.usuarios for select to authenticated using (lower(email) = public.correo());

drop policy if exists datos_leer on public.datos;
create policy datos_leer on public.datos for select to authenticated using (public.es_usuario());

drop policy if exists docs_leer on public.docs;
create policy docs_leer on public.docs for select to authenticated using (public.es_usuario());
drop policy if exists docs_crear on public.docs;
create policy docs_crear on public.docs for insert to authenticated with check (public.puede_editar());
drop policy if exists docs_editar on public.docs;
create policy docs_editar on public.docs for update to authenticated using (public.puede_editar()) with check (public.puede_editar());
drop policy if exists docs_borrar on public.docs;
create policy docs_borrar on public.docs for delete to authenticated using (public.puede_editar());

drop policy if exists cambios_leer on public.cambios;
create policy cambios_leer on public.cambios for select to authenticated using (public.es_usuario());
drop policy if exists cambios_crear on public.cambios;
create policy cambios_crear on public.cambios for insert to authenticated with check (public.puede_editar());

grant usage on schema public to authenticated, service_role;
grant select on public.usuarios, public.datos to authenticated;
grant select, insert, update, delete on public.docs to authenticated;
grant select, insert on public.cambios to authenticated;
grant all on public.usuarios, public.datos, public.docs, public.cambios to service_role;
grant usage, select on all sequences in schema public to authenticated, service_role;
revoke all on public.usuarios, public.datos, public.docs, public.cambios from anon;

-- Cambios en vivo para que todos vean lo que registran los demás.
do $$ begin
  begin alter publication supabase_realtime add table public.docs; exception when others then null; end;
  begin alter publication supabase_realtime add table public.cambios; exception when others then null; end;
end $$;
