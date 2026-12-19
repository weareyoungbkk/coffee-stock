-- เพิ่มธีม Christmas & New Year ให้ Admin เปิด/ปิดได้ (รันใน Supabase > SQL Editor ครั้งเดียว)
-- แก้เฉพาะรายชื่อธีมที่ยอมรับใน api_setenabledthemes: เพิ่ม 'christmas' ต่อท้าย
-- ธีมเดิม (original, simple, fresh) และค่า EnabledThemes ปัจจุบันไม่ถูกเปลี่ยน
-- หลังรัน: Admin เข้า "จัดการผู้ใช้" > ธีมที่เปิดให้ใช้ > ติ๊ก Christmas & New Year > บันทึกธีม

create or replace function api_setenabledthemes(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_list text[]; v_t text; v_out text[] := '{}';
begin
  perform _require(array['ADMIN']);
  select array_agg(x) into v_list from jsonb_array_elements_text(coalesce(a -> 0, '[]'::jsonb)) x;
  foreach v_t in array array['original','simple','fresh','christmas'] loop
    if v_t = any (coalesce(v_list, '{}')) then v_out := v_out || v_t; end if;
  end loop;
  if array_length(v_out, 1) is null then raise exception 'ต้องเปิดใช้ธีมอย่างน้อย 1 ธีม'; end if;
  insert into settings (key, value, description) values ('EnabledThemes', array_to_string(v_out, ','), 'ธีมที่เปิดให้ผู้ใช้เลือก คั่นด้วย comma')
  on conflict (key) do update set value = excluded.value;
  perform _audit('UPDATE_THEMES', 'SETTINGS', 'EnabledThemes', 'ธีมที่เปิดใช้: ' || array_to_string(v_out, ', '));
  return jsonb_build_object('success', true, 'themes', to_jsonb(v_out));
end $$;
