-- 1) ธีมที่เปิดให้ใช้ (แอดมินตั้งค่า)
insert into settings (key, value, description) values ('EnabledThemes', 'original,simple,fresh', 'ธีมที่เปิดให้ผู้ใช้เลือก คั่นด้วย comma')
on conflict (key) do nothing;

create or replace function api_setenabledthemes(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_list text[]; v_t text; v_out text[] := '{}';
begin
  perform _require(array['ADMIN']);
  select array_agg(x) into v_list from jsonb_array_elements_text(coalesce(a -> 0, '[]'::jsonb)) x;
  foreach v_t in array array['original','simple','fresh'] loop
    if v_t = any (coalesce(v_list, '{}')) then v_out := v_out || v_t; end if;
  end loop;
  if array_length(v_out, 1) is null then raise exception 'ต้องเปิดใช้ธีมอย่างน้อย 1 ธีม'; end if;
  insert into settings (key, value, description) values ('EnabledThemes', array_to_string(v_out, ','), 'ธีมที่เปิดให้ผู้ใช้เลือก คั่นด้วย comma')
  on conflict (key) do update set value = excluded.value;
  perform _audit('UPDATE_THEMES', 'SETTINGS', 'EnabledThemes', 'ธีมที่เปิดใช้: ' || array_to_string(v_out, ', '));
  return jsonb_build_object('success', true, 'themes', to_jsonb(v_out));
end $$;

-- 2) แอดมินแก้ไข/ยกเลิกใบสั่งซื้อ
create or replace function api_updatepurchaseorder(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_oid text; v_o purchase_orders; v_b beans_master; v_qty numeric; v_chg text[] := '{}';
begin
  v_u := _require(array['ADMIN']);
  v_oid := _need(v_d, 'orderId', 'OrderID');
  select * into v_o from purchase_orders where order_id = v_oid;
  if not found then raise exception 'ไม่พบรายการสั่งซื้อนี้'; end if;
  if v_o.status in ('RECEIVED', 'CANCELLED') then raise exception 'รายการนี้% แล้ว แก้ไขไม่ได้', case v_o.status when 'RECEIVED' then 'รับสินค้าครบ' else 'ยกเลิก' end; end if;
  perform pg_advisory_xact_lock(hashtext('po'));
  v_b := _bean(v_o.bean_id);
  if v_d ? 'actualOrderBagQty' then
    v_qty := _num(v_d ->> 'actualOrderBagQty', 'จำนวนถุงที่สั่ง');
    if v_qty is null or v_qty <= 0 then raise exception 'จำนวนถุงที่สั่งต้องมากกว่า 0 (ถ้าไม่สั่งแล้วให้กดยกเลิก)'; end if;
    update purchase_orders set actual_order_bag_qty = v_qty, actual_order_gram = v_qty * coalesce(nullif(v_b.bag_size_gram, 0), 1) where order_id = v_oid;
    v_chg := v_chg || ('จำนวน ' || v_o.actual_order_bag_qty || ' → ' || v_qty || ' ถุง');
  end if;
  if v_d ? 'expectedReceiveDate' then
    update purchase_orders set expected_receive_date = nullif(v_d ->> 'expectedReceiveDate', '')::date where order_id = v_oid;
    v_chg := v_chg || 'วันที่คาดว่าจะได้รับ';
  end if;
  if v_d ? 'note' then
    update purchase_orders set note = _clean(v_d ->> 'note') where order_id = v_oid;
    v_chg := v_chg || 'หมายเหตุ';
  end if;
  perform _audit('UPDATE_PURCHASE_ORDER', 'PURCHASE_ORDER', v_oid, v_b.bean_name || ' แก้ไข ' || array_to_string(v_chg, ', '));
  return jsonb_build_object('success', true, 'message', 'แก้ไขใบสั่งซื้อ ' || v_b.bean_name || ' เรียบร้อย');
end $$;

create or replace function api_cancelpurchaseorder(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_oid text := a -> 0 ->> 'orderId'; v_o purchase_orders; v_b beans_master;
begin
  v_u := _require(array['ADMIN']);
  select * into v_o from purchase_orders where order_id = v_oid;
  if not found then raise exception 'ไม่พบรายการสั่งซื้อนี้'; end if;
  if v_o.status = 'CANCELLED' then raise exception 'รายการนี้ถูกยกเลิกไปแล้ว'; end if;
  if v_o.status in ('RECEIVED', 'PARTIALLY_RECEIVED') then raise exception 'รายการนี้รับสินค้าเข้าแล้ว ยกเลิกไม่ได้'; end if;
  perform pg_advisory_xact_lock(hashtext('po'));
  v_b := _bean(v_o.bean_id);
  update purchase_orders set status = 'CANCELLED' where order_id = v_oid;
  perform _audit('CANCEL_PURCHASE_ORDER', 'PURCHASE_ORDER', v_oid, v_b.bean_name || ' ยกเลิกใบสั่ง ' || v_o.actual_order_bag_qty || ' ถุง');
  return jsonb_build_object('success', true, 'message', 'ยกเลิกใบสั่งซื้อ ' || v_b.bean_name || ' เรียบร้อย');
end $$;

-- 3) Log ประวัติการบันทึกใต้ทุกเมนู
create or replace function api_getactivitylog(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_page text := a ->> 0; v_actions text[];
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  if not (_pages_for(v_u.role) ? v_page) then return '[]'::jsonb; end if;
  v_actions := case v_page
    when 'dashboard' then array['RECEIVE_STOCK','OPEN_BAG','RECORD_WASTE','DAILY_CLOSING','UPDATE_DAILY_CLOSING','STOCK_COUNT']
    when 'receiveStock' then array['RECEIVE_STOCK']
    when 'openBag' then array['OPEN_BAG']
    when 'wasteLog' then array['RECORD_WASTE']
    when 'dailyClosing' then array['DAILY_CLOSING','UPDATE_DAILY_CLOSING']
    when 'purchaseOrder' then array['CREATE_PURCHASE_ORDER','UPDATE_PURCHASE_ORDER','CANCEL_PURCHASE_ORDER','RECEIVE_PURCHASE_ORDER']
    when 'stockCount' then array['STOCK_COUNT']
    when 'beanMaster' then array['CREATE_BEAN','UPDATE_BEAN']
    when 'userManagement' then array['CREATE_USER','UPDATE_USER','RESET_PASSWORD','UPDATE_ROLE_PERMISSIONS','UPDATE_THEMES']
    else array[]::text[] end;
  return coalesce((select jsonb_agg(x order by x ->> 'dateTime' desc) from (
    select jsonb_build_object('dateTime', date_time, 'userName', user_name, 'action', action, 'details', details) x
    from audit_log where action = any (v_actions) order by date_time desc limit 15) q), '[]'::jsonb);
end $$;

-- สิทธิ์ตามหน้า: เพิ่ม cancelpurchaseorder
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
    when 'cancelpurchaseorder' then 'purchaseOrder'
    when 'receivepurchaseorder' then 'purchaseOrder'
    when 'getpurchaseorders' then 'purchaseOrder'
    when 'createstockcount' then 'stockCount'
    when 'gettransactionhistory' then 'stockCount'
    when 'getallbeans' then 'beanMaster'
    when 'createbean' then 'beanMaster'
    when 'updatebean' then 'beanMaster'
    else null end $$;

-- 8) ใบสั่งซื้อเป็นใบเดียว (batch_id) และยกเลิก/ลบทั้งใบ — ดู migration po_batch_cancel_whole
-- alter table purchase_orders add column batch_id text; api_createpurchaseorder รับ batchId;
-- api_getpurchaseorders คืน batchId/createdBy; api_cancelpurchaseorder ยกเลิกทุกรายการใน batch
