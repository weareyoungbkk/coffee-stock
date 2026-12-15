-- ยอดเครื่องบด (GRINDER_HOPPER) ต้องตรงกับน้ำหนักที่ชั่งจริงตอนปิดร้านล่าสุดเสมอ
create or replace function _sync_hopper(p_bean text, p_note text) returns numeric
language plpgsql security definer set search_path = public as $$
declare v_last daily_closing; v_target numeric; v_diff numeric;
begin
  select * into v_last from daily_closing where bean_id = p_bean order by business_date desc, updated_at desc nulls last limit 1;
  if not found then return 0; end if;
  v_target := v_last.closing_weight_gram + coalesce((
    select sum(case when to_location = 'GRINDER_HOPPER' then quantity_gram else 0 end
             - case when from_location = 'GRINDER_HOPPER' then quantity_gram else 0 end)
    from stock_transactions where bean_id = p_bean and not coalesce(is_cancelled, false) and business_date > v_last.business_date), 0);
  v_diff := v_target - _loc_balance(p_bean, 'GRINDER_HOPPER');
  if v_diff <> 0 then
    perform _adjust(p_bean, v_diff, v_last.closing_id, p_note, 'GRINDER_HOPPER');
    perform _audit('SYNC_HOPPER', 'TRANSACTION', p_bean, 'ปรับยอดเครื่องบด ' || case when v_diff > 0 then '+' else '' end || v_diff || ' g ให้ตรงน้ำหนักปิดร้าน ' || v_last.business_date);
  end if;
  return v_diff;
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
  perform _sync_hopper(v_b.bean_id, 'ปรับยอดเครื่องบดให้ตรงน้ำหนักปิดร้าน ' || v_date);
  perform _audit('DAILY_CLOSING', 'DAILY_CLOSING', v_cid, v_b.bean_name || ' ' || v_date || ' เหลือ ' || v_cw || ' g ใช้ไป ' || v_usage || ' g');
  return jsonb_build_object('success', true, 'beanName', v_b.bean_name, 'closingWeightGram', v_cw, 'usageGram', v_usage,
    'message', 'บันทึก ' || v_b.bean_name || ' เหลือ ' || _fmt(v_cw) || E' เรียบร้อย\nวันนี้ใช้ไป ' || _fmt(v_usage));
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
  perform _sync_hopper(v_b.bean_id, 'ปรับยอดเครื่องบดให้ตรงน้ำหนักปิดร้าน ' || v_date || ' (แก้ไข)');
  perform _audit('UPDATE_DAILY_CLOSING', 'DAILY_CLOSING', v_ex.closing_id, v_b.bean_name || ' ' || v_date || ' แก้เป็น ' || v_cw || ' g');
  return jsonb_build_object('success', true, 'beanName', v_b.bean_name, 'closingWeightGram', v_cw, 'usageGram', v_usage,
    'message', 'แก้ไข ' || v_b.bean_name || ' เหลือ ' || _fmt(v_cw) || E' เรียบร้อย\nยอดใช้ที่คำนวณใหม่ ' || _fmt(v_usage));
end $$;
