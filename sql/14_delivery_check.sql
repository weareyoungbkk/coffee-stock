-- ตรวจรับของเทียบใบส่งของ: ของที่ไม่มาตัดเป็น "ไม่ได้รับ" และปิดรายการ (ไม่ค้างรับ)
-- เพิ่มคอลัมน์และฟังก์ชันใหม่เท่านั้น ไม่แก้ข้อมูลเดิม
begin;

alter table purchase_orders
  add column if not exists delivery_note_no text,
  add column if not exists delivery_bag_qty numeric,
  add column if not exists received_bag_qty numeric,
  add column if not exists delivery_remark text;

-- a[0] = {deliveryNote, remark, lines:[{orderId, noteBagQty, receivedBagQty}]}
create or replace function api_receivedelivery(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_d jsonb := a -> 0; v_l jsonb; v_o purchase_orders; v_b beans_master;
        v_no text; v_remark text; v_got numeric; v_note numeric; v_n int := 0; v_short int := 0;
begin
  perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  v_no := _clean(_need(v_d, 'deliveryNote', 'เลขที่ใบส่งของ'));
  if v_no = '' then raise exception 'กรุณากรอก เลขที่ใบส่งของ'; end if;
  v_remark := _clean(v_d ->> 'remark');
  if jsonb_typeof(v_d -> 'lines') is distinct from 'array' or jsonb_array_length(v_d -> 'lines') = 0 then
    raise exception 'ไม่มีรายการให้ตรวจรับ';
  end if;
  perform pg_advisory_xact_lock(hashtext('stock'));
  perform pg_advisory_xact_lock(hashtext('po'));
  for v_l in select * from jsonb_array_elements(v_d -> 'lines') loop
    select * into v_o from purchase_orders where order_id = v_l ->> 'orderId';
    if not found then raise exception 'ไม่พบรายการสั่งซื้อนี้'; end if;
    if v_o.status not in ('ORDERED', 'PARTIALLY_RECEIVED') then
      raise exception 'มีรายการที่ตรวจรับหรือยกเลิกไปแล้ว กรุณาโหลดหน้าใหม่';
    end if;
    v_b := _bean(v_o.bean_id);
    v_got := _num(coalesce(nullif(v_l ->> 'receivedBagQty', ''), '0'), 'จำนวนที่นับได้');
    v_note := null; -- เว้นว่าง = พนักงานไม่ได้กรอก
    if coalesce(v_l ->> 'noteBagQty', '') <> '' then v_note := _num(v_l ->> 'noteBagQty', 'จำนวนตามใบส่งของ'); end if;
    if v_got <> trunc(v_got) or v_note <> trunc(v_note) then raise exception 'จำนวนถุงต้องเป็นจำนวนเต็ม'; end if;
    if v_got > 0 then
      perform _tx(v_o.bean_id, 'ORDER_RECEIVE', v_got * coalesce(nullif(v_b.bag_size_gram, 0), 1), '', 'SEALED_BAG',
        v_o.order_id, 'ใบส่งของ ' || v_no, _bkk_today());
    end if;
    update purchase_orders set
      status = case when v_got > 0 then 'RECEIVED' else 'NOT_RECEIVED' end,
      received_date = _bkk_today(), delivery_note_no = v_no, delivery_bag_qty = v_note,
      received_bag_qty = v_got, delivery_remark = nullif(v_remark, '')
    where order_id = v_o.order_id;
    perform _audit('RECEIVE_PURCHASE_ORDER', 'PURCHASE_ORDER', v_o.order_id,
      v_b.bean_name || ' สั่ง ' || v_o.actual_order_bag_qty || ' ใบส่ง ' || coalesce(v_note::text, '-') || ' ได้รับ ' || v_got || ' ถุง (ใบส่งของ ' || v_no || ')'
      || case when v_remark <> '' then ' | ' || v_remark else '' end);
    v_n := v_n + 1;
    if v_got < v_o.actual_order_bag_qty then v_short := v_short + 1; end if;
  end loop;
  return jsonb_build_object('success', true, 'message', 'ตรวจรับ ' || v_n || ' รายการเรียบร้อย'
    || case when v_short > 0 then ' (ได้ไม่ครบ ' || v_short || ' รายการ)' else '' end);
end $$;
revoke execute on function api_receivedelivery(jsonb) from public, anon, authenticated;

-- แก้ฟังก์ชันเดิมเฉพาะจุด (หยุดทั้งหมดถ้าหาจุดแก้ไม่เจอ)
do $m$
declare r record; d text;
begin
  for r in select * from (values
    ('_fn_page(text)', $q$when 'receivepurchaseorder' then 'purchaseOrder'$q$,
      $q$when 'receivepurchaseorder' then 'purchaseOrder' when 'receivedelivery' then 'purchaseOrder'$q$),
    ('api_getpurchaseorders(jsonb)', $q$'receivedDate', o.received_date,$q$,
      $q$'receivedDate', o.received_date, 'receivedBagQty', o.received_bag_qty, 'deliveryNoteNo', o.delivery_note_no, 'deliveryBagQty', o.delivery_bag_qty, 'deliveryRemark', o.delivery_remark,$q$),
    ('api_cancelpurchaseorder(jsonb)', $q$status in ('RECEIVED', 'PARTIALLY_RECEIVED')$q$,
      $q$status in ('RECEIVED', 'PARTIALLY_RECEIVED', 'NOT_RECEIVED')$q$)
  ) as t(f, old, new) loop
    d := pg_get_functiondef(r.f::regprocedure);
    if position(r.new in d) > 0 then continue; end if;
    if position(r.old in d) = 0 then raise exception 'แก้ % ไม่สำเร็จ', r.f; end if;
    execute replace(d, r.old, r.new);
  end loop;
end $m$;

commit;
