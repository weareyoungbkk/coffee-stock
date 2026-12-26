-- เมล็ดเดียวหลายขนาดถุง: แต่ละขนาดยังเป็นแถวเดิม (ถุงปิด ราคา ชื่อสั่งซื้อ แยกตามขนาด)
-- ผูกเข้ากับ "ขนาดหลัก" ด้วย main_bean_id ส่วนที่เปิดแล้ว ยอดใช้ และปิดร้าน อยู่ที่ขนาดหลักที่เดียว
begin;

alter table beans_master add column if not exists main_bean_id text references beans_master(bean_id);

create or replace function _size_sealed(p_bean text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(_loc_balance(bean_id, 'SEALED_BAG')), 0) from beans_master where main_bean_id = p_bean and active $$;

create or replace function _size_pending(p_bean text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select sum(case when coalesce(o.actual_order_gram, 0) <> 0 then o.actual_order_gram else coalesce(o.recommended_order_gram, 0) end)
      from purchase_orders o join beans_master m using (bean_id)
      where m.main_bean_id = p_bean and o.status in ('ORDERED', 'PARTIALLY_RECEIVED')), 0)
    + coalesce((select sum(t.bag_qty * t.bag_gram) from stock_transfers t join beans_master m on m.bean_id = t.to_bean
      where m.main_bean_id = p_bean and t.status = 'SENT'), 0) $$;

-- ตรวจนับทุกขนาดในครั้งเดียว: a[0] = {mainBeanId, openGram, reason, sizes:[{beanId, bags}]}
create or replace function api_countsizes(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_d jsonb := a -> 0; v_main text; v_s jsonb; v_b beans_master; v_bags numeric;
begin
  perform _require(array['HEAD_BAR', 'ADMIN']);
  v_main := _need(v_d, 'mainBeanId', 'ชนิดเมล็ดกาแฟ');
  perform _need(v_d, 'openGram', 'น้ำหนักส่วนที่เปิดใช้งานแล้ว');
  if (select count(*) from beans_master where active and (bean_id = v_main or main_bean_id = v_main))
     <> (select count(distinct x ->> 'beanId') from jsonb_array_elements(v_d -> 'sizes') x
         join beans_master m on m.bean_id = x ->> 'beanId' and m.active and (m.bean_id = v_main or m.main_bean_id = v_main)) then
    raise exception 'กรุณากรอกจำนวนถุงให้ครบทุกขนาด';
  end if;
  for v_s in select * from jsonb_array_elements(v_d -> 'sizes') loop
    v_b := _bean(v_s ->> 'beanId');
    if v_b.bean_id <> v_main and v_b.main_bean_id is distinct from v_main then raise exception 'ขนาดถุงไม่ตรงกับเมล็ด'; end if;
    v_bags := _num(_need(v_s, 'bags', 'จำนวนถุง'), 'จำนวนถุง');
    perform api_createstockcount(jsonb_build_array(jsonb_build_object('beanId', v_b.bean_id,
      'actualSealedBagGram', v_bags * v_b.bag_size_gram,
      'actualOpenPoolGram', case when v_b.bean_id = v_main then v_d ->> 'openGram' else '0' end,
      'reason', v_d ->> 'reason')));
  end loop;
  return jsonb_build_object('success', true, 'message', 'บันทึกผลตรวจนับทุกขนาดเรียบร้อย');
end $$;

revoke execute on function api_countsizes(jsonb), _size_sealed(text), _size_pending(text) from public, anon, authenticated;

do $m$
declare r record; d text;
begin
  for r in select * from (values
    ('_fn_page(text)', $q$when 'createstockcount' then 'stockCount'$q$,
      $q$when 'createstockcount' then 'stockCount' when 'countsizes' then 'stockCount'$q$),
    ('_bean_json(beans_master)', $q$'beanId', b.bean_id,$q$, $q$'beanId', b.bean_id, 'mainBeanId', b.main_bean_id,$q$),
    -- เปิดถุงขนาดอื่น: ย้ายถุงไปที่ขนาดหลักก่อน แล้วเปิดที่ขนาดหลัก
    ('api_openbag(jsonb)', $q$v_id := _tx(v_b.bean_id, 'OPEN_BAG',$q$,
      $q$if v_b.main_bean_id is not null then
    perform _tx(v_b.bean_id, 'SIZE_MOVE', v_total, 'SEALED_BAG', '', v_b.main_bean_id, 'เปิดถุงขนาด ' || v_b.bag_size_gram || ' g', _bkk_today());
    perform _tx(v_b.main_bean_id, 'SIZE_MOVE', v_total, '', 'SEALED_BAG', v_b.bean_id, 'เปิดถุงขนาด ' || v_b.bag_size_gram || ' g', _bkk_today());
  end if;
  v_id := _tx(coalesce(v_b.main_bean_id, v_b.bean_id), 'OPEN_BAG',$q$),
    ('_po_row(beans_master,numeric)', $q$v_rec := greatest(0,$q$,
      $q$v_cur := v_cur + _size_sealed(b.bean_id);
  v_pend := v_pend + _size_pending(b.bean_id);
  v_rec := greatest(0,$q$),
    ('api_getdailyclosingdata(jsonb)', $q$where b.active and b.branch_id = _branch()$q$,
      $q$where b.active and b.main_bean_id is null and b.branch_id = _branch()$q$),
    ('api_getshotdata(jsonb)', $q$from beans_master b where b.active and b.branch_id = _branch()$q$,
      $q$from beans_master b where b.active and b.main_bean_id is null and b.branch_id = _branch()$q$),
    ('api_getweeklyusagereport(jsonb)', $q$(_stock_obj(b.bean_id) ->> 'totalGram')::numeric$q$,
      $q$(_stock_obj(b.bean_id) ->> 'totalGram')::numeric + _size_sealed(b.bean_id)$q$),
    ('api_getweeklyusagereport(jsonb)', $q$from beans_master b where b.active and b.branch_id = _branch();$q$,
      $q$from beans_master b where b.active and b.main_bean_id is null and b.branch_id = _branch();$q$),
    ('api_getdashboarddata(jsonb)', $q$'totalStockGram', r.tot,$q$, $q$'totalStockGram', r.tot + _size_sealed(b.bean_id),$q$),
    ('api_getdashboarddata(jsonb)', $q$'sealedBagGram', (q.s ->> 'sealedBagGram')::numeric,$q$,
      $q$'sealedBagGram', (q.s ->> 'sealedBagGram')::numeric + _size_sealed(b.bean_id),$q$),
    ('api_getdashboarddata(jsonb)', $q$/ b.bag_size_gram) else 0 end,$q$,
      $q$/ b.bag_size_gram) else 0 end
        + coalesce((select sum(floor(_loc_balance(m.bean_id, 'SEALED_BAG') / nullif(m.bag_size_gram, 0))) from beans_master m where m.main_bean_id = b.bean_id and m.active), 0),$q$),
    ('api_getdashboarddata(jsonb)', $q$when r.tot <= r.th then 'RED'$q$, $q$when r.tot + _size_sealed(b.bean_id) <= r.th then 'RED'$q$),
    ('api_getdashboarddata(jsonb)', $q$when r.tot <= r.th * 1.5 then 'YELLOW'$q$, $q$when r.tot + _size_sealed(b.bean_id) <= r.th * 1.5 then 'YELLOW'$q$),
    ('api_getdashboarddata(jsonb)', $q$where b.active and b.branch_id = _branch()) z$q$,
      $q$where b.active and b.main_bean_id is null and b.branch_id = _branch()) z$q$)
  ) as t(f, old, new) loop
    d := pg_get_functiondef(r.f::regprocedure);
    if position(r.new in d) > 0 then continue; end if;
    if position(r.old in d) = 0 then raise exception 'แก้ % ไม่สำเร็จ: %', r.f, r.old; end if;
    execute replace(d, r.old, r.new);
  end loop;
end $m$;

commit;
