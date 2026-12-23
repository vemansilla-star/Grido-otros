-- Grido Otros: app multi-empresa / multi-local
-- Módulos: Vía Bana (stock social, pedidos Flamingo, carrito Grido, entregas con firma),
-- Coca-Cola (stock, compras, ventas), ventas pendientes de facturar y cierre de caja.
-- Aplicar en un proyecto Supabase vacío.

-- ---------- empresas, locales, usuarios ----------
create table public.empresas (
  id bigint generated always as identity primary key,
  nombre text not null,
  creado timestamptz not null default now()
);
create table public.locales (
  id bigint generated always as identity primary key,
  empresa_id bigint not null references public.empresas(id),
  nombre text not null,
  activo boolean not null default true,
  creado timestamptz not null default now()
);
create table public.perfiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nombre text not null,
  usuario text unique not null,
  superadmin boolean not null default false,   -- puede crear empresas, locales y usuarios en todos lados
  activo boolean not null default true,
  creado timestamptz not null default now()
);
create table public.miembros (
  usuario_id uuid not null references public.perfiles(id) on delete cascade,
  local_id bigint not null references public.locales(id) on delete cascade,
  rol text not null default 'staff' check (rol in ('admin','staff')),
  primary key (usuario_id, local_id)
);

create or replace function public.es_super() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select superadmin and activo from public.perfiles where id = auth.uid()), false)
$$;
create or replace function public.es_miembro(p_local bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.es_super() or exists (select 1 from public.miembros m join public.perfiles p on p.id = m.usuario_id
    where m.usuario_id = auth.uid() and m.local_id = p_local and p.activo)
$$;
create or replace function public.es_admin(p_local bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.es_super() or exists (select 1 from public.miembros m join public.perfiles p on p.id = m.usuario_id
    where m.usuario_id = auth.uid() and m.local_id = p_local and m.rol = 'admin' and p.activo)
$$;

-- ---------- productos y stock (Vía Bana y Coca-Cola) ----------
create table public.productos (
  id bigint generated always as identity primary key,
  local_id bigint not null references public.locales(id),
  modulo text not null check (modulo in ('viabana','coca')),
  codigo text,                            -- código Grido (Vía Bana) o código interno
  grupo text,
  nombre text not null,
  alias text[] not null default '{}',     -- cómo aparece en Flamingo, para leer el WhatsApp
  unidad text not null default 'unidad',
  precio numeric(14,2),                   -- precio lista Grido (Vía Bana) o precio de venta (Coca)
  costo numeric(14,2),
  cubicaje numeric, peso numeric, deposito text,
  orden int not null default 0,
  activo boolean not null default true,
  creado timestamptz not null default now(),
  unique (local_id, modulo, codigo)
);

create table public.emprendedoras (
  local_id bigint not null references public.locales(id),
  numero text not null,                   -- número de heladería en Grido
  nombre text not null,
  direccion text,
  telefono text,
  habilitada boolean not null default true,
  motivo_bloqueo text,
  actualizado timestamptz not null default now(),
  primary key (local_id, numero)
);

create table public.pedidos (
  id bigint generated always as identity primary key,
  local_id bigint not null references public.locales(id),
  emprendedora text not null,
  numero_flamingo text,
  total_flamingo numeric(14,2),
  forma_entrega text,
  texto_original text,
  estado text not null default 'pendiente' check (estado in ('pendiente','cargado','entregado','anulado')),
  comprobante_path text,
  nota text,
  motivo_anulacion text,
  creado timestamptz not null default now(),
  creado_por uuid references public.perfiles(id) default auth.uid(),
  cargado_en timestamptz,
  entregado_en timestamptz,
  entregado_por uuid references public.perfiles(id),
  recibio_nombre text,
  firma text,
  foreign key (local_id, emprendedora) references public.emprendedoras(local_id, numero)
);
create unique index pedidos_flamingo_uq on public.pedidos(local_id, numero_flamingo) where numero_flamingo is not null and estado <> 'anulado';

create table public.pedido_items (
  id bigint generated always as identity primary key,
  pedido_id bigint not null references public.pedidos(id) on delete cascade,
  producto_id bigint not null references public.productos(id),
  cantidad numeric(12,2) not null check (cantidad > 0),
  precio numeric(14,2)
);

-- Ventas registradas en el local, pendientes de facturar (Coca-Cola en ARCA, efectivo en Smartfran)
create table public.ventas (
  id bigint generated always as identity primary key,
  local_id bigint not null references public.locales(id),
  fecha timestamptz not null default now(),
  categoria text not null check (categoria in ('coca','efectivo')),
  medio_pago text not null default 'efectivo' check (medio_pago in ('efectivo','mercadopago','tarjeta','transferencia')),
  items jsonb not null default '[]'::jsonb,   -- [{producto_id?, nombre, cantidad, precio}]
  total numeric(14,2) not null check (total >= 0),
  estado text not null default 'pendiente' check (estado in ('pendiente','facturada','anulada')),
  sistema_factura text check (sistema_factura in ('ARCA','Smartfran')),
  factura_numero text,
  facturada_en timestamptz,
  facturada_por uuid references public.perfiles(id),
  motivo_anulacion text,
  cargado_por uuid references public.perfiles(id) default auth.uid()
);

create table public.movimientos (
  id bigint generated always as identity primary key,
  local_id bigint not null references public.locales(id),
  producto_id bigint not null references public.productos(id),
  cantidad numeric(12,2) not null,
  tipo text not null check (tipo in ('inicial','pallet','compra','entrega','venta','anulacion','ajuste','conteo')),
  referencia text,                       -- remito / factura
  pedido_id bigint references public.pedidos(id),
  venta_id bigint references public.ventas(id),
  nota text,
  usuario uuid references public.perfiles(id) default auth.uid(),
  fecha timestamptz not null default now()
);

create table public.caja_cierres (
  id bigint generated always as identity primary key,
  local_id bigint not null references public.locales(id),
  fecha date not null default current_date,
  turno text not null default 'unico',
  cajero text,
  fondo_inicial numeric(14,2) not null default 0,
  ventas_efectivo_smartfran numeric(14,2) not null default 0,
  ventas_efectivo_registro numeric(14,2) not null default 0,
  retiros numeric(14,2) not null default 0,
  gastos numeric(14,2) not null default 0,
  billetes jsonb not null default '{}'::jsonb,
  contado numeric(14,2) not null default 0,
  esperado numeric(14,2) generated always as (fondo_inicial + ventas_efectivo_smartfran + ventas_efectivo_registro - retiros - gastos) stored,
  diferencia numeric(14,2) generated always as (contado - (fondo_inicial + ventas_efectivo_smartfran + ventas_efectivo_registro - retiros - gastos)) stored,
  fondo_siguiente numeric(14,2),
  nota text,
  reporte_path text,
  cargado_por uuid references public.perfiles(id) default auth.uid(),
  creado timestamptz not null default now()
);

create index on public.productos(local_id, modulo);
create index on public.pedidos(local_id, estado);
create index on public.pedido_items(pedido_id);
create index on public.pedido_items(producto_id);
create index on public.movimientos(local_id, producto_id);
create index on public.movimientos(pedido_id);
create index on public.movimientos(venta_id);
create index on public.ventas(local_id, estado);
create index on public.caja_cierres(local_id, fecha);
create index on public.miembros(local_id);

create or replace view public.stock with (security_invoker = true) as
select p.id as producto_id, p.local_id, p.modulo, p.codigo, p.grupo, p.nombre, p.alias, p.unidad, p.precio, p.costo, p.activo, p.orden,
  coalesce((select sum(m.cantidad) from public.movimientos m where m.producto_id = p.id),0) as stock,
  coalesce((select sum(i.cantidad) from public.pedido_items i join public.pedidos o on o.id = i.pedido_id
            where i.producto_id = p.id and o.estado in ('pendiente','cargado')),0) as reservado,
  coalesce((select sum(m.cantidad) from public.movimientos m where m.producto_id = p.id and m.tipo in ('inicial','pallet','compra')),0) as recibido,
  coalesce((select -sum(m.cantidad) from public.movimientos m where m.producto_id = p.id and m.tipo in ('entrega','venta','anulacion')),0) as salido,
  coalesce((select sum(m.cantidad) from public.movimientos m where m.producto_id = p.id and m.tipo in ('conteo','ajuste')),0) as diferencias
from public.productos p;
grant select on public.stock to authenticated;
revoke all on public.stock from anon;

-- ---------- seguridad por local ----------
alter table public.empresas enable row level security;
alter table public.locales enable row level security;
alter table public.perfiles enable row level security;
alter table public.miembros enable row level security;
alter table public.productos enable row level security;
alter table public.emprendedoras enable row level security;
alter table public.pedidos enable row level security;
alter table public.pedido_items enable row level security;
alter table public.movimientos enable row level security;
alter table public.ventas enable row level security;
alter table public.caja_cierres enable row level security;

create policy leer on public.empresas for select to authenticated
  using (public.es_super() or exists (select 1 from public.locales l where l.empresa_id = empresas.id and public.es_miembro(l.id)));
create policy super on public.empresas for all to authenticated using (public.es_super()) with check (public.es_super());
create policy leer on public.locales for select to authenticated using (public.es_miembro(id));
create policy super on public.locales for all to authenticated using (public.es_super()) with check (public.es_super());
create policy leer on public.perfiles for select to authenticated
  using (id = auth.uid() or public.es_super() or exists (select 1 from public.miembros m where m.usuario_id = perfiles.id and public.es_admin(m.local_id)));
create policy leer on public.miembros for select to authenticated using (usuario_id = auth.uid() or public.es_admin(local_id));

create policy leer on public.productos for select to authenticated using (public.es_miembro(local_id));
create policy admin on public.productos for all to authenticated using (public.es_admin(local_id)) with check (public.es_admin(local_id));

create policy leer on public.emprendedoras for select to authenticated using (public.es_miembro(local_id));
create policy escribir on public.emprendedoras for all to authenticated using (public.es_miembro(local_id)) with check (public.es_miembro(local_id));

create policy leer on public.pedidos for select to authenticated using (public.es_miembro(local_id));
create policy actualizar on public.pedidos for update to authenticated using (public.es_miembro(local_id)) with check (public.es_miembro(local_id));
create policy leer on public.pedido_items for select to authenticated
  using (exists (select 1 from public.pedidos o where o.id = pedido_id and public.es_miembro(o.local_id)));

create policy leer on public.movimientos for select to authenticated using (public.es_miembro(local_id));
create policy admin on public.movimientos for insert to authenticated
  with check (public.es_admin(local_id) and tipo in ('inicial','pallet','compra','ajuste')
              and exists (select 1 from public.productos p where p.id = producto_id and p.local_id = movimientos.local_id));

create policy leer on public.ventas for select to authenticated using (public.es_miembro(local_id));
create policy admin on public.ventas for update to authenticated using (public.es_admin(local_id)) with check (public.es_admin(local_id));

create policy leer on public.caja_cierres for select to authenticated using (public.es_miembro(local_id));
create policy cargar on public.caja_cierres for insert to authenticated with check (public.es_miembro(local_id));
create policy admin on public.caja_cierres for update to authenticated using (public.es_admin(local_id)) with check (public.es_admin(local_id));

-- ---------- funciones ----------
create or replace function public.disponible(p_producto bigint) returns numeric
language sql stable security definer set search_path = public as $$
  select stock - reservado from public.stock where producto_id = p_producto
$$;

-- Vía Bana: cargar un pedido de Flamingo (valida habilitación y stock, contando lo reservado)
create or replace function public.cargar_pedido(p_local bigint, p_emprendedora text, p_items jsonb, p_flamingo text default null,
  p_total numeric default null, p_entrega text default null, p_texto text default null, p_nota text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_emp public.emprendedoras; v_id bigint; it jsonb; v_prod public.productos; v_cant numeric; v_disp numeric;
begin
  if not public.es_miembro(p_local) then raise exception 'Sin permiso en este local'; end if;
  select * into v_emp from public.emprendedoras where local_id = p_local and numero = p_emprendedora;
  if v_emp.numero is null then raise exception 'La emprendedora % no está cargada', p_emprendedora; end if;
  if not v_emp.habilitada then raise exception '% no está habilitada para pedir: %', v_emp.nombre, coalesce(v_emp.motivo_bloqueo,'bloqueada'); end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'El pedido está vacío'; end if;
  if nullif(trim(p_flamingo),'') is not null and exists (select 1 from public.pedidos where local_id = p_local and numero_flamingo = trim(p_flamingo) and estado <> 'anulado') then
    raise exception 'El pedido Flamingo % ya está cargado', p_flamingo; end if;

  perform pg_advisory_xact_lock(p_local);
  insert into public.pedidos(local_id, emprendedora, numero_flamingo, total_flamingo, forma_entrega, texto_original, nota)
  values (p_local, p_emprendedora, nullif(trim(p_flamingo),''), p_total, p_entrega, p_texto, nullif(trim(p_nota),'')) returning id into v_id;

  for it in select * from jsonb_array_elements(p_items) loop
    v_cant := (it->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad inválida'; end if;
    select * into v_prod from public.productos where id = (it->>'producto_id')::bigint and local_id = p_local and modulo = 'viabana' and activo;
    if v_prod.id is null then raise exception 'Producto no disponible'; end if;
    insert into public.pedido_items(pedido_id, producto_id, cantidad, precio) values (v_id, v_prod.id, v_cant, (it->>'precio')::numeric);
    v_disp := public.disponible(v_prod.id);
    if v_disp < 0 then raise exception 'No hay stock suficiente de %: quedan % disponibles', v_prod.nombre, greatest(v_disp + v_cant,0); end if;
  end loop;
  return v_id;
end $$;

-- Vía Bana: entrega con firma (requiere comprobante); descuenta stock
create or replace function public.entregar_pedido(p_pedido bigint, p_firma text, p_recibio text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.es_miembro(v.local_id) then raise exception 'Pedido inexistente'; end if;
  if p_firma is null or length(p_firma) < 100 then raise exception 'Falta la firma'; end if;
  if coalesce(trim(p_recibio),'') = '' then raise exception 'Falta el nombre de quien recibe'; end if;
  if v.estado not in ('pendiente','cargado') then raise exception 'El pedido ya está %', v.estado; end if;
  if v.comprobante_path is null then raise exception 'Falta subir el comprobante de pago antes de entregar'; end if;
  update public.pedidos set estado='entregado', entregado_en=now(), entregado_por=auth.uid(), firma=p_firma, recibio_nombre=trim(p_recibio) where id = p_pedido;
  insert into public.movimientos(local_id, producto_id, cantidad, tipo, pedido_id, nota, usuario)
  select v.local_id, producto_id, -cantidad, 'entrega', p_pedido, 'Entrega pedido #'||p_pedido||' a '||v.emprendedora, auth.uid()
  from public.pedido_items where pedido_id = p_pedido;
end $$;

-- Ventas registradas (Coca descuenta stock), quedan pendientes de facturar
create or replace function public.registrar_venta(p_local bigint, p_categoria text, p_medio text, p_items jsonb)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint; it jsonb; v_total numeric := 0; v_prod public.productos; v_cant numeric; v_items jsonb := '[]'::jsonb; v_precio numeric;
begin
  if not public.es_miembro(p_local) then raise exception 'Sin permiso en este local'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'La venta está vacía'; end if;
  perform pg_advisory_xact_lock(p_local);
  insert into public.ventas(local_id, categoria, medio_pago, total) values (p_local, p_categoria, coalesce(p_medio,'efectivo'), 0) returning id into v_id;
  for it in select * from jsonb_array_elements(p_items) loop
    v_cant := (it->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad inválida'; end if;
    if it ? 'producto_id' and (it->>'producto_id') is not null then
      select * into v_prod from public.productos where id = (it->>'producto_id')::bigint and local_id = p_local and activo;
      if v_prod.id is null then raise exception 'Producto no disponible'; end if;
      v_precio := coalesce((it->>'precio')::numeric, v_prod.precio, 0);
      insert into public.movimientos(local_id, producto_id, cantidad, tipo, venta_id, nota)
      values (p_local, v_prod.id, -v_cant, 'venta', v_id, 'Venta #'||v_id);
      if public.disponible(v_prod.id) < 0 then raise exception 'No hay stock suficiente de %', v_prod.nombre; end if;
      v_items := v_items || jsonb_build_object('producto_id', v_prod.id, 'nombre', v_prod.nombre, 'cantidad', v_cant, 'precio', v_precio);
    else
      v_precio := coalesce((it->>'precio')::numeric, 0);
      v_items := v_items || jsonb_build_object('nombre', coalesce(nullif(trim(it->>'nombre'),''),'Varios'), 'cantidad', v_cant, 'precio', v_precio);
    end if;
    v_total := v_total + v_cant * v_precio;
  end loop;
  update public.ventas set items = v_items, total = v_total where id = v_id;
  return v_id;
end $$;

create or replace function public.anular_venta(p_venta bigint, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.ventas;
begin
  select * into v from public.ventas where id = p_venta for update;
  if v.id is null or not public.es_admin(v.local_id) then raise exception 'Solo administración puede anular'; end if;
  if v.estado <> 'pendiente' then raise exception 'Solo se anulan ventas pendientes'; end if;
  if coalesce(trim(p_motivo),'') = '' then raise exception 'Falta el motivo'; end if;
  update public.ventas set estado = 'anulada', motivo_anulacion = trim(p_motivo) where id = p_venta;
  insert into public.movimientos(local_id, producto_id, cantidad, tipo, venta_id, nota)
  select local_id, producto_id, -cantidad, 'anulacion', venta_id, 'Anulación venta #'||p_venta from public.movimientos where venta_id = p_venta and tipo = 'venta';
end $$;

-- Conteo físico: registra la diferencia contra el sistema
create or replace function public.registrar_conteo(p_producto bigint, p_contado numeric, p_nota text default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_prod public.productos; v_stock numeric; v_dif numeric;
begin
  select * into v_prod from public.productos where id = p_producto;
  if v_prod.id is null or not public.es_admin(v_prod.local_id) then raise exception 'Solo administración'; end if;
  select coalesce(sum(cantidad),0) into v_stock from public.movimientos where producto_id = p_producto;
  v_dif := p_contado - v_stock;
  if v_dif <> 0 then
    insert into public.movimientos(local_id, producto_id, cantidad, tipo, nota, usuario)
    values (v_prod.local_id, p_producto, v_dif, 'conteo', coalesce(nullif(trim(p_nota),''),'Conteo físico: '||p_contado), auth.uid());
  end if;
  return v_dif;
end $$;

do $$ declare f text; begin
  foreach f in array array['cargar_pedido(bigint,text,jsonb,text,numeric,text,text,text)','entregar_pedido(bigint,text,text)',
    'registrar_venta(bigint,text,text,jsonb)','anular_venta(bigint,text)','registrar_conteo(bigint,numeric,text)','disponible(bigint)'] loop
    execute format('revoke execute on function public.%s from anon, public', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- ---------- archivos (comprobantes, firmas, informes de caja) ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('archivos','archivos', false, 8388608, array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict (id) do nothing;
-- ruta: <local_id>/<carpeta>/<archivo>
create policy archivos_subir on storage.objects for insert to authenticated
  with check (bucket_id = 'archivos' and public.es_miembro(((storage.foldername(name))[1])::bigint));
create policy archivos_ver on storage.objects for select to authenticated
  using (bucket_id = 'archivos' and public.es_miembro(((storage.foldername(name))[1])::bigint));

-- ===== Permisos (aplicados en producción) =====
grant usage on schema public to authenticated, service_role;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant all on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to authenticated, service_role;

-- ===== v2 (2026-12-22) =====
-- Grido Otros v2: emprendedoras con acceso, insumos, editar pedidos, mostrador/delivery
alter table public.miembros drop constraint if exists miembros_rol_check;
alter table public.miembros add constraint miembros_rol_check check (rol in ('admin','staff','emprendedora'));
alter table public.miembros add column if not exists emprendedora text;
alter table public.productos drop constraint if exists productos_modulo_check;
alter table public.productos add constraint productos_modulo_check check (modulo in ('viabana','coca','insumo','grido'));
alter table public.ventas drop constraint if exists ventas_categoria_check;
alter table public.ventas add constraint ventas_categoria_check check (categoria in ('coca','efectivo','helado','mixto'));
alter table public.ventas add column if not exists canal text not null default 'mostrador' check (canal in ('mostrador','delivery'));
alter table public.ventas add column if not exists cliente text;

create or replace function public.es_miembro(p_local bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.es_super() or exists (select 1 from public.miembros m join public.perfiles p on p.id = m.usuario_id
    where m.usuario_id = auth.uid() and m.local_id = p_local and m.rol in ('admin','staff') and p.activo)
$$;
create or replace function public.mi_emprendedora(p_local bigint) returns text
language sql stable security definer set search_path = public as $$
  select m.emprendedora from public.miembros m join public.perfiles p on p.id = m.usuario_id
  where m.usuario_id = auth.uid() and m.local_id = p_local and m.rol = 'emprendedora' and p.activo limit 1
$$;

create policy leer_emp on public.locales for select to authenticated using (public.mi_emprendedora(id) is not null);
create policy leer_emp on public.empresas for select to authenticated
  using (exists (select 1 from public.locales l where l.empresa_id = empresas.id and public.mi_emprendedora(l.id) is not null));
create policy leer_emp on public.emprendedoras for select to authenticated using (numero = public.mi_emprendedora(local_id));
create policy leer_emp on public.productos for select to authenticated
  using (modulo in ('viabana','insumo') and public.mi_emprendedora(local_id) is not null);
create policy leer_emp on public.pedidos for select to authenticated using (emprendedora = public.mi_emprendedora(local_id));
create policy leer_emp on public.pedido_items for select to authenticated
  using (exists (select 1 from public.pedidos o where o.id = pedido_id and o.emprendedora = public.mi_emprendedora(o.local_id)));

drop policy if exists archivos_subir on storage.objects;
drop policy if exists archivos_ver on storage.objects;
create policy archivos_subir on storage.objects for insert to authenticated
  with check (bucket_id = 'archivos' and (public.es_miembro(((storage.foldername(name))[1])::bigint)
    or ((storage.foldername(name))[2] = 'emp' and (storage.foldername(name))[3] = auth.uid()::text
        and public.mi_emprendedora(((storage.foldername(name))[1])::bigint) is not null)));
create policy archivos_ver on storage.objects for select to authenticated
  using (bucket_id = 'archivos' and (public.es_miembro(((storage.foldername(name))[1])::bigint)
    or ((storage.foldername(name))[2] = 'emp' and (storage.foldername(name))[3] = auth.uid()::text)));

create or replace function public.stock_pedido(p_local bigint)
returns table(producto_id bigint, modulo text, codigo text, nombre text, unidad text, precio numeric, disp numeric, orden int)
language sql stable security definer set search_path = public as $$
  select s.producto_id, s.modulo, s.codigo, s.nombre, s.unidad, s.precio, s.stock - s.reservado, s.orden
  from public.stock s
  where s.local_id = p_local and s.modulo in ('viabana','insumo') and s.activo
    and (public.es_miembro(p_local) or public.mi_emprendedora(p_local) is not null)
  order by s.modulo desc, s.orden, s.nombre
$$;

drop function if exists public.cargar_pedido(bigint,text,jsonb,text,numeric,text,text,text);
create or replace function public.cargar_pedido(p_local bigint, p_emprendedora text, p_items jsonb, p_flamingo text default null,
  p_total numeric default null, p_entrega text default null, p_texto text default null, p_nota text default null, p_comprobante text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_emp public.emprendedoras; v_id bigint; it jsonb; v_prod public.productos; v_cant numeric; v_disp numeric; v_es_emp boolean;
begin
  v_es_emp := not public.es_miembro(p_local);
  if v_es_emp and coalesce(public.mi_emprendedora(p_local),'#') <> p_emprendedora then raise exception 'Sin permiso en este local'; end if;
  if v_es_emp and p_comprobante is null then raise exception 'Falta la foto del comprobante de pago'; end if;
  select * into v_emp from public.emprendedoras where local_id = p_local and numero = p_emprendedora;
  if v_emp.numero is null then raise exception 'La emprendedora % no está cargada', p_emprendedora; end if;
  if not v_emp.habilitada then raise exception '% no está habilitada para pedir: %', v_emp.nombre, coalesce(v_emp.motivo_bloqueo,'bloqueada'); end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'El pedido está vacío'; end if;
  if nullif(trim(p_flamingo),'') is not null and exists (select 1 from public.pedidos where local_id = p_local and numero_flamingo = trim(p_flamingo) and estado <> 'anulado') then
    raise exception 'El pedido Flamingo % ya está cargado', p_flamingo; end if;
  perform pg_advisory_xact_lock(p_local);
  insert into public.pedidos(local_id, emprendedora, numero_flamingo, total_flamingo, forma_entrega, texto_original, nota, comprobante_path)
  values (p_local, p_emprendedora, nullif(trim(p_flamingo),''), p_total, p_entrega, p_texto, nullif(trim(p_nota),''), p_comprobante) returning id into v_id;
  for it in select * from jsonb_array_elements(p_items) loop
    v_cant := (it->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad inválida'; end if;
    select * into v_prod from public.productos where id = (it->>'producto_id')::bigint and local_id = p_local and modulo in ('viabana','insumo') and activo;
    if v_prod.id is null then raise exception 'Producto no disponible'; end if;
    insert into public.pedido_items(pedido_id, producto_id, cantidad, precio)
    values (v_id, v_prod.id, v_cant, case when v_prod.modulo='insumo' then v_prod.precio else (it->>'precio')::numeric end);
    if v_prod.modulo = 'viabana' then
      v_disp := public.disponible(v_prod.id);
      if v_disp < 0 then raise exception 'No hay stock suficiente de %: quedan % disponibles', v_prod.nombre, greatest(v_disp + v_cant,0); end if;
    end if;
  end loop;
  return v_id;
end $$;

create or replace function public.editar_pedido(p_pedido bigint, p_items jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v public.pedidos; it jsonb; v_prod public.productos; v_cant numeric; v_disp numeric;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.es_miembro(v.local_id) then raise exception 'Pedido inexistente'; end if;
  if v.estado not in ('pendiente','cargado') then raise exception 'Solo se editan pedidos sin entregar'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'El pedido no puede quedar vacío'; end if;
  perform pg_advisory_xact_lock(v.local_id);
  delete from public.pedido_items where pedido_id = p_pedido;
  for it in select * from jsonb_array_elements(p_items) loop
    v_cant := (it->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad inválida'; end if;
    select * into v_prod from public.productos where id = (it->>'producto_id')::bigint and local_id = v.local_id and modulo in ('viabana','insumo');
    if v_prod.id is null then raise exception 'Producto no disponible'; end if;
    insert into public.pedido_items(pedido_id, producto_id, cantidad, precio) values (p_pedido, v_prod.id, v_cant, v_prod.precio);
    if v_prod.modulo = 'viabana' then
      v_disp := public.disponible(v_prod.id);
      if v_disp < 0 then raise exception 'No hay stock suficiente de %: quedan % disponibles', v_prod.nombre, greatest(v_disp + v_cant,0); end if;
    end if;
  end loop;
  update public.pedidos set nota = coalesce(nota||' · ','')||'Editado '||to_char(now() at time zone 'America/Argentina/Buenos_Aires','DD/MM HH24:MI') where id = p_pedido;
end $$;

drop function if exists public.registrar_venta(bigint,text,text,jsonb);
create or replace function public.registrar_venta(p_local bigint, p_medio text, p_items jsonb, p_canal text default 'mostrador', p_cliente text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint; it jsonb; v_total numeric := 0; v_prod public.productos; v_cant numeric; v_items jsonb := '[]'::jsonb; v_precio numeric; v_mods text[] := '{}';
begin
  if not public.es_miembro(p_local) then raise exception 'Sin permiso en este local'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'El ticket está vacío'; end if;
  perform pg_advisory_xact_lock(p_local);
  insert into public.ventas(local_id, categoria, medio_pago, canal, cliente, total)
  values (p_local, 'efectivo', coalesce(p_medio,'efectivo'), coalesce(p_canal,'mostrador'), nullif(trim(p_cliente),''), 0) returning id into v_id;
  for it in select * from jsonb_array_elements(p_items) loop
    v_cant := (it->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad inválida'; end if;
    if (it->>'producto_id') is not null then
      select * into v_prod from public.productos where id = (it->>'producto_id')::bigint and local_id = p_local and modulo in ('coca','grido') and activo;
      if v_prod.id is null then raise exception 'Producto no disponible'; end if;
      v_precio := coalesce(v_prod.precio, 0);
      v_mods := v_mods || v_prod.modulo;
      if v_prod.modulo = 'coca' then
        insert into public.movimientos(local_id, producto_id, cantidad, tipo, venta_id, nota)
        values (p_local, v_prod.id, -v_cant, 'venta', v_id, 'Ticket de retiro #'||v_id);
      end if;
      v_items := v_items || jsonb_build_object('producto_id', v_prod.id, 'nombre', v_prod.nombre, 'cantidad', v_cant, 'precio', v_precio);
    else
      v_precio := coalesce((it->>'precio')::numeric, 0);
      v_mods := v_mods || 'otro'::text;
      v_items := v_items || jsonb_build_object('nombre', coalesce(nullif(trim(it->>'nombre'),''),'Varios'), 'cantidad', v_cant, 'precio', v_precio);
    end if;
    v_total := v_total + v_cant * v_precio;
  end loop;
  update public.ventas set items = v_items, total = v_total,
    categoria = case when v_mods <@ array['coca'] then 'coca' when v_mods <@ array['grido'] then 'helado' when v_mods <@ array['otro'] then 'efectivo' else 'mixto' end
  where id = v_id;
  return v_id;
end $$;

do $$ declare f text; begin
  foreach f in array array['cargar_pedido(bigint,text,jsonb,text,numeric,text,text,text,text)','editar_pedido(bigint,jsonb)',
    'registrar_venta(bigint,text,jsonb,text,text)','stock_pedido(bigint)','mi_emprendedora(bigint)'] loop
    execute format('revoke execute on function public.%s from anon, public', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;

-- ===== v3 (2026-12-22): datos de delivery =====
alter table public.ventas add column if not exists direccion text, add column if not exists telefono text, add column if not exists entrega_hora text;
create or replace function public.registrar_venta(p_local bigint, p_medio text, p_items jsonb, p_canal text, p_cliente text, p_direccion text, p_telefono text, p_hora text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  v_id := public.registrar_venta(p_local, p_medio, p_items, p_canal, p_cliente);
  update public.ventas set direccion = nullif(trim(p_direccion),''), telefono = nullif(trim(p_telefono),''), entrega_hora = nullif(trim(p_hora),'') where id = v_id;
  return v_id;
end $$;
revoke execute on function public.registrar_venta(bigint,text,jsonb,text,text,text,text,text) from anon, public;
grant execute on function public.registrar_venta(bigint,text,jsonb,text,text,text,text,text) to authenticated, service_role;

-- ===== v4 (2026-12-22): Club Grido =====
alter table public.ventas add column if not exists club_grido text;
create or replace function public.registrar_venta(p_local bigint, p_medio text, p_items jsonb, p_canal text, p_cliente text, p_direccion text, p_telefono text, p_hora text, p_club text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  v_id := public.registrar_venta(p_local, p_medio, p_items, p_canal, p_cliente, p_direccion, p_telefono, p_hora);
  update public.ventas set club_grido = nullif(trim(p_club),'') where id = v_id;
  return v_id;
end $$;
revoke execute on function public.registrar_venta(bigint,text,jsonb,text,text,text,text,text,text) from anon, public;
grant execute on function public.registrar_venta(bigint,text,jsonb,text,text,text,text,text,text) to authenticated, service_role;

-- ===== v5 (2026-12-23): compra del Marketplace y entrega por excepción =====
alter table public.pedidos add column if not exists mkt_compra text, add column if not exists mkt_orden text, add column if not exists mkt_envio text, add column if not exists mkt_total numeric(14,2), add column if not exists entrega_excepcion text;
create or replace function public.entregar_pedido(p_pedido bigint, p_firma text, p_recibio text, p_excepcion text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or not public.es_miembro(v.local_id) then raise exception 'Pedido inexistente'; end if;
  if p_firma is null or length(p_firma) < 100 then raise exception 'Falta la firma'; end if;
  if coalesce(trim(p_recibio),'') = '' then raise exception 'Falta el nombre de quien recibe'; end if;
  if v.estado not in ('pendiente','cargado') then raise exception 'El pedido ya está %', v.estado; end if;
  if v.comprobante_path is null and coalesce(trim(p_excepcion),'') = '' then raise exception 'Falta el comprobante de pago. Para entregar igual, escribí el motivo de la excepción'; end if;
  update public.pedidos set estado='entregado', entregado_en=now(), entregado_por=auth.uid(), firma=p_firma, recibio_nombre=trim(p_recibio),
    entrega_excepcion = case when v.comprobante_path is null then trim(p_excepcion) end where id = p_pedido;
  insert into public.movimientos(local_id, producto_id, cantidad, tipo, pedido_id, nota, usuario)
  select v.local_id, producto_id, -cantidad, 'entrega', p_pedido, 'Entrega pedido #'||p_pedido||' a '||v.emprendedora, auth.uid()
  from public.pedido_items where pedido_id = p_pedido;
end $$;
revoke execute on function public.entregar_pedido(bigint,text,text,text) from anon, public;
grant execute on function public.entregar_pedido(bigint,text,text,text) to authenticated, service_role;

-- ===== v6 (2026-12-23): caja simplificada, retiros y gastos =====
-- tabla caja_movs (retiro|gasto con categoría, monto, firma), columnas caja_cierres.numero_turno y desde,
-- RPC caja_actual(p_local) y cerrar_caja(...): el efectivo vendido, retiros y gastos se calculan en la base desde el último cierre.
-- (SQL completo aplicado en producción el 2026-12-23; ver historial del proyecto)

-- ===== v7 (2026-12-23): la emprendedora anula su pedido mientras está pendiente =====
create or replace function public.anular_mi_pedido(p_pedido bigint, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.pedidos;
begin
  select * into v from public.pedidos where id = p_pedido for update;
  if v.id is null or v.emprendedora is distinct from public.mi_emprendedora(v.local_id) then raise exception 'Pedido inexistente'; end if;
  if v.estado <> 'pendiente' then raise exception 'Este pedido ya se está preparando. Para cambiarlo, comunicate con el local'; end if;
  update public.pedidos set estado = 'anulado', motivo_anulacion = 'Anulado por la emprendedora: '||coalesce(nullif(trim(p_motivo),''),'sin motivo') where id = p_pedido;
end $$;
revoke execute on function public.anular_mi_pedido(bigint,text) from anon, public;
grant execute on function public.anular_mi_pedido(bigint,text) to authenticated, service_role;

-- ===== v8 (2026-12-23): aviso de retiro =====
alter table public.pedidos add column if not exists retiro_desde timestamptz, add column if not exists retiro_nota text;
