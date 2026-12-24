-- ชื่อในใบสั่งซื้อ (beans_master.short_name, ไม่บังคับ) ใช้กับฐานจริงแล้ว: migration po_order_name
do $m$
declare d text;
begin
  d := pg_get_functiondef('public._po_row(beans_master,numeric)'::regprocedure);
  if position('orderName' in d) = 0 then
    execute replace(d, $q$'beanName', b.bean_name,$q$, $q$'beanName', b.bean_name, 'orderName', nullif(nullif(b.short_name, ''), b.bean_name),$q$);
  end if;
  d := pg_get_functiondef('public.api_getpurchaseorders(jsonb)'::regprocedure);
  if position('orderName' in d) = 0 then
    execute replace(d, $q$'actualOrderGram', o.actual_order_gram,$q$, $q$'actualOrderGram', o.actual_order_gram, 'orderName', nullif(nullif(m.short_name, ''), m.bean_name),$q$);
  end if;
end $m$;
