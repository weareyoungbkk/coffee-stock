-- รายงานการใช้เมล็ดรายสัปดาห์ (สัปดาห์เริ่มวันเสาร์) อิงยอดใช้จาก daily_closing
create or replace function api_getweeklyusagereport(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_ws date; v_pws date; v_rows jsonb; v_sum jsonb;
  v_order jsonb := '["SAT","SUN","MON","TUE","WED","THU","FRI"]';
  v_labels jsonb := '{"SAT":"เสาร์","SUN":"อาทิตย์","MON":"จันทร์","TUE":"อังคาร","WED":"พุธ","THU":"พฤหัส","FRI":"ศุกร์"}';
begin
  perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN']);
  v_ws := _week_start(coalesce(nullif(a ->> 0, '')::date, _bkk_today()));
  v_pws := v_ws - 7;

  create temp table if not exists _wk (bean_id text, bean_name text, d jsonb, tot numeric, prev numeric, stock numeric) on commit drop;
  truncate _wk;
  insert into _wk
  select b.bean_id, b.bean_name,
    (select jsonb_object_agg(k.code, coalesce((select sum(c.calculated_usage_gram) from daily_closing c
        where c.bean_id = b.bean_id and c.business_date = v_ws + k.i), 0))
     from (values ('SAT',0),('SUN',1),('MON',2),('TUE',3),('WED',4),('THU',5),('FRI',6)) k(code, i)),
    coalesce((select sum(c.calculated_usage_gram) from daily_closing c
        where c.bean_id = b.bean_id and c.business_date between v_ws and v_ws + 6), 0),
    coalesce((select sum(c.calculated_usage_gram) from daily_closing c
        where c.bean_id = b.bean_id and c.business_date between v_pws and v_pws + 6), 0),
    (_stock_obj(b.bean_id) ->> 'totalGram')::numeric
  from beans_master b where b.active;

  select coalesce(jsonb_agg(jsonb_build_object(
      'beanId', bean_id, 'beanName', bean_name, 'dailyUsage', d,
      'weekTotalGram', tot, 'previousWeekTotalGram', prev, 'differenceGram', tot - prev,
      'percentChange', case when prev > 0 then round((tot - prev) / prev * 100, 1) when tot > 0 then 100 else 0 end,
      'averagePerDayGram', round(tot / 7)) order by tot desc, bean_name), '[]'::jsonb)
  into v_rows from _wk where tot > 0 or prev > 0;

  v_sum := jsonb_build_object(
    'totalUsageGram', (select coalesce(sum(tot), 0) from _wk),
    'mostUsedBean', (select jsonb_build_object('beanName', bean_name, 'gram', tot) from _wk where tot > 0 order by tot desc limit 1),
    'mostIncreasedBean', (select jsonb_build_object('beanName', bean_name, 'gram', tot - prev) from _wk where tot - prev > 0 order by tot - prev desc limit 1),
    'lowestStockBean', (select jsonb_build_object('beanName', bean_name, 'gram', stock) from _wk order by stock limit 1));

  return jsonb_build_object('weekRange', jsonb_build_object('start', v_ws, 'end', v_ws + 6),
    'weekdayOrder', v_order, 'weekdayLabels', v_labels, 'rows', v_rows, 'summary', v_sum);
end $$;

create or replace function api_exportweeklyreportcsv(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; v_csv text; v_row jsonb; v_codes text[] := array['SAT','SUN','MON','TUE','WED','THU','FRI'];
begin
  r := api_getweeklyusagereport(a);
  v_csv := 'ชื่อเมล็ด,เสาร์,อาทิตย์,จันทร์,อังคาร,พุธ,พฤหัส,ศุกร์,รวมสัปดาห์นี้,สัปดาห์ก่อน,ส่วนต่าง,% เปลี่ยนแปลง,เฉลี่ย/วัน' || E'\n';
  for v_row in select * from jsonb_array_elements(r -> 'rows') loop
    v_csv := v_csv || '"' || replace(v_row ->> 'beanName', '"', '""') || '",'
      || (select string_agg(coalesce(v_row -> 'dailyUsage' ->> c, '0'), ',' order by array_position(v_codes, c)) from unnest(v_codes) c)
      || ',' || (v_row ->> 'weekTotalGram') || ',' || (v_row ->> 'previousWeekTotalGram') || ',' || (v_row ->> 'differenceGram')
      || ',' || (v_row ->> 'percentChange') || ',' || (v_row ->> 'averagePerDayGram') || E'\n';
  end loop;
  return to_jsonb(v_csv);
end $$;

grant execute on function api_getweeklyusagereport(jsonb), api_exportweeklyreportcsv(jsonb) to authenticated, service_role;
