-- 10_branches.sql  สองสาขา: We Are Young (way) และ The Great Coffee (tgc)
create table if not exists branches (
  branch_id text primary key, name text not null, tag text not null, theme text,
  check (theme is null or theme in ('original','simple','fresh','christmas')));
alter table branches enable row level security;
revoke all on branches from anon, authenticated;
insert into branches values ('way','We Are Young','WAY',null), ('tgc','The Great Coffee','TGC','fresh') on conflict do nothing;
alter table users add column if not exists branch_id text not null default 'way' references branches;
alter table beans_master add column if not exists branch_id text not null default 'way' references branches;
alter table audit_log add column if not exists branch_id text;
create or replace function _branch() returns text language sql stable security definer set search_path = public as $$
  select case when m.role = 'ADMIN'
    then coalesce((select b.branch_id from branches b where b.branch_id = current_setting('app.branch', true)), m.branch_id)
    else m.branch_id end
  from _me() m $$;
create function pg_temp.p(f text, variadic x text[]) returns void language plpgsql as $f$
declare d text := pg_get_functiondef(('public.'||f)::regproc); i int;
begin
  for i in 1..array_length(x,1) by 2 loop
    if (length(d)-length(replace(d,x[i],'')))/length(x[i]) <> 1 then raise exception 'patch mismatch % #%', f, i; end if;
    d := replace(d, x[i], x[i+1]);
  end loop;
  execute d;
end $f$;
select pg_temp.p($q$_bean$q$,
$q$ STABLE SECU$q$,
$q$ SECU$q$,
$q$_id; end if;$q$,
$q$_id; end if;
  if (_me()).role is distinct from 'ADMIN' and v_b.branch_id is distinct from _branch() then
    raise exception 'ไม่พบชนิดเมล็ดกาแฟนี้ในสาขาของคุณ';
  end if;
  perform set_config('app.audit_branch', v_b.branch_id, true);$q$);
select pg_temp.p($q$_audit$q$,
$q$id, details)$q$,
$q$id, details, branch_id)$q$,
$q$tails, ''));$q$,
$q$tails, ''), coalesce(nullif(current_setting('app.audit_branch', true), ''), _branch()));$q$);
select pg_temp.p($q$_prev_closing$q$,
$q$PPER'); end $q$,
$q$PPER') - _sum_tx(p_bean, p_date, 'OPEN_BAG', 'GRINDER_HOPPER') + _sum_tx(p_bean, p_date, 'WASTE', null); end $q$);
select pg_temp.p($q$api_getstockbalance$q$,
$q$, 'ADMIN']);$q$,
$q$, 'ADMIN']);
  perform _bean(a ->> 0);$q$);
select pg_temp.p($q$api_getstockbalancebylocation$q$,
$q$, 'ADMIN']);$q$,
$q$, 'ADMIN']);
  perform _bean(a ->> 0);$q$);
select pg_temp.p($q$api_getactivebeans$q$,
$q$e b.active);$q$,
$q$e b.active and b.branch_id = _branch());$q$);
select pg_temp.p($q$api_getallbeans$q$,
$q$s_master b);$q$,
$q$s_master b where b.branch_id = _branch());$q$);
select pg_temp.p($q$api_getdailyclosingdata$q$,
$q$e b.active);$q$,
$q$e b.active and b.branch_id = _branch());$q$);
select pg_temp.p($q$api_getdashboarddata$q$,
$q$b.active) z;$q$,
$q$b.active and b.branch_id = _branch()) z;$q$);
select pg_temp.p($q$api_getshotdata$q$,
$q$active), '[]$q$,
$q$active and b.branch_id = _branch()), '[]$q$,
$q$ay - 6), '[]$q$,
$q$ay - 6
        and s.bean_id in (select bean_id from beans_master where branch_id = _branch())), '[]$q$);
select pg_temp.p($q$api_getweeklyusagereport$q$,
$q$b where b.active;$q$,
$q$b where b.active and b.branch_id = _branch();$q$);
select pg_temp.p($q$api_getwastelog$q$,
$q$today() - 30$q$,
$q$today() - 30
      and b.branch_id = _branch()$q$);
select pg_temp.p($q$api_gettransactionhistory$q$,
$q$where (v_f -$q$,
$q$where m.branch_id = _branch() and (v_f -$q$);
select pg_temp.p($q$api_calculaterecommendedorders$q$,
$q${}'::jsonb);$q$,
$q${}'::jsonb); v_admin boolean;$q$,
$q$perform _require(array['HEAD_BAR', 'ADMIN'])$q$,
$q$v_admin := (_require(array['HEAD_BAR', 'ADMIN'])).role = 'ADMIN'$q$,
$q$order by coalesce(b.display_order, 0)), '[]'::jsonb)
    from beans_master b where b.active$q$,
$q$|| case when v_admin then jsonb_build_object('beanName', '[' || br.tag || '] ' || b.bean_name) else '{}'::jsonb end
      order by b.branch_id desc, coalesce(b.display_order, 0)), '[]'::jsonb)
    from beans_master b join branches br using (branch_id)
    where b.active and (v_admin or b.branch_id = _branch())$q$);
select pg_temp.p($q$api_getpurchaseorders$q$,
$q${}'::jsonb);$q$,
$q${}'::jsonb); v_admin boolean;$q$,
$q$perform _require(array['STAFF', 'HEAD_BAR', 'ADMIN'])$q$,
$q$v_admin := (_require(array['STAFF', 'HEAD_BAR', 'ADMIN'])).role = 'ADMIN'$q$,
$q$me', coalesc$q$,
$q$me', case when v_admin then coalesce('[' || (select tag from branches br where br.branch_id = m.branch_id) || '] ', '') else '' end || coalesc$q$,
$q$v_f ->> 'status' is null or o.status = v_f ->> 'status'$q$,
$q$(v_f ->> 'status' is null or o.status = v_f ->> 'status')
      and (v_admin or m.branch_id = _branch())$q$);
select pg_temp.p($q$api_createbean$q$,
$q$where lower($q$,
$q$where branch_id = _branch() and lower($q$,
$q$ updated_by)$q$,
$q$ updated_by, branch_id)$q$,
$q$ v_u.email);$q$,
$q$ v_u.email, _branch());$q$);
select pg_temp.p($q$api_updatebean$q$,
$q$n_id <> v_id$q$,
$q$n_id <> v_id and branch_id = (_bean(v_id)).branch_id$q$);
select pg_temp.p($q$api_getactivitylog$q$,
$q$tions) order$q$,
$q$tions)
      and (v_page = 'userManagement' or (v_page = 'purchaseOrder' and v_u.role = 'ADMIN') or coalesce(branch_id, 'way') = _branch())
    order$q$);
select pg_temp.p($q$api_getcurrentuser$q$,
$q$(v_u.role));$q$,
$q$(v_u.role), 'branchId', _branch(),
    'branches', (select jsonb_agg(jsonb_build_object('id', branch_id, 'name', name, 'tag', tag, 'theme', theme) order by branch_id desc) from branches));$q$);
select pg_temp.p($q$api_getsettings$q$,
$q$m settings);$q$,
$q$m settings)
    || (select jsonb_build_object('StoreName', name, 'BranchTheme', theme) from branches where branch_id = _branch());$q$);
select pg_temp.p($q$api_listusers$q$,
$q$role', role,$q$,
$q$role', role, 'branchId', branch_id,$q$);
select pg_temp.p($q$api_updateuser$q$,
$q$้';
  end if;$q$,
$q$้';
  end if;
  if v_d ? 'branchId' and not exists (select 1 from branches where branch_id = v_d ->> 'branchId') then
    raise exception 'สาขาไม่ถูกต้อง';
  end if;$q$,
$q$te users set$q$,
$q$te users set
    branch_id = case when v_d ? 'branchId' then v_d ->> 'branchId' else branch_id end,$q$);
create or replace function api_setbranchtheme(a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id text := a -> 0 ->> 'branchId'; v_theme text := nullif(a -> 0 ->> 'theme', '');
begin
  perform _require(array['ADMIN']);
  update branches set theme = v_theme where branch_id = v_id;
  if not found then raise exception 'สาขาไม่ถูกต้อง'; end if;
  perform _audit('UPDATE_THEMES', 'SETTINGS', v_id, 'ธีมประจำสาขา ' || v_id || ': ' || coalesce(v_theme, 'ตามธีมที่เปิดให้ใช้'));
  return jsonb_build_object('success', true);
end $$;
drop function public.api(text, jsonb);
CREATE OR REPLACE FUNCTION public.api(fn text, args jsonb DEFAULT '[]'::jsonb, p_branch text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_res jsonb; v_page text; v_me users;
begin
  perform set_config('app.branch', coalesce(p_branch, ''), true);
  perform set_config('app.audit_branch', '', true);
  if fn is null or fn !~ '^[A-Za-z]+$' then raise exception 'ไม่รู้จักคำสั่ง'; end if;
  if to_regprocedure(format('public.%I(jsonb)', 'api_' || lower(fn))) is null then
    raise exception 'ยังไม่มีคำสั่ง % ในระบบใหม่', fn;
  end if;
  v_page := _fn_page(fn);
  if v_page is not null then
    v_me := _me();
    if v_me.email is null then raise exception 'ไม่มีสิทธิ์เข้าใช้งานระบบ'; end if;
    if v_me.role <> 'ADMIN' and not exists (select 1 from role_permissions where role = v_me.role and page = v_page and allowed) then
      raise exception 'บทบาทของคุณไม่มีสิทธิ์เข้าถึงส่วนนี้';
    end if;
  end if;
  execute format('select public.%I($1)', 'api_' || lower(fn)) into v_res using coalesce(args, '[]'::jsonb);
  return v_res;
end $function$;
revoke execute on function public.api(text, jsonb, text), public.api_setbranchtheme(jsonb) from public, anon;
grant execute on function public.api(text, jsonb, text), public.api_setbranchtheme(jsonb) to authenticated, service_role;
revoke execute on function public._branch() from public, anon, authenticated;
notify pgrst, 'reload schema';
