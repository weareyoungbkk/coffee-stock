-- =====================================================
-- 09_shotlog.sql  หน้า "ตั้งช็อต" (บันทึกเบอร์บด / dose / yield / เวลาสกัด)
--  - เมล็ดประจำ: ตั้งช็อตวันละ 3 รอบ (08:00, 10:00, 14:00)
--  - เมล็ด Specialty: ตั้งช็อตตอนเปิดถุงใหม่ (รอบ NEW_BAG) เก็บ "เบอร์ล่าสุดที่ใช้ได้" กลับที่ beans_master
-- รันซ้ำได้ (เพิ่มคอลัมน์/ตารางใหม่เท่านั้น ไม่แตะข้อมูลเดิม)
-- =====================================================

-- 1) beans_master: สวิตช์เมล็ดประจำ + สูตรเป้าหมาย + เบอร์ล่าสุดที่ใช้ได้
alter table beans_master add column if not exists is_routine boolean not null default false;
alter table beans_master add column if not exists shot_dose numeric;
alter table beans_master add column if not exists shot_yield numeric;
alter table beans_master add column if not exists shot_time numeric;
alter table beans_master add column if not exists shot_last_scale numeric;

-- 2) บันทึกการตั้งช็อต
create table if not exists shot_logs (
  shot_id text primary key default gen_random_uuid()::text,
  business_date date not null default _bkk_today(),
  round text not null check (round in ('08:00', '10:00', '14:00', 'NEW_BAG')),
  bean_id text not null references beans_master (bean_id),
  target_dose numeric,
  target_yield numeric,
  target_time numeric,
  set_value numeric not null,      -- เบอร์บด (Set) หรือเบอร์ EK43T (Scale) ตอนเปิดถุงใหม่
  grams numeric,                   -- dose ที่ชั่งจริง
  yield_gram numeric,              -- yield จริง (ใช้ตอนเปิดถุงใหม่)
  tamp numeric,                    -- เลขแรงแทมป์ที่ตั้งที่เครื่องแทมป์
  time_sec numeric,                -- เวลาสกัดจริง (วินาที)
  perfect boolean not null default false,
  recorder text,                   -- ชื่อผู้ตั้งช็อต (กรอกเองได้ ค่าเริ่มต้นเป็นชื่อผู้ล็อกอิน)
  user_email text,
  note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz
);
-- รอบประจำวัน: 1 เมล็ด / 1 รอบ / 1 วัน (บันทึกซ้ำ = แก้ไขของเดิม) ส่วนเปิดถุงใหม่ลองได้หลายครั้ง
create unique index if not exists shot_logs_routine_uq on shot_logs (business_date, round, bean_id) where round <> 'NEW_BAG';
create index if not exists shot_logs_bean_date on shot_logs (bean_id, business_date desc);

alter table shot_logs enable row level security;
revoke all on shot_logs from anon, authenticated;   -- เขียน/อ่านผ่านฟังก์ชัน api_* เท่านั้น

-- 3) ดึงข้อมูลทั้งหน้า (เมล็ด + บันทึกย้อนหลัง 7 วัน)
create or replace function api_getshotdata(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_today date := _bkk_today();
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  return jsonb_build_object(
    'today', v_today,
    'role', v_u.role,
    'userName', coalesce(nullif(v_u.display_name, ''), v_u.email),
    'beans', coalesce((select jsonb_agg(jsonb_build_object(
        'beanId', b.bean_id, 'beanName', b.bean_name, 'roastLevel', b.roast_level,
        'isRoutine', b.is_routine, 'targetDose', b.shot_dose, 'targetYield', b.shot_yield,
        'targetTime', b.shot_time, 'lastScale', b.shot_last_scale)
        order by (not b.is_routine), coalesce(b.display_order, 0), b.bean_name)
      from beans_master b where b.active), '[]'::jsonb),
    'logs', coalesce((select jsonb_agg(jsonb_build_object(
        'id', s.shot_id, 'date', s.business_date, 'round', s.round, 'beanId', s.bean_id,
        'targetDose', s.target_dose, 'targetYield', s.target_yield, 'targetTime', s.target_time,
        'setValue', s.set_value, 'grams', s.grams, 'yieldGram', s.yield_gram, 'tamp', s.tamp,
        'timeSec', s.time_sec, 'perfect', s.perfect, 'recorder', s.recorder, 'note', s.note)
        order by s.business_date, s.round, s.created_at)
      from shot_logs s where s.business_date >= v_today - 6), '[]'::jsonb));
end $$;

-- 4) บันทึกการตั้งช็อต
create or replace function api_saveshotlog(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_u users; v_d jsonb := a -> 0; b beans_master;
  v_round text; v_set numeric; v_time numeric; v_grams numeric; v_yield numeric; v_tamp numeric;
  v_td numeric; v_ty numeric; v_tt numeric; v_perfect boolean; v_rec text; v_note text; v_id text;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  b := _bean(_need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ'));
  if not coalesce(b.active, false) then raise exception 'เมล็ดนี้ถูกปิดการใช้งาน'; end if;
  v_round := _need(v_d, 'round', 'รอบ');
  if v_round not in ('08:00', '10:00', '14:00', 'NEW_BAG') then raise exception 'รอบไม่ถูกต้อง'; end if;
  if v_round <> 'NEW_BAG' and not b.is_routine then raise exception 'เมล็ดนี้ไม่ใช่เมล็ดประจำ'; end if;

  v_set := _num(_need(v_d, 'setValue', case when v_round = 'NEW_BAG' then 'เบอร์ EK43T' else 'เบอร์บด' end), 'เบอร์บด');
  v_time := _num(_need(v_d, 'timeSec', 'เวลาสกัด'), 'เวลาสกัด');
  v_grams := case when coalesce(v_d ->> 'grams', '') = '' then null else _num(v_d ->> 'grams', 'Grams') end;
  v_yield := case when coalesce(v_d ->> 'yieldGram', '') = '' then null else _num(v_d ->> 'yieldGram', 'Yield') end;
  v_tamp := case when coalesce(v_d ->> 'tamp', '') = '' then null else _num(v_d ->> 'tamp', 'แรงแทมป์') end;
  v_td := case when coalesce(v_d ->> 'targetDose', '') = '' then null else _num(v_d ->> 'targetDose', 'Dose เป้า') end;
  v_ty := case when coalesce(v_d ->> 'targetYield', '') = '' then null else _num(v_d ->> 'targetYield', 'Yield เป้า') end;
  v_tt := case when coalesce(v_d ->> 'targetTime', '') = '' then null else _num(v_d ->> 'targetTime', 'เวลาเป้า') end;
  v_perfect := coalesce((v_d ->> 'perfect')::boolean, false);
  v_rec := left(_clean(coalesce(nullif(v_d ->> 'recorder', ''), nullif(v_u.display_name, ''), v_u.email)), 40);
  v_note := left(_clean(v_d ->> 'note'), 300);

  if v_round <> 'NEW_BAG' then
    insert into shot_logs (business_date, round, bean_id, target_dose, target_yield, target_time, set_value,
                           grams, tamp, time_sec, perfect, recorder, user_email, note)
    values (_bkk_today(), v_round, b.bean_id, v_td, v_ty, v_tt, v_set, v_grams, v_tamp, v_time, v_perfect, v_rec, v_u.email, v_note)
    on conflict (business_date, round, bean_id) where round <> 'NEW_BAG'
    do update set target_dose = excluded.target_dose, target_yield = excluded.target_yield, target_time = excluded.target_time,
                  set_value = excluded.set_value, grams = excluded.grams, tamp = excluded.tamp, time_sec = excluded.time_sec,
                  perfect = excluded.perfect, recorder = excluded.recorder, user_email = excluded.user_email,
                  note = excluded.note, updated_at = now()
    returning shot_id into v_id;
    -- หัวหน้าบาร์/แอดมินแก้ช่องเป้าหมาย = อัปเดตสูตรของเมล็ดนั้นด้วย (พนักงานแก้ได้เฉพาะรอบนี้)
    if v_u.role in ('HEAD_BAR', 'ADMIN') and (v_td is not null or v_ty is not null or v_tt is not null) then
      update beans_master set shot_dose = coalesce(v_td, shot_dose), shot_yield = coalesce(v_ty, shot_yield),
             shot_time = coalesce(v_tt, shot_time), updated_at = now(), updated_by = v_u.email
      where bean_id = b.bean_id
        and (shot_dose, shot_yield, shot_time) is distinct from
            (coalesce(v_td, shot_dose), coalesce(v_ty, shot_yield), coalesce(v_tt, shot_time));
    end if;
  else
    insert into shot_logs (business_date, round, bean_id, set_value, grams, yield_gram, time_sec, perfect, recorder, user_email, note)
    values (_bkk_today(), v_round, b.bean_id, v_set, v_grams, v_yield, v_time, v_perfect, v_rec, v_u.email, v_note)
    returning shot_id into v_id;
    -- กด Perfect = เก็บเบอร์ที่ใช้ได้ (และสูตร) กลับไปที่ Bean Master ถุงถัดไปเริ่มจากเบอร์นี้
    if v_perfect then
      update beans_master set shot_last_scale = v_set,
             shot_dose = case when b.is_routine then shot_dose else coalesce(v_grams, shot_dose) end,
             shot_yield = case when b.is_routine then shot_yield else coalesce(v_yield, shot_yield) end,
             shot_time = case when b.is_routine then shot_time else coalesce(v_time, shot_time) end,
             updated_at = now(), updated_by = v_u.email
      where bean_id = b.bean_id;
    end if;
  end if;

  perform _audit('SAVE_SHOT', 'SHOT', v_id,
    b.bean_name || ' รอบ ' || case when v_round = 'NEW_BAG' then 'เปิดถุงใหม่' else v_round end ||
    ' เบอร์ ' || trim_scale(v_set)::text || ' เวลา ' || trim_scale(v_time)::text || ' วิ' ||
    case when v_perfect then ' (Perfect)' else '' end);
  return jsonb_build_object('success', true, 'shotId', v_id,
    'message', case when v_round = 'NEW_BAG' and v_perfect
      then 'บันทึกเบอร์ ' || trim_scale(v_set)::text || ' กลับ Bean Master แล้ว'
      else 'บันทึก ' || b.bean_name || ' ' || case when v_round = 'NEW_BAG' then 'เปิดถุงใหม่' else 'รอบ ' || v_round end || ' แล้ว' end);
end $$;

-- 5) ตั้งค่าเมล็ดสำหรับหน้าตั้งช็อต (หัวหน้าบาร์/แอดมิน)
create or replace function api_setshotbean(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; b beans_master;
begin
  v_u := _require(array['HEAD_BAR', 'ADMIN']);
  b := _bean(_need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ'));
  update beans_master set
    is_routine = case when v_d ? 'isRoutine' then (v_d ->> 'isRoutine')::boolean else is_routine end,
    shot_dose = case when v_d ? 'targetDose' then (case when coalesce(v_d ->> 'targetDose', '') = '' then null else _num(v_d ->> 'targetDose', 'Dose เป้า') end) else shot_dose end,
    shot_yield = case when v_d ? 'targetYield' then (case when coalesce(v_d ->> 'targetYield', '') = '' then null else _num(v_d ->> 'targetYield', 'Yield เป้า') end) else shot_yield end,
    shot_time = case when v_d ? 'targetTime' then (case when coalesce(v_d ->> 'targetTime', '') = '' then null else _num(v_d ->> 'targetTime', 'เวลาเป้า') end) else shot_time end,
    shot_last_scale = case when v_d ? 'lastScale' then (case when coalesce(v_d ->> 'lastScale', '') = '' then null else _num(v_d ->> 'lastScale', 'เบอร์ล่าสุด') end) else shot_last_scale end,
    updated_at = now(), updated_by = v_u.email
  where bean_id = b.bean_id;
  perform _audit('UPDATE_SHOT_BEAN', 'BEAN', b.bean_id, b.bean_name || ' ' || v_d::text);
  return jsonb_build_object('success', true, 'message', 'บันทึกการตั้งค่า ' || b.bean_name || ' แล้ว');
end $$;

-- 6) สิทธิ์ตามหน้า: เมนู shotLog (พนักงานและหัวหน้าบาร์ใช้ได้เป็นค่าเริ่มต้น แอดมินปรับได้ที่หน้าจัดการผู้ใช้)
insert into role_permissions (role, page, allowed) values ('STAFF', 'shotLog', true), ('HEAD_BAR', 'shotLog', true)
on conflict (role, page) do nothing;

create or replace function _fn_page(p_fn text) returns text language sql immutable as $$
  select case lower(p_fn)
    when 'getdashboarddata' then 'dashboard'
    when 'receivestock' then 'receiveStock'
    when 'openbag' then 'openBag'
    when 'recordwaste' then 'wasteLog'
    when 'getwastelog' then 'wasteLog'
    when 'getshotdata' then 'shotLog'
    when 'saveshotlog' then 'shotLog'
    when 'setshotbean' then 'shotLog'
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

create or replace function _pages_for(p_role text) returns jsonb language sql stable security definer set search_path = public as $$
  select case when p_role = 'ADMIN'
    then '["dashboard","receiveStock","openBag","wasteLog","shotLog","dailyClosing","weeklyReport","purchaseOrder","stockCount","beanMaster","userManagement"]'::jsonb
    else coalesce((select jsonb_agg(page order by page) from role_permissions where role = p_role and allowed), '[]'::jsonb) end $$;

create or replace function api_setrolepermissions(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_role text := a -> 0 ->> 'role'; v_pages jsonb := coalesce(a -> 0 -> 'pages', '[]'::jsonb); p text;
begin
  perform _require(array['ADMIN']);
  if v_role not in ('STAFF','HEAD_BAR') then raise exception 'บทบาทไม่ถูกต้อง'; end if;
  foreach p in array array['dashboard','receiveStock','openBag','wasteLog','shotLog','dailyClosing','weeklyReport','purchaseOrder','stockCount','beanMaster'] loop
    insert into role_permissions (role, page, allowed) values (v_role, p, v_pages ? p)
    on conflict (role, page) do update set allowed = excluded.allowed;
  end loop;
  perform _audit('UPDATE_ROLE_PERMISSIONS', 'ROLE', v_role, v_pages::text);
  return _pages_for(v_role);
end $$;

-- 7) สิทธิ์เรียกฟังก์ชัน: เฉพาะคนที่ล็อกอิน
revoke execute on function api_getshotdata(jsonb), api_saveshotlog(jsonb), api_setshotbean(jsonb) from public, anon;
grant execute on function api_getshotdata(jsonb), api_saveshotlog(jsonb), api_setshotbean(jsonb) to authenticated, service_role;
