-- =====================================================
-- 02_api.sql  ย้ายกติกาจาก Apps Script (*.Service.gs) มาเป็นฟังก์ชันใน Postgres
-- รันใน Supabase > SQL Editor ทั้งไฟล์ (รันซ้ำได้)
-- หน้าเว็บเรียกผ่านฟังก์ชันเดียวชื่อ api(fn, args) ชื่อ fn ตรงกับชื่อฟังก์ชันเดิมใน .gs
-- =====================================================

-- ---------- ตัวช่วยทั่วไป ----------
create or replace function _bkk_today() returns date language sql stable as $$
  select (now() at time zone 'Asia/Bangkok')::date $$;

-- สัปดาห์ธุรกิจเริ่มวันเสาร์
create or replace function _week_start(p_d date) returns date language sql immutable as $$
  select p_d - ((extract(dow from p_d)::int - 6 + 7) % 7) $$;

create or replace function _clean(p_t text) returns text language sql immutable as $$
  select trim(regexp_replace(coalesce(p_t, ''), '[<>]', '', 'g')) $$;

create or replace function _fmt(p_g numeric) returns text language sql immutable as $$
  select case when abs(coalesce(p_g, 0)) >= 1000
    then to_char(round(coalesce(p_g, 0)), 'FM999,999,999,990') || ' g / ' || trim_scale(round(p_g / 1000, 2))::text || ' kg'
    else to_char(round(coalesce(p_g, 0)), 'FM999,999,999,990') || ' g' end $$;

create or replace function _need(p_d jsonb, p_k text, p_label text) returns text
language plpgsql immutable as $$
begin
  if p_d is null or p_d ->> p_k is null or p_d ->> p_k = '' then
    raise exception 'กรุณากรอก %', p_label;
  end if;
  return p_d ->> p_k;
end $$;

create or replace function _num(p_v text, p_label text) returns numeric
language plpgsql immutable as $$
declare v_n numeric;
begin
  begin v_n := p_v::numeric;
  exception when others then raise exception '% ต้องเป็นตัวเลขและไม่ติดลบ', p_label; end;
  if v_n < 0 then raise exception '% ต้องเป็นตัวเลขและไม่ติดลบ', p_label; end if;
  return v_n;
end $$;

-- ---------- ผู้ใช้ปัจจุบัน / สิทธิ์ ----------
create or replace function _me() returns users
language sql security definer stable set search_path = public as $$
  select * from users where lower(email) = lower(auth.jwt() ->> 'email') and active limit 1 $$;

create or replace function _require(p_roles text[]) returns users
language plpgsql security definer stable set search_path = public as $$
declare v_u users;
begin
  v_u := _me();
  if v_u.email is null then raise exception 'ไม่มีสิทธิ์เข้าใช้งานระบบ'; end if;
  if not (v_u.role = any (p_roles)) then
    raise exception 'คุณไม่มีสิทธิ์ทำรายการนี้ (ต้องการสิทธิ์: %)', array_to_string(p_roles, ', ');
  end if;
  return v_u;
end $$;

create or replace function _audit(p_action text, p_type text, p_id text, p_details text) returns void
language plpgsql security definer set search_path = public as $$
declare v_u users;
begin
  v_u := _me();
  insert into audit_log (log_id, date_time, user_email, user_name, action, entity_type, entity_id, details)
  values (gen_random_uuid()::text, now(), coalesce(v_u.email, 'unknown'), coalesce(v_u.display_name, 'unknown'),
          p_action, p_type, coalesce(p_id, ''), coalesce(p_details, ''));
end $$;

-- ---------- สต๊อก ----------
create or replace function _bean(p_id text) returns beans_master
language plpgsql stable security definer set search_path = public as $$
declare v_b beans_master;
begin
  select * into v_b from beans_master where bean_id = p_id;
  if not found then raise exception 'ไม่พบชนิดเมล็ดกาแฟที่ระบุ (BeanID: %)', p_id; end if;
  return v_b;
end $$;

-- ยอดคงเหลือของตำแหน่ง = รับเข้า - ตัดออก (ไม่นับรายการที่ยกเลิก)
create or replace function _loc_balance(p_bean text, p_loc text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(case when to_location = p_loc then quantity_gram else 0 end), 0)
       - coalesce(sum(case when from_location = p_loc then quantity_gram else 0 end), 0)
  from stock_transactions
  where bean_id = p_bean and not coalesce(is_cancelled, false) $$;

create or replace function _stock_obj(p_bean text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'sealedBagGram', x.s,
    'grinderHopperGram', case when x.c then 0 else x.o end,
    'opaqueContainerGram', case when x.c then x.o else 0 end,
    'totalGram', x.s + x.o)
  from (select _loc_balance(p_bean, 'SEALED_BAG') s,
               _loc_balance(p_bean, 'GRINDER_HOPPER') o,
               exists (select 1 from daily_closing d
                       where d.bean_id = p_bean and d.business_date = _bkk_today()) c) x $$;

create or replace function _bean_json(b beans_master) returns jsonb
language sql immutable as $$
  select jsonb_build_object(
    'beanId', b.bean_id, 'beanName', b.bean_name, 'shortName', b.short_name,
    'supplier', b.supplier, 'roastLevel', b.roast_level,
    'bagSizeGram', coalesce(b.bag_size_gram, 0), 'pricePerBag', b.price_per_bag,
    'safetyStockPercent', coalesce(b.safety_stock_percent, 0),
    'minimumStockGram', coalesce(b.minimum_stock_gram, 0),
    'leadTimeDays', coalesce(b.lead_time_days, 0),
    'displayOrder', coalesce(b.display_order, 0), 'active', coalesce(b.active, false)) $$;

create or replace function _tx(p_bean text, p_type text, p_qty numeric, p_from text, p_to text,
                               p_ref text, p_note text, p_date date) returns text
language plpgsql security definer set search_path = public as $$
declare v_u users; v_id text := gen_random_uuid()::text;
begin
  v_u := _me();
  insert into stock_transactions (transaction_id, date_time, business_date, bean_id, transaction_type,
    quantity_gram, from_location, to_location, reference_id, user_email, user_name, note, is_cancelled)
  values (v_id, now(), coalesce(p_date, _bkk_today()), p_bean, p_type, p_qty,
    coalesce(p_from, ''), coalesce(p_to, ''), coalesce(p_ref, ''), v_u.email, v_u.display_name,
    coalesce(p_note, ''), false);
  return v_id;
end $$;

create or replace function _adjust(p_bean text, p_diff numeric, p_ref text, p_note text, p_loc text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_diff > 0 then
    perform _tx(p_bean, 'STOCK_ADJUSTMENT', p_diff, '', p_loc, p_ref, p_note, null);
  else
    perform _tx(p_bean, 'STOCK_ADJUSTMENT', abs(p_diff), p_loc, '', p_ref, p_note, null);
  end if;
end $$;

create or replace function _sum_tx(p_bean text, p_date date, p_type text, p_to text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(quantity_gram), 0) from stock_transactions
  where bean_id = p_bean and business_date = p_date and transaction_type = p_type
    and not coalesce(is_cancelled, false) and (p_to is null or to_location = p_to) $$;

create or replace function _prev_closing(p_bean text, p_date date) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare v_w numeric;
begin
  select closing_weight_gram into v_w from daily_closing
   where bean_id = p_bean and business_date < p_date order by business_date desc limit 1;
  if not found then return _loc_balance(p_bean, 'GRINDER_HOPPER'); end if;
  return coalesce(v_w, 0);
end $$;

-- คำนวณยอดแนะนำสั่งซื้อของเมล็ด 1 ชนิด (PurchaseOrderService.calculateRecommendedOrders)
create or replace function _po_row(b beans_master, p_mult numeric) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_ls date := _week_start(_bkk_today()) - 7;
  v_le date := _week_start(_bkk_today()) - 1;
  v_prev numeric; v_avg numeric; v_fc numeric; v_ss numeric; v_cur numeric; v_pend numeric;
  v_rec numeric; v_bag numeric;
begin
  select coalesce(sum(calculated_usage_gram), 0) into v_prev from daily_closing
   where bean_id = b.bean_id and business_date between v_ls and v_le;
  select round(coalesce(sum(calculated_usage_gram), 0) / 4) into v_avg from daily_closing
   where bean_id = b.bean_id and business_date between v_ls - 21 and v_le;
  v_fc := round(v_prev * p_mult);
  v_ss := round(v_fc * coalesce(b.safety_stock_percent, 0) / 100);
  v_cur := _loc_balance(b.bean_id, 'SEALED_BAG') + _loc_balance(b.bean_id, 'GRINDER_HOPPER');
  select coalesce(sum(case when coalesce(actual_order_gram, 0) <> 0 then actual_order_gram
                           else coalesce(recommended_order_gram, 0) end), 0) into v_pend
    from purchase_orders where bean_id = b.bean_id and status in ('ORDERED', 'PARTIALLY_RECEIVED');
  v_rec := greatest(0, v_fc + v_ss - v_cur - v_pend);
  v_bag := coalesce(nullif(b.bag_size_gram, 0), 1);
  return jsonb_build_object(
    'beanId', b.bean_id, 'beanName', b.bean_name,
    'previousWeekUsageGram', v_prev, 'fourWeekAverageGram', v_avg,
    'forecastMultiplier', p_mult, 'forecastUsageGram', v_fc,
    'safetyStockPercent', coalesce(b.safety_stock_percent, 0), 'safetyStockGram', v_ss,
    'currentStockGram', v_cur, 'pendingStockGram', v_pend,
    'recommendedOrderGram', v_rec, 'bagSizeGram', v_bag, 'recommendedBagQty', ceil(v_rec / v_bag));
end $$;

-- =====================================================
-- ฟังก์ชัน api_* (ชื่อตรงกับฟังก์ชันเดิมใน Apps Script)
-- พารามิเตอร์ a = อาร์เรย์ของอาร์กิวเมนต์ที่หน้าเว็บส่งมา
-- =====================================================

-- ---------- ผู้ใช้ / ตั้งค่า ----------
create or replace function api_getcurrentuser(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_em text := lower(auth.jwt() ->> 'email'); v_u users;
begin
  if v_em is null then
    return jsonb_build_object('allowed', false, 'reason', 'ไม่พบ Email ผู้ใช้งาน กรุณาเข้าสู่ระบบ');
  end if;
  select * into v_u from users where lower(email) = v_em;
  if not found then
    return jsonb_build_object('allowed', false, 'email', v_em, 'reason', 'บัญชีนี้ยังไม่ได้รับสิทธิ์ใช้งานระบบ กรุณาติดต่อผู้ดูแลระบบ');
  end if;
  if not v_u.active then
    return jsonb_build_object('allowed', false, 'email', v_em, 'reason', 'บัญชีนี้ยังไม่ได้รับอนุมัติหรือถูกระงับการใช้งาน กรุณาติดต่อผู้ดูแลระบบ');
  end if;
  return jsonb_build_object('allowed', true, 'email', v_u.email,
    'displayName', coalesce(nullif(v_u.display_name, ''), v_u.email), 'role', v_u.role);
end $$;

create or replace function api_getsettings(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  return (select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) from settings);
end $$;

create or replace function api_listusers(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform _require(array['ADMIN']);
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'email', email, 'displayName', display_name, 'role', role,
      'active', coalesce(active, false), 'registered', auth_id is not null)
      order by display_name), '[]'::jsonb) from users);
end $$;

create or replace function api_updateuser(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_me users; v_d jsonb := a -> 0; v_email text; v_t users;
begin
  v_me := _require(array['ADMIN']);
  v_email := lower(_need(v_d, 'email', 'Email'));
  select * into v_t from users where lower(email) = v_email;
  if not found then raise exception 'ไม่พบผู้ใช้นี้ในระบบ'; end if;
  if v_d ? 'role' and (v_d ->> 'role') not in ('STAFF', 'HEAD_BAR', 'ADMIN') then
    raise exception 'สิทธิ์การใช้งานไม่ถูกต้อง';
  end if;
  if v_email = lower(v_me.email) and
     ((v_d ? 'role' and v_d ->> 'role' <> v_me.role) or (v_d ? 'active' and (v_d ->> 'active')::boolean = false)) then
    raise exception 'ไม่สามารถเปลี่ยนสิทธิ์หรือระงับบัญชีของตัวเองได้';
  end if;
  update users set
    display_name = case when v_d ? 'displayName' then _clean(v_d ->> 'displayName') else display_name end,
    role = case when v_d ? 'role' then v_d ->> 'role' else role end,
    active = case when v_d ? 'active' then (v_d ->> 'active')::boolean else active end,
    updated_at = now()
  where lower(email) = v_email;
  perform _audit('UPDATE_USER', 'USER', v_email, 'แก้ไขโดย ' || v_me.email || ' -> ' || v_d::text);
  return jsonb_build_object('success', true);
end $$;

create or replace function api_getauditlogs(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_f jsonb := coalesce(a -> 0, '{}'::jsonb);
begin
  perform _require(array['ADMIN']);
  return (select coalesce(jsonb_agg(q.x order by q.ts desc), '[]'::jsonb) from (
    select l.date_time ts, jsonb_build_object('LogID', l.log_id, 'DateTime', l.date_time,
      'UserEmail', l.user_email, 'UserName', l.user_name, 'Action', l.action,
      'EntityType', l.entity_type, 'EntityID', l.entity_id, 'Details', l.details) x
    from audit_log l
    where (v_f ->> 'entityType' is null or l.entity_type = v_f ->> 'entityType')
      and (v_f ->> 'startDate' is null or (l.date_time at time zone 'Asia/Bangkok')::date >= (v_f ->> 'startDate')::date)
      and (v_f ->> 'endDate' is null or (l.date_time at time zone 'Asia/Bangkok')::date <= (v_f ->> 'endDate')::date)
    order by l.date_time desc limit coalesce((v_f ->> 'limit')::int, 200)) q);
end $$;

-- ---------- เมล็ดกาแฟ (BeanService) ----------
create or replace function api_getactivebeans(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  return (select coalesce(jsonb_agg(_bean_json(b) order by coalesce(b.display_order, 0)), '[]'::jsonb)
          from beans_master b where b.active);
end $$;

create or replace function api_getallbeans(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform _require(array['HEAD_BAR', 'ADMIN']);
  return (select coalesce(jsonb_agg(_bean_json(b) order by coalesce(b.display_order, 0)), '[]'::jsonb)
          from beans_master b);
end $$;

create or replace function api_createbean(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_name text; v_bag numeric; v_id text := gen_random_uuid()::text;
begin
  v_u := _require(array['ADMIN']);
  v_name := _clean(_need(v_d, 'beanName', 'ชื่อเมล็ดกาแฟ'));
  perform _need(v_d, 'bagSizeGram', 'น้ำหนักต่อถุง');
  v_bag := _num(v_d ->> 'bagSizeGram', 'น้ำหนักต่อถุง');
  if v_bag <= 0 then raise exception 'น้ำหนักต่อถุงต้องมากกว่า 0'; end if;
  if exists (select 1 from beans_master
             where lower(regexp_replace(trim(bean_name), '\s+', ' ', 'g')) = lower(regexp_replace(v_name, '\s+', ' ', 'g'))) then
    raise exception 'มีชื่อเมล็ดกาแฟนี้อยู่ในระบบแล้ว: "%"', v_name;
  end if;
  perform pg_advisory_xact_lock(hashtext('beans'));
  insert into beans_master (bean_id, bean_name, short_name, supplier, roast_level, bag_size_gram, price_per_bag,
    safety_stock_percent, minimum_stock_gram, lead_time_days, display_order, active, updated_at, updated_by)
  values (v_id, v_name, coalesce(nullif(_clean(v_d ->> 'shortName'), ''), v_name),
    _clean(v_d ->> 'supplier'), _clean(v_d ->> 'roastLevel'), v_bag,
    case when coalesce(v_d ->> 'pricePerBag', '') = '' then null else _num(v_d ->> 'pricePerBag', 'ราคาต่อถุง') end,
    coalesce(nullif(v_d ->> 'safetyStockPercent', '')::numeric, 20),
    coalesce(nullif(v_d ->> 'minimumStockGram', '')::numeric, 0),
    coalesce(nullif(v_d ->> 'leadTimeDays', '')::int, 7),
    coalesce(nullif(v_d ->> 'displayOrder', '')::int, 999),
    coalesce((v_d ->> 'active')::boolean, true), now(), v_u.email);
  perform _audit('CREATE_BEAN', 'BEAN', v_id, v_name);
  return jsonb_build_object('success', true, 'beanId', v_id);
end $$;

create or replace function api_updatebean(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_id text; v_new text;
begin
  v_u := _require(array['ADMIN']);
  v_id := _need(v_d, 'beanId', 'BeanID');
  perform _bean(v_id);
  if v_d ? 'beanName' then
    v_new := _clean(v_d ->> 'beanName');
    if exists (select 1 from beans_master where bean_id <> v_id
               and lower(regexp_replace(trim(bean_name), '\s+', ' ', 'g')) = lower(regexp_replace(v_new, '\s+', ' ', 'g'))) then
      raise exception 'มีชื่อเมล็ดกาแฟนี้อยู่ในระบบแล้ว: "%"', v_new;
    end if;
  end if;
  update beans_master set
    bean_name = case when v_d ? 'beanName' then _clean(v_d ->> 'beanName') else bean_name end,
    short_name = case when v_d ? 'shortName' then _clean(v_d ->> 'shortName') else short_name end,
    supplier = case when v_d ? 'supplier' then _clean(v_d ->> 'supplier') else supplier end,
    roast_level = case when v_d ? 'roastLevel' then _clean(v_d ->> 'roastLevel') else roast_level end,
    bag_size_gram = case when v_d ? 'bagSizeGram' then _num(v_d ->> 'bagSizeGram', 'น้ำหนักต่อถุง') else bag_size_gram end,
    price_per_bag = case when v_d ? 'pricePerBag' then
        (case when coalesce(v_d ->> 'pricePerBag', '') = '' then null else _num(v_d ->> 'pricePerBag', 'ราคาต่อถุง') end)
        else price_per_bag end,
    safety_stock_percent = case when v_d ? 'safetyStockPercent' then _num(v_d ->> 'safetyStockPercent', 'Safety Stock %') else safety_stock_percent end,
    minimum_stock_gram = case when v_d ? 'minimumStockGram' then _num(v_d ->> 'minimumStockGram', 'จุดเตือนขั้นต่ำ') else minimum_stock_gram end,
    lead_time_days = case when v_d ? 'leadTimeDays' then _num(v_d ->> 'leadTimeDays', 'จำนวนวันเตรียมสต๊อก')::int else lead_time_days end,
    display_order = case when v_d ? 'displayOrder' then (v_d ->> 'displayOrder')::int else display_order end,
    active = case when v_d ? 'active' then (v_d ->> 'active')::boolean else active end,
    updated_at = now(), updated_by = v_u.email
  where bean_id = v_id;
  perform _audit('UPDATE_BEAN', 'BEAN', v_id, v_d::text);
  return jsonb_build_object('success', true);
end $$;

-- ---------- สต๊อก (StockService) ----------
create or replace function api_getstockbalance(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  return to_jsonb(_loc_balance(a ->> 0, 'SEALED_BAG') + _loc_balance(a ->> 0, 'GRINDER_HOPPER'));
end $$;

create or replace function api_getstockbalancebylocation(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  return _stock_obj(a ->> 0);
end $$;

create or replace function api_receivestock(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_b beans_master; v_qty numeric; v_w numeric; v_total numeric;
        v_date date; v_note text; v_id text;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  perform _need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ');
  perform _need(v_d, 'bagQty', 'จำนวนถุง');
  perform _need(v_d, 'weightPerBagGram', 'น้ำหนักต่อถุง');
  v_b := _bean(v_d ->> 'beanId');
  v_qty := _num(v_d ->> 'bagQty', 'จำนวนถุง');
  v_w := _num(v_d ->> 'weightPerBagGram', 'น้ำหนักต่อถุง');
  if v_qty <= 0 then raise exception 'จำนวนถุงต้องมากกว่า 0'; end if;
  if v_w <= 0 then raise exception 'น้ำหนักต่อถุงต้องมากกว่า 0'; end if;
  v_total := v_qty * v_w;
  v_date := coalesce(nullif(v_d ->> 'receivedDate', '')::date, _bkk_today());
  v_note := array_to_string(array_remove(array[
    case when coalesce(v_d ->> 'supplier', '') <> '' then 'ผู้จำหน่าย: ' || _clean(v_d ->> 'supplier') end,
    case when coalesce(v_d ->> 'lotNumber', '') <> '' then 'Lot: ' || _clean(v_d ->> 'lotNumber') end,
    case when coalesce(v_d ->> 'roastDate', '') <> '' then 'วันคั่ว: ' || (v_d ->> 'roastDate') end,
    case when coalesce(v_d ->> 'expiryDate', '') <> '' then 'วันหมดอายุ: ' || (v_d ->> 'expiryDate') end,
    case when coalesce(v_d ->> 'note', '') <> '' then _clean(v_d ->> 'note') end], null), ' | ');
  perform pg_advisory_xact_lock(hashtext('stock'));
  v_id := _tx(v_b.bean_id, 'RECEIVE', v_total, '', 'SEALED_BAG', v_d ->> 'poId', v_note, v_date);
  perform _audit('RECEIVE_STOCK', 'TRANSACTION', v_id,
    v_b.bean_name || ' ' || v_qty || ' ถุง รวม ' || v_total || ' g จาก ' || coalesce(nullif(v_d ->> 'supplier', ''), '-'));
  return jsonb_build_object('success', true, 'beanName', v_b.bean_name, 'bagQty', v_qty, 'totalGram', v_total,
    'message', 'บันทึกรับ ' || v_b.bean_name || ' จำนวน ' || v_qty || ' ถุง รวม ' || _fmt(v_total) || ' เรียบร้อย');
end $$;

create or replace function api_openbag(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_b beans_master; v_qty numeric; v_w numeric; v_total numeric;
        v_sealed numeric; v_id text;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  perform _need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ');
  perform _need(v_d, 'bagQty', 'จำนวนถุงที่เปิด');
  v_b := _bean(v_d ->> 'beanId');
  v_qty := _num(v_d ->> 'bagQty', 'จำนวนถุงที่เปิด');
  if v_qty <= 0 then raise exception 'จำนวนถุงที่เปิดต้องมากกว่า 0'; end if;
  v_w := coalesce(nullif(v_d ->> 'weightPerBagGram', '')::numeric, v_b.bag_size_gram);
  v_total := v_qty * v_w;
  perform pg_advisory_xact_lock(hashtext('stock'));
  v_sealed := _loc_balance(v_b.bean_id, 'SEALED_BAG');
  if v_total > v_sealed then
    raise exception 'สต๊อกถุงปิดไม่พอ (มีอยู่ % แต่ต้องการเปิด %)', _fmt(v_sealed), _fmt(v_total);
  end if;
  v_id := _tx(v_b.bean_id, 'OPEN_BAG', v_total, 'SEALED_BAG', 'GRINDER_HOPPER', '', _clean(v_d ->> 'note'), _bkk_today());
  perform _audit('OPEN_BAG', 'TRANSACTION', v_id, v_b.bean_name || ' เปิด ' || v_qty || ' ถุง รวม ' || v_total || ' g');
  return jsonb_build_object('success', true, 'beanName', v_b.bean_name, 'totalGram', v_total,
    'message', 'เปิดถุงใหม่ ' || v_b.bean_name || ' รวม ' || _fmt(v_total) || ' เรียบร้อย');
end $$;

create or replace function api_recordwaste(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_b beans_master; v_w numeric; v_open numeric; v_id text;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  perform _need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ');
  perform _need(v_d, 'weightGram', 'น้ำหนักของเสีย');
  perform _need(v_d, 'wasteType', 'ประเภทของเสีย');
  v_b := _bean(v_d ->> 'beanId');
  v_w := _num(v_d ->> 'weightGram', 'น้ำหนักของเสีย');
  if v_w <= 0 then raise exception 'น้ำหนักของเสียต้องมากกว่า 0'; end if;
  if not (v_d ->> 'wasteType' = any (array['เมล็ดหก', 'ใช้ปรับเครื่องบด', 'ใช้ทดลองสูตร', 'เมล็ดเสื่อมคุณภาพ', 'โอนให้สาขาอื่น', 'อื่น ๆ'])) then
    raise exception 'ประเภทของเสียไม่ถูกต้อง';
  end if;
  perform pg_advisory_xact_lock(hashtext('stock'));
  v_open := _loc_balance(v_b.bean_id, 'GRINDER_HOPPER');
  if v_w > v_open then
    raise exception 'น้ำหนักของเสียมากกว่าสต๊อกที่เปิดใช้งานอยู่ (มีอยู่ %)', _fmt(v_open);
  end if;
  v_id := _tx(v_b.bean_id, 'WASTE', v_w, 'GRINDER_HOPPER', 'WASTE', '',
    (v_d ->> 'wasteType') || case when coalesce(v_d ->> 'note', '') <> '' then ' | ' || _clean(v_d ->> 'note') else '' end,
    _bkk_today());
  perform _audit('RECORD_WASTE', 'TRANSACTION', v_id, v_b.bean_name || ' ' || (v_d ->> 'wasteType') || ' ' || v_w || ' g');
  return jsonb_build_object('success', true, 'message', 'บันทึกของเสีย ' || v_b.bean_name || ' ' || _fmt(v_w) || ' เรียบร้อย');
end $$;

create or replace function api_gettransactionhistory(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_f jsonb := coalesce(a -> 0, '{}'::jsonb);
begin
  perform _require(array['HEAD_BAR', 'ADMIN']);
  return (select coalesce(jsonb_agg(q.x order by q.ts desc), '[]'::jsonb) from (
    select t.date_time ts, jsonb_build_object(
      'transactionId', t.transaction_id, 'dateTime', t.date_time, 'businessDate', t.business_date,
      'beanId', t.bean_id, 'beanName', coalesce(m.bean_name, t.bean_id),
      'transactionType', t.transaction_type, 'quantityGram', t.quantity_gram,
      'fromLocation', t.from_location, 'toLocation', t.to_location, 'userName', t.user_name,
      'note', t.note, 'isCancelled', coalesce(t.is_cancelled, false),
      'cancellationReason', t.cancellation_reason) x
    from stock_transactions t left join beans_master m on m.bean_id = t.bean_id
    where (v_f ->> 'beanId' is null or t.bean_id = v_f ->> 'beanId')
      and (v_f ->> 'transactionType' is null or t.transaction_type = v_f ->> 'transactionType')
      and (v_f ->> 'startDate' is null or t.business_date >= (v_f ->> 'startDate')::date)
      and (v_f ->> 'endDate' is null or t.business_date <= (v_f ->> 'endDate')::date)
    order by t.date_time desc limit coalesce((v_f ->> 'limit')::int, 300)) q);
end $$;

-- หมายเหตุ: ของเดิมยกเลิกรายการแล้วสร้างรายการกลับด้านเพิ่มด้วย ทำให้ยอดถูกหักซ้ำสองรอบ
-- (รายการที่ยกเลิกไม่ถูกนับอยู่แล้ว) เวอร์ชันนี้จึงแค่ทำเครื่องหมายยกเลิก
create or replace function api_canceltransaction(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_id text := a ->> 0; v_reason text := _clean(a ->> 1); v_t stock_transactions;
begin
  v_u := _require(array['ADMIN']);
  if v_reason = '' then raise exception 'กรุณาระบุเหตุผลในการยกเลิกรายการ'; end if;
  perform pg_advisory_xact_lock(hashtext('stock'));
  select * into v_t from stock_transactions where transaction_id = v_id;
  if not found then raise exception 'ไม่พบรายการที่ต้องการยกเลิก'; end if;
  if coalesce(v_t.is_cancelled, false) then raise exception 'รายการนี้ถูกยกเลิกไปแล้ว'; end if;
  update stock_transactions set is_cancelled = true, cancelled_by = v_u.email,
    cancelled_at = now(), cancellation_reason = v_reason where transaction_id = v_id;
  perform _audit('CANCEL_TRANSACTION', 'TRANSACTION', v_id, v_reason);
  return jsonb_build_object('success', true);
end $$;

create or replace function api_createstockcount(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_b beans_master;
        v_ss numeric; v_so numeric; v_as numeric; v_ao numeric; v_sd numeric; v_od numeric;
        v_cid text := gen_random_uuid()::text; v_reason text;
begin
  v_u := _require(array['HEAD_BAR', 'ADMIN']);
  perform _need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ');
  if coalesce(v_d ->> 'actualSealedBagGram', '') = '' then raise exception 'กรุณากรอกจำนวนถุงที่ยังไม่เปิดที่นับได้จริง'; end if;
  if coalesce(v_d ->> 'actualOpenPoolGram', '') = '' then raise exception 'กรุณากรอกน้ำหนักส่วนที่เปิดใช้งานแล้วที่ชั่งได้จริง'; end if;
  v_b := _bean(v_d ->> 'beanId');
  v_as := _num(v_d ->> 'actualSealedBagGram', 'ถุงที่ยังไม่เปิดที่นับได้จริง');
  v_ao := _num(v_d ->> 'actualOpenPoolGram', 'น้ำหนักที่เปิดใช้งานแล้ว');
  v_reason := _clean(v_d ->> 'reason');
  perform pg_advisory_xact_lock(hashtext('stock'));
  v_ss := _loc_balance(v_b.bean_id, 'SEALED_BAG');
  v_so := _loc_balance(v_b.bean_id, 'GRINDER_HOPPER');
  v_sd := v_as - v_ss;
  v_od := v_ao - v_so;
  insert into stock_counts (count_id, count_date_time, bean_id, system_sealed_bag_gram, actual_sealed_bag_gram,
    sealed_bag_difference_gram, system_open_pool_gram, actual_open_pool_gram, open_pool_difference_gram,
    system_stock_gram, actual_stock_gram, difference_gram, reason, counted_by, approved_by)
  values (v_cid, now(), v_b.bean_id, v_ss, v_as, v_sd, v_so, v_ao, v_od,
    v_ss + v_so, v_as + v_ao, (v_as + v_ao) - (v_ss + v_so), v_reason, v_u.email,
    case when v_u.role = 'ADMIN' then v_u.email else '' end);
  if v_sd <> 0 then
    perform _adjust(v_b.bean_id, v_sd, v_cid, 'ปรับถุงยังไม่เปิดจากผลตรวจนับ: ' || coalesce(nullif(v_reason, ''), '-'), 'SEALED_BAG');
  end if;
  if v_od <> 0 then
    perform _adjust(v_b.bean_id, v_od, v_cid, 'ปรับส่วนเปิดใช้งานจากผลตรวจนับ: ' || coalesce(nullif(v_reason, ''), '-'), 'GRINDER_HOPPER');
  end if;
  perform _audit('STOCK_COUNT', 'STOCK_COUNT', v_cid,
    v_b.bean_name || ' ถุงยังไม่เปิด ระบบ=' || v_ss || ' นับจริง=' || v_as || ' ส่วนต่าง=' || v_sd ||
    ' | เปิดใช้งาน ระบบ=' || v_so || ' นับจริง=' || v_ao || ' ส่วนต่าง=' || v_od);
  return jsonb_build_object('success', true,
    'systemSealedBagGram', v_ss, 'actualSealedBagGram', v_as, 'sealedDiff', v_sd,
    'systemOpenPoolGram', v_so, 'actualOpenPoolGram', v_ao, 'openDiff', v_od,
    'message', v_b.bean_name || ' — ถุงยังไม่เปิด ' || case when v_sd >= 0 then '+' else '' end || _fmt(v_sd) ||
               ' / เปิดใช้งาน ' || case when v_od >= 0 then '+' else '' end || _fmt(v_od));
end $$;

create or replace function api_createstockadjustment(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_b beans_master; v_diff numeric; v_loc text;
begin
  v_u := _require(array['ADMIN']);
  perform _need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ');
  if coalesce(v_d ->> 'differenceGram', '') = '' then raise exception 'กรุณาระบุจำนวนที่ต้องการปรับ'; end if;
  v_b := _bean(v_d ->> 'beanId');
  v_diff := (v_d ->> 'differenceGram')::numeric;
  if v_diff = 0 then raise exception 'จำนวนที่ปรับต้องไม่เป็นศูนย์'; end if;
  v_loc := coalesce(nullif(v_d ->> 'location', ''), 'GRINDER_HOPPER');
  perform pg_advisory_xact_lock(hashtext('stock'));
  perform _adjust(v_b.bean_id, v_diff, '', coalesce(nullif(_clean(v_d ->> 'reason'), ''), 'ปรับสต๊อกโดยผู้ดูแลระบบ'), v_loc);
  perform _audit('STOCK_ADJUSTMENT', 'BEAN', v_b.bean_id, v_b.bean_name || ' ปรับ ' || v_diff || ' g เหตุผล: ' || coalesce(v_d ->> 'reason', ''));
  return jsonb_build_object('success', true);
end $$;

-- ---------- ปิดร้านประจำวัน (ClosingService) ----------
create or replace function api_getdailyclosingdata(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_date date := coalesce(nullif(a ->> 0, '')::date, _bkk_today());
begin
  perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'beanId', b.bean_id, 'beanName', b.bean_name, 'roastLevel', b.roast_level,
      'previousClosingGram', case when c.closing_id is not null then c.previous_closing_gram else _prev_closing(b.bean_id, v_date) end,
      'openedTodayGram', case when c.closing_id is not null then c.opened_today_gram else _sum_tx(b.bean_id, v_date, 'OPEN_BAG', 'GRINDER_HOPPER') end,
      'wasteTodayGram', case when c.closing_id is not null then c.waste_today_gram else _sum_tx(b.bean_id, v_date, 'WASTE', null) end,
      'currentOpenPoolGram', _loc_balance(b.bean_id, 'GRINDER_HOPPER'),
      'alreadyClosedToday', c.closing_id is not null,
      'existingClosingWeightGram', c.closing_weight_gram,
      'existingUsageGram', c.calculated_usage_gram,
      'existingNote', coalesce(c.note, '')) order by coalesce(b.display_order, 0)), '[]'::jsonb)
    from beans_master b
    left join daily_closing c on c.bean_id = b.bean_id and c.business_date = v_date
    where b.active);
end $$;

create or replace function api_updatedailyclosing(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_b beans_master; v_date date; v_ex daily_closing;
        v_cw numeric; v_usage numeric;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  perform _need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ');
  if coalesce(v_d ->> 'closingWeightGram', '') = '' then raise exception 'กรุณากรอกน้ำหนักคงเหลือตอนปิดร้าน'; end if;
  v_b := _bean(v_d ->> 'beanId');
  v_cw := _num(v_d ->> 'closingWeightGram', 'น้ำหนักคงเหลือตอนปิดร้าน');
  v_date := coalesce(nullif(v_d ->> 'businessDate', '')::date, _bkk_today());
  perform pg_advisory_xact_lock(hashtext('stock'));
  select * into v_ex from daily_closing where bean_id = v_b.bean_id and business_date = v_date limit 1;
  if not found then
    raise exception 'ไม่พบรายการปิดร้านเดิมของ % วันที่ % กรุณาใช้บันทึกปิดร้านแทน', v_b.bean_name, v_date;
  end if;
  v_usage := coalesce(v_ex.previous_closing_gram, 0) + coalesce(v_ex.opened_today_gram, 0) - v_cw - coalesce(v_ex.waste_today_gram, 0);
  if v_usage < 0 and not coalesce((v_d ->> 'confirmAbnormal')::boolean, false) then
    raise exception 'ABNORMAL_USAGE: ตัวเลขผิดปกติ (ยอดใช้คำนวณได้ % g ติดลบ) กรุณายืนยันเพื่อบันทึกต่อ', v_usage;
  end if;
  update daily_closing set closing_weight_gram = v_cw, calculated_usage_gram = v_usage,
    note = _clean(v_d ->> 'note'), updated_at = now(), updated_by = v_u.email
  where closing_id = v_ex.closing_id;
  update stock_transactions set is_cancelled = true, cancelled_by = v_u.email, cancelled_at = now(),
    cancellation_reason = 'แก้ไขยอดปิดร้าน'
  where reference_id = v_ex.closing_id and transaction_type = 'DAILY_USAGE' and not coalesce(is_cancelled, false);
  perform _tx(v_b.bean_id, 'DAILY_USAGE', greatest(v_usage, 0), 'GRINDER_HOPPER', '', v_ex.closing_id,
    'แก้ไขยอดใช้จากการปิดร้านวันที่ ' || v_date, v_date);
  perform _audit('UPDATE_DAILY_CLOSING', 'DAILY_CLOSING', v_ex.closing_id, v_b.bean_name || ' ' || v_date || ' แก้เป็น ' || v_cw || ' g');
  return jsonb_build_object('success', true, 'beanName', v_b.bean_name, 'closingWeightGram', v_cw, 'usageGram', v_usage,
    'message', 'แก้ไข ' || v_b.bean_name || ' เหลือ ' || _fmt(v_cw) || E' เรียบร้อย\nยอดใช้ที่คำนวณใหม่ ' || _fmt(v_usage));
end $$;

create or replace function api_recorddailyclosing(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_b beans_master; v_date date; v_cw numeric;
        v_prev numeric; v_opened numeric; v_waste numeric; v_usage numeric; v_cid text := gen_random_uuid()::text;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  perform _need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ');
  if coalesce(v_d ->> 'closingWeightGram', '') = '' then raise exception 'กรุณากรอกน้ำหนักคงเหลือตอนปิดร้าน'; end if;
  v_b := _bean(v_d ->> 'beanId');
  v_cw := _num(v_d ->> 'closingWeightGram', 'น้ำหนักคงเหลือตอนปิดร้าน');
  v_date := coalesce(nullif(v_d ->> 'businessDate', '')::date, _bkk_today());
  perform pg_advisory_xact_lock(hashtext('stock'));
  if exists (select 1 from daily_closing where bean_id = v_b.bean_id and business_date = v_date) then
    if coalesce((v_d ->> 'confirmOverwrite')::boolean, false) then
      return api_updatedailyclosing(a);
    end if;
    raise exception 'DUPLICATE_CLOSING: มีการบันทึกปิดร้านของ % วันที่ % อยู่แล้ว กรุณาแก้ไขรายการเดิมแทน', v_b.bean_name, v_date;
  end if;
  v_prev := _prev_closing(v_b.bean_id, v_date);
  v_opened := _sum_tx(v_b.bean_id, v_date, 'OPEN_BAG', 'GRINDER_HOPPER');
  v_waste := _sum_tx(v_b.bean_id, v_date, 'WASTE', null);
  v_usage := v_prev + v_opened - v_cw - v_waste;
  if v_usage < 0 and not coalesce((v_d ->> 'confirmAbnormal')::boolean, false) then
    raise exception 'ABNORMAL_USAGE: ตัวเลขผิดปกติ (ยอดใช้คำนวณได้ % g ติดลบ) กรุณาตรวจสอบน้ำหนักที่กรอกอีกครั้ง หรือยืนยันเพื่อบันทึกต่อ', v_usage;
  end if;
  insert into daily_closing (closing_id, business_date, bean_id, previous_closing_gram, opened_today_gram,
    waste_today_gram, closing_weight_gram, calculated_usage_gram, user_email, user_name, note, updated_at, updated_by)
  values (v_cid, v_date, v_b.bean_id, v_prev, v_opened, v_waste, v_cw, v_usage, v_u.email, v_u.display_name,
    _clean(v_d ->> 'note'), now(), v_u.email);
  perform _tx(v_b.bean_id, 'DAILY_USAGE', greatest(v_usage, 0), 'GRINDER_HOPPER', '', v_cid,
    'ยอดใช้จากการปิดร้านวันที่ ' || v_date, v_date);
  perform _audit('DAILY_CLOSING', 'DAILY_CLOSING', v_cid, v_b.bean_name || ' ' || v_date || ' เหลือ ' || v_cw || ' g ใช้ไป ' || v_usage || ' g');
  return jsonb_build_object('success', true, 'beanName', v_b.bean_name, 'closingWeightGram', v_cw, 'usageGram', v_usage,
    'message', 'บันทึก ' || v_b.bean_name || ' เหลือ ' || _fmt(v_cw) || E' เรียบร้อย\nวันนี้ใช้ไป ' || _fmt(v_usage));
end $$;

-- ---------- สั่งซื้อ (PurchaseOrderService) ----------
create or replace function api_calculaterecommendedorders(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_o jsonb := coalesce(a -> 0, '{}'::jsonb);
begin
  perform _require(array['HEAD_BAR', 'ADMIN']);
  return (select coalesce(jsonb_agg(_po_row(b,
      coalesce((v_o #>> array['overrides', b.bean_id, 'forecastMultiplier'])::numeric, 1.0))
      order by coalesce(b.display_order, 0)), '[]'::jsonb)
    from beans_master b where b.active);
end $$;

create or replace function api_createpurchaseorder(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_b beans_master; v_qty numeric; v_id text := gen_random_uuid()::text;
begin
  v_u := _require(array['HEAD_BAR', 'ADMIN']);
  perform _need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ');
  v_b := _bean(v_d ->> 'beanId');
  v_qty := _num(v_d ->> 'actualOrderBagQty', 'จำนวนถุงที่สั่ง');
  if v_qty is null or v_qty <= 0 then raise exception 'จำนวนถุงที่สั่งต้องมากกว่า 0'; end if;
  perform pg_advisory_xact_lock(hashtext('po'));
  insert into purchase_orders (order_id, order_date, bean_id, previous_week_usage_gram, four_week_average_gram,
    forecast_multiplier, forecast_usage_gram, safety_stock_gram, current_stock_gram, pending_stock_gram,
    recommended_order_gram, recommended_bag_qty, actual_order_bag_qty, actual_order_gram, status,
    expected_receive_date, created_by, note)
  values (v_id, _bkk_today(), v_b.bean_id,
    coalesce(nullif(v_d ->> 'previousWeekUsageGram', '')::numeric, 0), coalesce(nullif(v_d ->> 'fourWeekAverageGram', '')::numeric, 0),
    coalesce(nullif(v_d ->> 'forecastMultiplier', '')::numeric, 1), coalesce(nullif(v_d ->> 'forecastUsageGram', '')::numeric, 0),
    coalesce(nullif(v_d ->> 'safetyStockGram', '')::numeric, 0), coalesce(nullif(v_d ->> 'currentStockGram', '')::numeric, 0),
    coalesce(nullif(v_d ->> 'pendingStockGram', '')::numeric, 0), coalesce(nullif(v_d ->> 'recommendedOrderGram', '')::numeric, 0),
    coalesce(nullif(v_d ->> 'recommendedBagQty', '')::numeric, 0), v_qty, v_qty * coalesce(nullif(v_b.bag_size_gram, 0), 1),
    'ORDERED', nullif(v_d ->> 'expectedReceiveDate', '')::date, v_u.email, _clean(v_d ->> 'note'));
  perform _audit('CREATE_PURCHASE_ORDER', 'PURCHASE_ORDER', v_id, v_b.bean_name || ' สั่ง ' || v_qty || ' ถุง');
  return jsonb_build_object('success', true, 'orderId', v_id,
    'message', 'สร้างรายการสั่งซื้อ ' || v_b.bean_name || ' ' || v_qty || ' ถุง เรียบร้อย');
end $$;

create or replace function api_updatepurchaseorder(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_oid text; v_o purchase_orders; v_b beans_master; v_qty numeric;
begin
  v_u := _require(array['HEAD_BAR', 'ADMIN']);
  v_oid := _need(v_d, 'orderId', 'OrderID');
  select * into v_o from purchase_orders where order_id = v_oid;
  if not found then raise exception 'ไม่พบรายการสั่งซื้อนี้'; end if;
  perform pg_advisory_xact_lock(hashtext('po'));
  if v_d ? 'actualOrderBagQty' then
    v_b := _bean(v_o.bean_id);
    v_qty := _num(v_d ->> 'actualOrderBagQty', 'จำนวนถุงที่สั่ง');
    update purchase_orders set actual_order_bag_qty = v_qty,
      actual_order_gram = v_qty * coalesce(nullif(v_b.bag_size_gram, 0), 1) where order_id = v_oid;
  end if;
  if v_d ? 'expectedReceiveDate' then
    update purchase_orders set expected_receive_date = nullif(v_d ->> 'expectedReceiveDate', '')::date where order_id = v_oid;
  end if;
  if v_d ? 'note' then
    update purchase_orders set note = _clean(v_d ->> 'note') where order_id = v_oid;
  end if;
  if v_d ? 'status' then
    if not (v_d ->> 'status' = any (array['DRAFT', 'ORDERED', 'PARTIALLY_RECEIVED', 'RECEIVED', 'CANCELLED'])) then
      raise exception 'สถานะไม่ถูกต้อง';
    end if;
    update purchase_orders set status = v_d ->> 'status' where order_id = v_oid;
  end if;
  perform _audit('UPDATE_PURCHASE_ORDER', 'PURCHASE_ORDER', v_oid, v_d::text);
  return jsonb_build_object('success', true);
end $$;

create or replace function api_receivepurchaseorder(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_oid text; v_o purchase_orders; v_b beans_master;
        v_qty numeric; v_total numeric; v_tid text;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  v_oid := _need(v_d, 'orderId', 'OrderID');
  perform pg_advisory_xact_lock(hashtext('stock'));
  select * into v_o from purchase_orders where order_id = v_oid;
  if not found then raise exception 'ไม่พบรายการสั่งซื้อนี้'; end if;
  if v_o.status = 'RECEIVED' then raise exception 'รายการนี้รับสินค้าไปแล้ว'; end if;
  if v_o.status = 'CANCELLED' then raise exception 'รายการนี้ถูกยกเลิกแล้ว ไม่สามารถรับสินค้าได้'; end if;
  v_b := _bean(v_o.bean_id);
  v_qty := case when v_d ? 'receivedBagQty' then _num(v_d ->> 'receivedBagQty', 'จำนวนถุงที่รับจริง') else v_o.actual_order_bag_qty end;
  v_total := v_qty * coalesce(nullif(v_b.bag_size_gram, 0), 1);
  v_tid := _tx(v_o.bean_id, 'ORDER_RECEIVE', v_total, '', 'SEALED_BAG', v_o.order_id, 'รับสินค้าจาก PO ' || v_o.order_id, _bkk_today());
  update purchase_orders set
    status = case when v_qty < v_o.actual_order_bag_qty then 'PARTIALLY_RECEIVED' else 'RECEIVED' end,
    received_date = _bkk_today()
  where order_id = v_oid;
  perform _audit('RECEIVE_PURCHASE_ORDER', 'PURCHASE_ORDER', v_o.order_id, v_b.bean_name || ' รับ ' || v_qty || ' ถุง');
  return jsonb_build_object('success', true, 'transactionId', v_tid,
    'message', 'รับสินค้า ' || v_b.bean_name || ' ' || v_qty || ' ถุง (' || _fmt(v_total) || ') เรียบร้อย');
end $$;

create or replace function api_getpurchaseorders(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_f jsonb := coalesce(a -> 0, '{}'::jsonb);
begin
  perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  return (select coalesce(jsonb_agg(q.x order by q.ts desc), '[]'::jsonb) from (
    select o.created_at ts, jsonb_build_object(
      'orderId', o.order_id, 'orderDate', o.order_date, 'beanId', o.bean_id,
      'beanName', coalesce(m.bean_name, o.bean_id), 'actualOrderBagQty', o.actual_order_bag_qty,
      'actualOrderGram', o.actual_order_gram, 'status', o.status,
      'expectedReceiveDate', o.expected_receive_date, 'receivedDate', o.received_date, 'note', o.note) x
    from purchase_orders o left join beans_master m on m.bean_id = o.bean_id
    where v_f ->> 'status' is null or o.status = v_f ->> 'status') q);
end $$;

-- ---------- Dashboard ----------
-- ** ส่วนนี้ผมเขียนขึ้นจากสิ่งที่หน้า Dashboard.html ต้องการ (ยังไม่เห็นโค้ด getDashboardData เดิม) **
-- ** เกณฑ์สี: แดง = สต๊อกต่ำกว่าจุดเตือนขั้นต่ำ, เหลือง = ไม่เกิน 1.5 เท่าของจุดเตือน **
create or replace function api_getdashboarddata(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_ws date := _week_start(_bkk_today()); v_res jsonb;
begin
  perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  select coalesce(jsonb_agg(z.x order by z.ord), '[]'::jsonb) into v_res from (
    select coalesce(b.display_order, 0) ord, jsonb_build_object(
      'beanId', b.bean_id, 'beanName', b.bean_name, 'roastLevel', b.roast_level,
      'totalStockGram', r.tot,
      'sealedBagGram', (q.s ->> 'sealedBagGram')::numeric,
      'thresholdGram', r.th,
      'unopenedBags', case when coalesce(b.bag_size_gram, 0) > 0 then floor((q.s ->> 'sealedBagGram')::numeric / b.bag_size_gram) else 0 end,
      'grinderHopperGram', q.s -> 'grinderHopperGram',
      'opaqueContainerGram', q.s -> 'opaqueContainerGram',
      'usageTodayGram', coalesce((select sum(c.calculated_usage_gram) from daily_closing c
                                  where c.bean_id = b.bean_id and c.business_date = _bkk_today()), 0),
      'usageWeekToDateGram', coalesce((select sum(c.calculated_usage_gram) from daily_closing c
                                  where c.bean_id = b.bean_id and c.business_date between v_ws and _bkk_today()), 0),
      'recommendedOrderBags', q.p -> 'recommendedBagQty',
      'status', case when r.th <= 0 then 'GREEN' when r.tot <= r.th then 'RED'
                     when r.tot <= r.th * 1.5 then 'YELLOW' else 'GREEN' end) x
    from beans_master b
    cross join lateral (select _stock_obj(b.bean_id) s, _po_row(b, 1) p) q
    cross join lateral (select (q.s ->> 'totalGram')::numeric tot,
        case when coalesce(b.minimum_stock_gram, 0) > 0 then b.minimum_stock_gram
             else (q.p ->> 'safetyStockGram')::numeric end th) r
    where b.active) z;
  return jsonb_build_object('today', _bkk_today(),
    'weekRange', jsonb_build_object('start', v_ws, 'end', v_ws + 6), 'beans', v_res);
end $$;

-- =====================================================
-- ตัวเรียกกลาง: หน้าเว็บเรียก api('ชื่อฟังก์ชันเดิม', [อาร์กิวเมนต์...])
-- =====================================================
create or replace function api(fn text, args jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_res jsonb;
begin
  if fn is null or fn !~ '^[A-Za-z]+$' then raise exception 'ไม่รู้จักคำสั่ง'; end if;
  if to_regprocedure(format('public.%I(jsonb)', 'api_' || lower(fn))) is null then
    raise exception 'ยังไม่มีคำสั่ง % ในระบบใหม่', fn;
  end if;
  execute format('select public.%I($1)', 'api_' || lower(fn)) into v_res using coalesce(args, '[]'::jsonb);
  return v_res;
end $$;

-- =====================================================
-- ปิดการเขียนตารางสต๊อกโดยตรง: เขียนได้เฉพาะผ่านฟังก์ชันด้านบนเท่านั้น
-- =====================================================
drop policy if exists "insert" on stock_transactions;
drop policy if exists "update" on stock_transactions;
drop policy if exists "insert" on daily_closing;
drop policy if exists "update" on daily_closing;
drop policy if exists "insert" on stock_counts;
drop policy if exists "update" on stock_counts;
drop policy if exists "insert" on purchase_orders;
drop policy if exists "update" on purchase_orders;
drop policy if exists "insert" on audit_log;
drop policy if exists "update" on audit_log;
revoke insert, update, delete on stock_transactions, daily_closing, stock_counts, purchase_orders, audit_log from authenticated;

-- อ่านรายชื่อผู้ใช้และ audit ได้เฉพาะ Admin (ผู้ใช้ทั่วไปอ่านแถวของตัวเองได้ผ่าน policy "read own")
drop policy if exists "read" on users;
drop policy if exists "read" on audit_log;
create policy "admin read" on audit_log for select to authenticated using (is_admin());

-- สิทธิ์เรียกฟังก์ชัน: เฉพาะคนที่ล็อกอิน
revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated, service_role;
alter default privileges in schema public revoke execute on functions from public, anon;
