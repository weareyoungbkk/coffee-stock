-- เมล็ดหนึ่ง (แต่ละขนาดถุง) มีชื่อสั่งซื้อได้หลายชื่อ: short_name = ชื่อหลักที่ติ๊ก, order_names = ตัวเลือกทั้งหมด
-- ใบสั่งซื้อเก็บชื่อที่เลือกไว้ใน purchase_orders.order_name (ใบเก่าใช้ชื่อหลักเหมือนเดิม)
begin;

alter table beans_master add column if not exists order_names text[] not null default '{}';
alter table purchase_orders add column if not exists order_name text;
update beans_master set order_names = array[short_name]
 where order_names = '{}' and coalesce(short_name, '') not in ('', bean_name);

create or replace function _names(p jsonb) returns text[]
language sql immutable as $$
  select coalesce(array_agg(n order by i), '{}') from (
    select _clean(x) n, min(o) i from jsonb_array_elements_text(coalesce(p, '[]')) with ordinality t(x, o)
    where _clean(x) <> '' group by 1) q $$;
revoke execute on function _names(jsonb) from public, anon, authenticated;

do $m$
declare r record; d text;
begin
  for r in select * from (values
    ('_bean_json(beans_master)', $q$'shortName', b.short_name,$q$, $q$'shortName', b.short_name, 'orderNames', to_jsonb(b.order_names),$q$),
    ('_po_row(beans_master,numeric)', $q$'supplier', b.supplier,$q$, $q$'supplier', b.supplier, 'orderNames', to_jsonb(b.order_names),$q$),
    ('api_updatebean(jsonb)', $q$short_name = case when v_d ? 'shortName'$q$,
      $q$order_names = case when v_d ? 'orderNames' then _names(v_d -> 'orderNames') else order_names end,
    short_name = case when v_d ? 'shortName'$q$),
    ('api_createbean(jsonb)', $q$perform _audit('CREATE_BEAN'$q$,
      $q$update beans_master set order_names = _names(v_d -> 'orderNames') where bean_id = v_id;
  perform _audit('CREATE_BEAN'$q$),
    ('api_createpurchaseorder(jsonb)', $q$perform _audit('CREATE_PURCHASE_ORDER'$q$,
      $q$update purchase_orders set order_name = coalesce(nullif(_clean(v_d ->> 'orderName'), ''), nullif(v_b.short_name, ''), v_b.bean_name) where order_id = v_id;
  perform _audit('CREATE_PURCHASE_ORDER'$q$),
    ('api_getpurchaseorders(jsonb)', $q$nullif(nullif(m.short_name, ''), m.bean_name)$q$,
      $q$nullif(nullif(coalesce(o.order_name, m.short_name), ''), m.bean_name)$q$)
  ) as t(f, old, new) loop
    d := pg_get_functiondef(r.f::regprocedure);
    if position(r.new in d) > 0 then continue; end if;
    if position(r.old in d) = 0 then raise exception 'แก้ % ไม่สำเร็จ: %', r.f, r.old; end if;
    execute replace(d, r.old, r.new);
  end loop;
end $m$;

commit;
