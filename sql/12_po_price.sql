-- ราคาในใบสั่งซื้อ: ให้เห็นต้นทุนได้เฉพาะ ADMIN ใช้กับฐานจริงแล้ว: migration po_price_admin_only (25 ธ.ค. 2026)
begin;

-- 1) ราคาจาก API เมล็ด ส่งให้เฉพาะ ADMIN
do $m$
declare d text;
begin
  d := pg_get_functiondef('public._bean_json(beans_master)'::regprocedure);
  d := replace(d, $q$'pricePerBag', b.price_per_bag,$q$, $q$'pricePerBag', case when public.is_admin() then b.price_per_bag end,$q$);
  d := replace(d, 'IMMUTABLE', 'STABLE');
  if position('is_admin' in d) = 0 then raise exception 'แก้ _bean_json ไม่สำเร็จ'; end if;
  execute d;

  -- ประวัติการแก้ไขเมล็ดมีราคาติดอยู่ ตัดออกสำหรับคนที่ไม่ใช่ ADMIN
  d := pg_get_functiondef('public.api_getactivitylog(jsonb)'::regprocedure);
  d := replace(d, $q$'action', action, 'details', details)$q$,
    $q$'action', action, 'details', case when v_u.role = 'ADMIN' then details else regexp_replace(details, '"pricePerBag": *("[^"]*"|[0-9.]+|null)(, )?', '', 'g') end)$q$);
  if position('pricePerBag' in d) = 0 then raise exception 'แก้ api_getactivitylog ไม่สำเร็จ'; end if;
  execute d;
end $m$;

-- ชื่อซัพพลายเออร์บนใบสั่งซื้อ
do $m$
declare d text;
begin
  d := pg_get_functiondef('public._po_row(beans_master,numeric)'::regprocedure);
  if position($q$'supplier'$q$ in d) = 0 then
    d := replace(d, $q$'beanName', b.bean_name,$q$, $q$'beanName', b.bean_name, 'supplier', b.supplier,$q$);
    if position($q$'supplier'$q$ in d) = 0 then raise exception 'แก้ _po_row ไม่สำเร็จ'; end if;
    execute d;
  end if;
  d := pg_get_functiondef('public.api_getpurchaseorders(jsonb)'::regprocedure);
  if position($q$'supplier'$q$ in d) = 0 then
    d := replace(d, $q$'actualOrderGram', o.actual_order_gram,$q$, $q$'actualOrderGram', o.actual_order_gram, 'supplier', m.supplier,$q$);
    if position($q$'supplier'$q$ in d) = 0 then raise exception 'แก้ api_getpurchaseorders ไม่สำเร็จ'; end if;
    execute d;
  end if;
end $m$;

-- 2) ราคาสำหรับใบสั่งซื้อ
create or replace function public.api_getpoprices(a jsonb) returns jsonb
language plpgsql security definer set search_path to 'public' as $f$
begin
  perform _require(array['ADMIN']);
  return (select coalesce(jsonb_object_agg(bean_id, price_per_bag), '{}'::jsonb) from beans_master);
end $f$;
revoke all on function public.api_getpoprices(jsonb) from public, anon, authenticated;

-- 3) ปิดทางอ้อม: _bean() คืนทั้งแถว (มีราคา) และเรียกตรงได้
revoke execute on function public._bean(text) from public, anon, authenticated;

-- 4) อ่านตาราง beans_master ตรงๆ ได้ทุกคอลัมน์ยกเว้นราคา
revoke select on public.beans_master from anon, authenticated;
do $m$
begin
  execute (select 'grant select (' || string_agg(quote_ident(column_name), ', ') || ') on public.beans_master to authenticated'
    from information_schema.columns
    where table_schema = 'public' and table_name = 'beans_master' and column_name <> 'price_per_bag');
end $m$;

commit;
