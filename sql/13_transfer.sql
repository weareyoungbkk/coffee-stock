-- 13_transfer.sql  โอนถุง (ยังไม่เปิด) ระหว่างสาขา + จับคู่เมล็ดร่วมเพื่อสั่งซื้อรวม
alter table beans_master add column if not exists pair_id text;

create table if not exists stock_transfers (
  transfer_id text primary key,
  from_branch text not null references branches,
  to_branch text not null references branches,
  from_bean text not null references beans_master,
  to_bean text not null references beans_master,
  bag_qty integer not null check (bag_qty > 0),
  bag_gram numeric not null check (bag_gram > 0),
  status text not null default 'SENT' check (status in ('SENT', 'RECEIVED', 'CANCELLED')),
  note text not null default '',
  sent_by text, sent_by_name text, sent_at timestamptz not null default now(),
  closed_by text, closed_by_name text, closed_at timestamptz
);
alter table stock_transfers enable row level security;
revoke all on stock_transfers from anon, authenticated;   -- ใช้ผ่านฟังก์ชัน api_* เท่านั้น

create or replace function api_gettransferdata(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_br text;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  v_br := _branch();
  return jsonb_build_object(
    'branchId', v_br,
    'beans', (select coalesce(jsonb_agg(jsonb_build_object(
          'beanId', m.bean_id, 'beanName', m.bean_name, 'partnerName', o.bean_name, 'toBranch', o.branch_id,
          'bagGram', m.bag_size_gram, 'partnerBagGram', o.bag_size_gram,
          'sealedGram', _loc_balance(m.bean_id, 'SEALED_BAG'),
          'partnerSealedGram', _loc_balance(o.bean_id, 'SEALED_BAG'))
        order by coalesce(m.display_order, 0), m.bean_name), '[]'::jsonb)
      from beans_master m
      join beans_master o on o.pair_id = m.pair_id and o.branch_id <> m.branch_id
      where m.branch_id = v_br and m.active and o.active),
    'transfers', (select coalesce(jsonb_agg(q.x order by q.pending desc, q.ts desc), '[]'::jsonb) from (
      select t.sent_at ts, (t.status = 'SENT') pending, jsonb_build_object(
          'transferId', t.transfer_id, 'status', t.status, 'fromBranch', t.from_branch, 'toBranch', t.to_branch,
          'fromName', f.bean_name, 'toName', d.bean_name, 'bagQty', t.bag_qty, 'bagGram', t.bag_gram,
          'note', t.note, 'sentBy', t.sent_by_name, 'sentAt', t.sent_at,
          'closedBy', t.closed_by_name, 'closedAt', t.closed_at) x
      from stock_transfers t
      join beans_master f on f.bean_id = t.from_bean
      join beans_master d on d.bean_id = t.to_bean
      where v_br in (t.from_branch, t.to_branch)
      order by (t.status = 'SENT') desc, t.sent_at desc limit 40) q),
    'pairing', case when v_u.role = 'ADMIN' then (select coalesce(jsonb_agg(jsonb_build_object(
          'beanId', b.bean_id, 'beanName', b.bean_name, 'branchId', b.branch_id, 'bagGram', b.bag_size_gram,
          'partnerId', (select o.bean_id from beans_master o where o.pair_id = b.pair_id and o.branch_id <> b.branch_id))
        order by coalesce(b.display_order, 0), b.bean_name), '[]'::jsonb)
      from beans_master b where b.active or b.pair_id is not null) end);
end $$;

create or replace function api_sendtransfer(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_d jsonb := a -> 0; v_b beans_master; v_o beans_master; v_qty numeric;
        v_sealed numeric; v_total numeric; v_id text := gen_random_uuid()::text; v_note text;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  perform _need(v_d, 'beanId', 'ชนิดเมล็ดกาแฟ');
  perform _need(v_d, 'bagQty', 'จำนวนถุง');
  v_b := _bean(v_d ->> 'beanId');
  if v_b.branch_id is distinct from _branch() then raise exception 'ส่งได้เฉพาะเมล็ดของสาขาที่กำลังใช้งาน'; end if;
  v_qty := _num(v_d ->> 'bagQty', 'จำนวนถุง');
  if v_qty < 1 or v_qty <> floor(v_qty) then raise exception 'จำนวนถุงต้องเป็นจำนวนเต็มตั้งแต่ 1'; end if;
  perform pg_advisory_xact_lock(hashtext('stock'));
  select * into v_o from beans_master where pair_id = v_b.pair_id and branch_id <> v_b.branch_id;
  if not found or not coalesce(v_o.active, false) or not coalesce(v_b.active, false) then
    raise exception 'เมล็ดนี้ยังไม่ได้จับคู่กับอีกสาขา';
  end if;
  if coalesce(v_b.bag_size_gram, 0) <= 0 or v_b.bag_size_gram is distinct from v_o.bag_size_gram then
    raise exception 'ขนาดถุงของสองสาขาไม่ตรงกัน ให้ผู้ดูแลระบบตรวจใน Bean Master';
  end if;
  v_total := v_qty * v_b.bag_size_gram;
  v_sealed := _loc_balance(v_b.bean_id, 'SEALED_BAG');
  if v_total > v_sealed then
    raise exception 'สต๊อกถุงปิดไม่พอ (มีอยู่ % แต่ต้องการส่ง %)', _fmt(v_sealed), _fmt(v_total);
  end if;
  v_note := _clean(v_d ->> 'note');
  insert into stock_transfers (transfer_id, from_branch, to_branch, from_bean, to_bean, bag_qty, bag_gram, note, sent_by, sent_by_name)
  values (v_id, v_b.branch_id, v_o.branch_id, v_b.bean_id, v_o.bean_id, v_qty, v_b.bag_size_gram, v_note, v_u.email, v_u.display_name);
  perform _tx(v_b.bean_id, 'TRANSFER_OUT', v_total, 'SEALED_BAG', 'TRANSIT', v_id, v_note, _bkk_today());
  perform _audit('TRANSFER_SEND', 'TRANSFER', v_id, v_b.bean_name || ' ' || v_qty || ' ถุง');
  return jsonb_build_object('success', true, 'message', 'ส่ง ' || v_b.bean_name || ' ' || v_qty || ' ถุงแล้ว รอปลายทางกดรับ');
end $$;

-- ปิดรายการโอน: รับ (สาขาปลายทาง) หรือยกเลิก (สาขาต้นทาง)
create or replace function _close_transfer(p_id text, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_u users; v_t stock_transfers; v_b beans_master; v_recv boolean := p_status = 'RECEIVED'; v_total numeric;
begin
  v_u := _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  perform pg_advisory_xact_lock(hashtext('stock'));
  select * into v_t from stock_transfers where transfer_id = p_id;
  if not found or (case when v_recv then v_t.to_branch else v_t.from_branch end) is distinct from _branch() then
    raise exception 'ไม่พบรายการโอนของสาขาคุณ';
  end if;
  if v_t.status <> 'SENT' then raise exception 'รายการนี้ถูกรับหรือยกเลิกไปแล้ว'; end if;
  v_b := _bean(case when v_recv then v_t.to_bean else v_t.from_bean end);
  v_total := v_t.bag_qty * v_t.bag_gram;
  update stock_transfers set status = p_status, closed_by = v_u.email, closed_by_name = v_u.display_name, closed_at = now()
  where transfer_id = p_id;
  if v_recv then
    perform _tx(v_b.bean_id, 'TRANSFER_IN', v_total, 'TRANSIT', 'SEALED_BAG', p_id, v_t.note, _bkk_today());
  else
    update stock_transactions set is_cancelled = true, cancelled_by = v_u.email, cancelled_at = now(),
      cancellation_reason = 'ยกเลิกการโอน'
    where reference_id = p_id and transaction_type = 'TRANSFER_OUT';
  end if;
  perform _audit(case when v_recv then 'TRANSFER_RECEIVE' else 'TRANSFER_CANCEL' end, 'TRANSFER', p_id,
    v_b.bean_name || ' ' || v_t.bag_qty || ' ถุง');
  return jsonb_build_object('success', true, 'message',
    case when v_recv then 'รับเข้าสต๊อกแล้ว' else 'ยกเลิกแล้ว คืนยอดเข้าสต๊อกต้นทาง' end);
end $$;

create or replace function api_receivetransfer(a jsonb) returns jsonb
language sql security definer set search_path = public as $$ select _close_transfer(a ->> 0, 'RECEIVED') $$;
create or replace function api_canceltransfer(a jsonb) returns jsonb
language sql security definer set search_path = public as $$ select _close_transfer(a ->> 0, 'CANCELLED') $$;

-- จับคู่เมล็ดสองสาขา (partnerId ว่าง = ยกเลิกคู่)
create or replace function api_setbeanpair(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_b beans_master; v_o beans_master; v_pid text := gen_random_uuid()::text; v_partner text := nullif(a -> 0 ->> 'partnerId', '');
begin
  perform _require(array['ADMIN']);
  v_b := _bean(a -> 0 ->> 'beanId');
  perform pg_advisory_xact_lock(hashtext('beans'));
  if v_partner is not null then
    v_o := _bean(v_partner);
    perform set_config('app.audit_branch', v_b.branch_id, true);
    if v_o.branch_id = v_b.branch_id then raise exception 'ต้องจับคู่กับเมล็ดของอีกสาขา'; end if;
    if v_o.bag_size_gram is distinct from v_b.bag_size_gram then raise exception 'ขนาดถุงต้องเท่ากันจึงจะจับคู่ได้'; end if;
  end if;
  update beans_master set pair_id = null
  where pair_id in (select pair_id from beans_master where bean_id in (v_b.bean_id, v_partner) and pair_id is not null);
  if v_partner is not null then
    update beans_master set pair_id = v_pid where bean_id in (v_b.bean_id, v_partner);
  end if;
  perform _audit('BEAN_PAIR', 'BEAN', v_b.bean_id,
    v_b.bean_name || case when v_partner is null then ' ยกเลิกคู่' else ' จับคู่กับ ' || v_o.bean_name end);
  return jsonb_build_object('success', true);
end $$;

revoke execute on function api_gettransferdata(jsonb), api_sendtransfer(jsonb), api_receivetransfer(jsonb),
  api_canceltransfer(jsonb), api_setbeanpair(jsonb), _close_transfer(text, text) from public, anon, authenticated;

-- แก้ฟังก์ชันเดิมเฉพาะจุด (ล้มทั้ง migration ถ้าหาข้อความเดิมไม่เจอ)
create function pg_temp.p(f text, variadic x text[]) returns void language plpgsql as $f$
declare d text := pg_get_functiondef(('public.'||f)::regproc); i int;
begin
  for i in 1..array_length(x,1) by 2 loop
    if (length(d)-length(replace(d,x[i],'')))/length(x[i]) <> 1 then raise exception 'patch mismatch % #%', f, i; end if;
    d := replace(d, x[i], x[i+1]);
  end loop;
  execute d;
end $f$;
-- ของระหว่างทางนับเป็น "รอรับ" ของปลายทาง
select pg_temp.p($q$_po_row$q$,
$q$status in ('ORDERED', 'PARTIALLY_RECEIVED');$q$,
$q$status in ('ORDERED', 'PARTIALLY_RECEIVED');
  v_pend := v_pend + coalesce((select sum(bag_qty * bag_gram) from stock_transfers where to_bean = b.bean_id and status = 'SENT'), 0);$q$,
$q$'beanId', b.bean_id,$q$,
$q$'beanId', b.bean_id, 'pairId', b.pair_id, 'branchId', b.branch_id,$q$);
select pg_temp.p($q$api_getpurchaseorders$q$,
$q$'beanId', o.bean_id,$q$,
$q$'beanId', o.bean_id, 'pairId', m.pair_id, 'branchId', m.branch_id,$q$);
select pg_temp.p($q$_pages_for$q$,
$q$then '["dashboard",$q$,
$q$then '["transfer","dashboard",$q$,
$q$else coalesce((select jsonb_agg(page order by page) from role_permissions where role = p_role and allowed), '[]'::jsonb) end$q$,
$q$else '["transfer"]'::jsonb || coalesce((select jsonb_agg(page order by page) from role_permissions where role = p_role and allowed), '[]'::jsonb) end$q$);
select pg_temp.p($q$api_getactivitylog$q$,
$q$'STOCK_COUNT']
    when 'receiveStock'$q$,
$q$'STOCK_COUNT','TRANSFER_SEND','TRANSFER_RECEIVE','TRANSFER_CANCEL']
    when 'transfer' then array['TRANSFER_SEND','TRANSFER_RECEIVE','TRANSFER_CANCEL','BEAN_PAIR']
    when 'receiveStock'$q$);
-- รายการโอนต้องยกเลิกผ่านหน้าโอนเท่านั้น ไม่งั้นยอดสองสาขาไม่ตรงกัน
select pg_temp.p($q$api_canceltransaction$q$,
$q$update stock_transactions set$q$,
$q$if v_t.transaction_type like 'TRANSFER%' then raise exception 'รายการโอนต้องจัดการที่หน้าโอนถุง'; end if;
  update stock_transactions set$q$);
notify pgrst, 'reload schema';
