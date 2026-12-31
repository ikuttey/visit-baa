-- Run only against disposable local/staging Supabase as database owner. No mail is sent.
begin;
do $test$
declare a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); n integer;
begin
  begin
    insert into auth.users(id,email,raw_user_meta_data) values(c,c::text||'@example.invalid','{"account_type":"traveler","full_name":"Missing Phone"}');
    raise exception 'Missing signup phone unexpectedly accepted';
  exception when invalid_parameter_value then null;
  end;
  insert into auth.users(id,email,raw_user_meta_data) values
  (a,a::text||'@example.invalid','{"account_type":"traveler","full_name":"Test Traveler","phone":"+960 7771234"}'),
  (b,b::text||'@example.invalid','{"account_type":"traveler","full_name":"Other Traveler","phone":"+960 5551234"}');
  if (select phone from public.profiles where id=a) is distinct from '+960 7771234' then raise exception 'Signup phone not saved'; end if;
  -- Simulate a pre-migration legacy account (admin fixture only).
  update public.profiles set phone=null where id=a;
  perform set_config('request.jwt.claim.sub',a::text,true);
  perform set_config('request.jwt.claims',json_build_object('sub',a,'role','authenticated')::text,true);
  execute 'set local role authenticated';
  update public.profiles set phone='+960 7000000' where id=a;
  get diagnostics n=row_count;
  if n<>1 then raise exception 'Own profile not editable'; end if;
  update public.profiles set phone='+960 9999999' where id=b;
  get diagnostics n=row_count;
  if n<>0 then raise exception 'Other profile editable'; end if;
  begin
    insert into public.user_roles(user_id,role) values(a,'admin');
    raise exception 'Traveler granted admin role';
  exception when insufficient_privilege then null;
  end;
  begin
    update public.profiles set id=b where id=a;
    raise exception 'Traveler changed profile ownership';
  exception when insufficient_privilege then null;
  end;
  execute 'reset role';
  if (select phone from public.profiles where id=a) is distinct from '+960 7000000' then raise exception 'Edited phone not persisted'; end if;
  if (select phone from public.profiles where id=b) is distinct from '+960 5551234' then raise exception 'Other phone changed'; end if;
  if exists(select 1 from public.user_roles where user_id=a and role<>'traveler') then raise exception 'Profile edit changed role'; end if;
end
$test$;
rollback;
