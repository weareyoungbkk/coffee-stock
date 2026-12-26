-- ผูกขนาดถุงของสาขา The Great (ขนาดหลัก = 500g) และย้ายยอดเปิดแล้วที่ค้างในขนาดอื่นมาที่ขนาดหลัก
begin;
update beans_master set main_bean_id = 'f59efadc-f94e-4b0b-9665-194126fba3d3'  -- Mae Chan Tai - Medium (500g)
 where bean_id in ('5f4218ff-4d1e-4add-8845-b5b0672c45c9', '653b114b-de7b-4fc5-a851-466975ba28f9');
update beans_master set main_bean_id = 'ed96c8d9-9760-497a-a9c8-91c0bb311fc3'  -- Mae Chan Tai - Honey (500g)
 where bean_id = '7fa149b0-2143-4d32-829f-7217cd4aa43b';

with h as (
  select m.bean_id, m.main_bean_id, _loc_balance(m.bean_id, 'GRINDER_HOPPER') g from beans_master m where m.main_bean_id is not null
)
insert into stock_transactions (transaction_id, date_time, business_date, bean_id, transaction_type, quantity_gram,
  from_location, to_location, reference_id, user_email, user_name, note, is_cancelled)
select gen_random_uuid()::text, now(), _bkk_today(), x.bean, 'SIZE_MOVE', h.g, x.f, x.t, '', 'system', 'system', 'รวมขนาดถุง', false
from h cross join lateral (values (h.bean_id, 'GRINDER_HOPPER', ''), (h.main_bean_id, '', 'GRINDER_HOPPER')) x(bean, f, t)
where h.g > 0;
commit;
