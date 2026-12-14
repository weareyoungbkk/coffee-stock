-- เมนู "บันทึกของเสีย" แยกหน้า: สิทธิ์ wasteLog + api_getwastelog
insert into role_permissions (role, page, allowed) values ('STAFF','wasteLog',true),('HEAD_BAR','wasteLog',true)
on conflict (role, page) do nothing;

create or replace function _fn_page(p_fn text) returns text language sql immutable as $$
  select case lower(p_fn)
    when 'getdashboarddata' then 'dashboard'
    when 'receivestock' then 'receiveStock'
    when 'openbag' then 'openBag'
    when 'recordwaste' then 'wasteLog'
    when 'getwastelog' then 'wasteLog'
    when 'getdailyclosingdata' then 'dailyClosing'
    when 'recorddailyclosing' then 'dailyClosing'
    when 'updatedailyclosing' then 'dailyClosing'
    when 'getweeklyusagereport' then 'weeklyReport'
    when 'exportweeklyreportcsv' then 'weeklyReport'
    when 'calculaterecommendedorders' then 'purchaseOrder'
    when 'createpurchaseorder' then 'purchaseOrder'
    when 'updatepurchaseorder' then 'purchaseOrder'
    when 'receivepurchaseorder' then 'purchaseOrder'
    when 'getpurchaseorders' then 'purchaseOrder'
    when 'createstockcount' then 'stockCount'
    when 'gettransactionhistory' then 'stockCount'
    when 'getallbeans' then 'beanMaster'
    when 'createbean' then 'beanMaster'
    when 'updatebean' then 'beanMaster'
    else null end $$;

create or replace function _pages_for(p_role text) returns jsonb language sql stable security definer set search_path = public as $$
  select case when p_role = 'ADMIN'
    then '["dashboard","receiveStock","openBag","wasteLog","dailyClosing","weeklyReport","purchaseOrder","stockCount","beanMaster","userManagement"]'::jsonb
    else coalesce((select jsonb_agg(page order by page) from role_permissions where role = p_role and allowed), '[]'::jsonb) end $$;

create or replace function api_setrolepermissions(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_role text := a -> 0 ->> 'role'; v_pages jsonb := coalesce(a -> 0 -> 'pages', '[]'::jsonb); p text;
begin
  perform _require(array['ADMIN']);
  if v_role not in ('STAFF','HEAD_BAR') then raise exception 'บทบาทไม่ถูกต้อง'; end if;
  foreach p in array array['dashboard','receiveStock','openBag','wasteLog','dailyClosing','weeklyReport','purchaseOrder','stockCount','beanMaster'] loop
    insert into role_permissions (role, page, allowed) values (v_role, p, v_pages ? p)
    on conflict (role, page) do update set allowed = excluded.allowed;
  end loop;
  perform _audit('UPDATE_ROLE_PERMISSIONS', 'ROLE', v_role, v_pages::text);
  return _pages_for(v_role);
end $$;

-- รายการของเสียล่าสุด (30 วัน) พร้อมสรุปวันนี้
create or replace function api_getwastelog(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform _require(array['STAFF','HEAD_BAR','ADMIN']);
  return coalesce((select jsonb_agg(x order by x->>'dateTime' desc) from (
    select jsonb_build_object('id', t.transaction_id, 'dateTime', t.date_time, 'businessDate', t.business_date,
      'beanId', t.bean_id, 'beanName', coalesce(b.bean_name, t.bean_id), 'weightGram', t.quantity_gram,
      'note', t.note, 'userName', t.user_name) x
    from stock_transactions t left join beans_master b on b.bean_id = t.bean_id
    where t.transaction_type = 'WASTE' and not coalesce(t.is_cancelled, false)
      and t.business_date >= _bkk_today() - 30
    order by t.date_time desc limit 100) q), '[]'::jsonb);
end $$;
