-- Run only on an isolated local/staging DB after applying all branch migrations.
-- No real customers, emails, payments, bookings or production access.
begin;
do $$
declare
  v_func text; v_role text; v_key uuid:=gen_random_uuid(); v_payload jsonb:='{"p_listing_id":"7a42f5c1-618a-475c-83a2-4f89b7c72be8","p_guest_email":"guest@example.test"}';
  v_ip text:=encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex');
  v_pair text:=encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex');
  v_other_ip text:=encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex');
  v_other_pair text:=encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex');
  v_result jsonb; i integer;
begin
  foreach v_func in array array[
    'public.create_booking_request(uuid,uuid,uuid,uuid,date,date,time,integer,integer,integer,text,text,text,text)',
    'public.create_priced_booking_request(uuid,uuid,uuid,uuid,date,date,time,integer,integer,integer,text,text,text,text,uuid[],uuid,uuid)',
    'public.create_package_booking_request(uuid,uuid,date,time,integer,integer,text,text,text,text,uuid,uuid)',
    'public.request_trip_bookings(uuid,uuid)',
    'public.booking_gateway_attempt(text,text,boolean)',
    'public.booking_gateway_lookup(uuid,uuid,text,jsonb)',
    'public.booking_gateway_authorize(uuid,uuid,text,jsonb)',
    'public.booking_gateway_submit(uuid,uuid,text,jsonb)'
  ] loop
    foreach v_role in array array['anon','authenticated'] loop
      if has_function_privilege(v_role,v_func,'EXECUTE') then raise exception 'Bypass via % for %',v_func,v_role; end if;
    end loop;
  end loop;
  if has_table_privilege('anon','public.booking_enquiries','INSERT') or has_table_privilege('authenticated','public.booking_enquiries','INSERT') then raise exception 'Direct insert remains'; end if;
  if not has_function_privilege('service_role','public.booking_gateway_submit(uuid,uuid,text,jsonb)','EXECUTE') then raise exception 'Service RPC missing'; end if;
  if public.booking_gateway_lookup(v_key,null,'single',v_payload)->>'state'<>'needs_captcha' then raise exception 'Unauthorized submission'; end if;
  if public.booking_gateway_submit(v_key,null,'single',v_payload)->>'state'<>'needs_captcha' then raise exception 'Unverified submission allowed'; end if;
  if public.booking_gateway_authorize(v_key,null,'single',v_payload)->>'state'<>'verified' then raise exception 'Authorization not stored'; end if;
  if public.booking_gateway_lookup(v_key,gen_random_uuid(),'single',v_payload)->>'state'<>'conflict' then raise exception 'Cross-actor key reuse'; end if;
  if public.booking_gateway_lookup(v_key,null,'single',v_payload||'{"p_guest_email":"other@example.test"}')->>'state'<>'conflict' then raise exception 'Payload key reuse'; end if;
  -- Simulate a transaction failure using an invalid listing/date payload. Authorization must survive.
  begin
    perform public.booking_gateway_submit(v_key,null,'single',v_payload);
    raise exception 'Expected invalid booking failure';
  exception when others then
    if sqlerrm='Expected invalid booking failure' then raise; end if;
  end;
  if public.booking_gateway_lookup(v_key,null,'single',v_payload)->>'state'<>'verified' then raise exception 'Retry authorization lost'; end if;
  -- Defaults permit distinct travellers behind shared hotel/airport NATs.
  if has_table_privilege('anon','private.booking_gateway_rate_config','UPDATE')
     or has_table_privilege('authenticated','private.booking_gateway_rate_config','UPDATE')
     or has_table_privilege('service_role','private.booking_gateway_rate_config','UPDATE') then
    raise exception 'Rate configuration is not administrator-only';
  end if;
  for i in 1..12 loop
    if not (public.booking_gateway_attempt(v_ip,encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex'),false)->>'allowed')::boolean then
      raise exception 'Shared IP prematurely rate limited';
    end if;
  end loop;
  -- Explicitly configure tighter thresholds to check exact boundaries.
  update private.booking_gateway_rate_config set ip_attempts_per_10_minutes=5,account_attempts_per_hour=3,guest_pair_attempts_per_hour=3;
  v_ip:=encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex');
  for i in 1..3 loop
    if not (public.booking_gateway_attempt(v_ip,v_pair,false)->>'allowed')::boolean then raise exception 'Premature quota'; end if;
  end loop;
  if (public.booking_gateway_attempt(v_ip,v_pair,false)->>'allowed')::boolean then raise exception 'Missing pair limit'; end if;
  if not (public.booking_gateway_attempt(v_other_ip,v_other_pair,false)->>'allowed')::boolean then raise exception 'Global email lockout'; end if;
  if not (public.booking_gateway_attempt(v_ip,v_other_pair,false)->>'allowed')::boolean then raise exception 'Premature IP limit'; end if;
  v_result:=public.booking_gateway_attempt(v_ip,v_other_pair,false);
  if (v_result->>'allowed')::boolean or (v_result->>'retry_after')::integer<=0 then raise exception 'Missing IP limit or retry time'; end if;
  -- Verified account is capped across networks, without affecting guest email quotas.
  v_pair:=encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex');
  for i in 1..3 loop
    if not (public.booking_gateway_attempt(encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex'),v_pair,true)->>'allowed')::boolean then raise exception 'Premature account quota';end if;
  end loop;
  if (public.booking_gateway_attempt(encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex'),v_pair,true)->>'allowed')::boolean then raise exception 'Missing cross-network account quota';end if;
end $$;
rollback;
