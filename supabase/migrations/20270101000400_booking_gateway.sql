-- Issue 4: server-only booking gateway. Apply only alongside the configured
-- CAPTCHA proxy/Edge Function and matching website release, after staging QA.
create table private.booking_gateway_requests (
  request_key uuid primary key,
  actor_id uuid,
  kind text not null check (kind in ('single','trip')),
  payload_hash text not null,
  verified_until timestamptz not null,
  result jsonb,
  created_at timestamptz not null default now()
);
create table private.booking_gateway_rate_buckets (
  scope text not null,
  window_start timestamptz not null,
  attempts integer not null check (attempts > 0),
  primary key (scope, window_start)
);
alter table private.booking_gateway_requests enable row level security;
alter table private.booking_gateway_rate_buckets enable row level security;
revoke all on private.booking_gateway_requests, private.booking_gateway_rate_buckets from public,anon,authenticated;

-- Guest email cannot exhaust another network's limit. IP and verified account
-- limits apply independently; attempts count even when CAPTCHA or booking fails.
create function public.booking_gateway_attempt(p_ip_digest text,p_identity_digest text,p_authenticated boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_now timestamptz := clock_timestamp();
  v_ip_window timestamptz := to_timestamp(floor(extract(epoch from v_now)/600)*600);
  v_identity_window timestamptz := to_timestamp(floor(extract(epoch from v_now)/3600)*3600);
  v_ip_count integer; v_identity_count integer; v_retry integer := 0;
begin
  if p_ip_digest is null or p_ip_digest !~ '^[0-9a-f]{64}$'
    or p_identity_digest is null or p_identity_digest !~ '^[0-9a-f]{64}$'
    or p_authenticated is null then raise exception 'Invalid rate-limit scope'; end if;
  insert into private.booking_gateway_rate_buckets as b(scope,window_start,attempts)
    values('ip:'||p_ip_digest,v_ip_window,1)
    on conflict(scope,window_start) do update set attempts=least(b.attempts,1000000)+1 returning attempts into v_ip_count;
  -- Do not consume another identity's quota when the IP is already blocked.
  if v_ip_count > 5 then
    return jsonb_build_object('allowed',false,'retry_after',greatest(1,ceil(extract(epoch from v_ip_window+interval '10 minutes'-v_now))::integer));
  end if;
  insert into private.booking_gateway_rate_buckets as b(scope,window_start,attempts)
    values((case when p_authenticated then 'account:' else 'ip-email:' end)||p_identity_digest,v_identity_window,1)
    on conflict(scope,window_start) do update set attempts=least(b.attempts,1000000)+1 returning attempts into v_identity_count;
  if v_identity_count > 3 then
    v_retry:=greatest(1,ceil(extract(epoch from v_identity_window+interval '1 hour'-v_now))::integer);
  end if;
  return jsonb_build_object('allowed',v_retry=0,'retry_after',v_retry);
end;
$$;

create function public.booking_gateway_lookup(p_key uuid,p_actor uuid,p_kind text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_row private.booking_gateway_requests; v_hash text;
begin
  if p_key is null or p_kind is null or p_kind not in ('single','trip') or p_payload is null
    or jsonb_typeof(p_payload)<>'object' or octet_length(p_payload::text)>32768
    or (p_kind='trip' and p_actor is null) then raise exception 'Invalid booking submission'; end if;
  v_hash:=encode(sha256(convert_to(p_payload::text,'UTF8')),'hex');
  select * into v_row from private.booking_gateway_requests where request_key=p_key;
  if not found then return jsonb_build_object('state','needs_captcha'); end if;
  if v_row.actor_id is distinct from p_actor or v_row.kind<>p_kind or v_row.payload_hash<>v_hash then
    return jsonb_build_object('state','conflict');
  end if;
  if v_row.result is not null then return jsonb_build_object('state','completed','result',v_row.result); end if;
  return jsonb_build_object('state',case when v_row.verified_until>clock_timestamp() then 'verified' else 'needs_captcha' end);
end;
$$;

-- Called ONLY by the trusted server after Turnstile verification. The short
-- authorization survives a failed/rolled-back booking transaction or lost response.
create function public.booking_gateway_authorize(p_key uuid,p_actor uuid,p_kind text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_state jsonb;
begin
  v_state:=public.booking_gateway_lookup(p_key,p_actor,p_kind,p_payload);
  if v_state->>'state'='conflict' or v_state->>'state'='completed' then return v_state; end if;
  insert into private.booking_gateway_requests as r(request_key,actor_id,kind,payload_hash,verified_until)
    values(p_key,p_actor,p_kind,encode(sha256(convert_to(p_payload::text,'UTF8')),'hex'),clock_timestamp()+interval '10 minutes')
    on conflict(request_key) do update set verified_until=excluded.verified_until
      where r.actor_id is not distinct from excluded.actor_id and r.kind=excluded.kind
        and r.payload_hash=excluded.payload_hash and r.result is null;
  return public.booking_gateway_lookup(p_key,p_actor,p_kind,p_payload);
end;
$$;

create function public.booking_gateway_submit(p_key uuid,p_actor uuid,p_kind text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_state jsonb; v_result jsonb; v_booking public.booking_enquiries; v_trip uuid; v_count integer;
begin
  -- A row lock serializes same-key concurrent submissions. Journal and all
  -- bookings/inventory changes commit together or roll back together.
  perform 1 from private.booking_gateway_requests where request_key=p_key for update;
  v_state:=public.booking_gateway_lookup(p_key,p_actor,p_kind,p_payload);
  if v_state->>'state'<>'verified' then return v_state; end if;
  -- p_actor originates only from server-verified Auth; this function is
  -- service_role-only. Preserve auth.uid() in the existing protected RPCs.
  perform set_config('request.jwt.claim.sub',coalesce(p_actor::text,''),true);
  perform set_config('request.jwt.claim.role',case when p_actor is null then 'anon' else 'authenticated' end,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',p_actor,'role',case when p_actor is null then 'anon' else 'authenticated' end)::text,true);
  if p_kind='trip' then
    v_trip:=(p_payload->>'p_trip_id')::uuid;
    perform 1 from public.trips where id=v_trip and user_id=p_actor for update;
    if not found then raise exception 'Trip not found'; end if;
    select count(*) into v_count from public.trip_items where trip_id=v_trip and selected and booking_status='not_requested';
    if v_count>10 then raise exception 'Select no more than 10 services per submission'; end if;
    if v_count=0 then raise exception 'No unrequested services selected'; end if;
    select coalesce(jsonb_agg(jsonb_build_object('id',b.id,'booking_reference',b.booking_reference,'status',b.status)),'[]'::jsonb)
      into v_result from public.request_trip_bookings(v_trip,p_key) b;
    -- Also enforce on actual results in case the selection changed concurrently.
    if jsonb_array_length(v_result)>10 then raise exception 'Select no more than 10 services per submission'; end if;
    if jsonb_array_length(v_result)=0 then raise exception 'No unrequested services selected'; end if;
  else
    v_booking:=public.create_priced_booking_request(
      (p_payload->>'p_listing_id')::uuid,(p_payload->>'p_availability_id')::uuid,
      (p_payload->>'p_room_id')::uuid,(p_payload->>'p_rate_plan_id')::uuid,
      (p_payload->>'p_requested_date')::date,(p_payload->>'p_check_out_date')::date,
      (p_payload->>'p_requested_time')::time,
      coalesce((p_payload->>'p_adults')::integer,1),coalesce((p_payload->>'p_children')::integer,0),coalesce((p_payload->>'p_rooms')::integer,1),
      p_payload->>'p_guest_full_name',p_payload->>'p_guest_email',p_payload->>'p_guest_phone',p_payload->>'p_guest_message',
      array(select jsonb_array_elements_text(coalesce(p_payload->'p_optional_component_ids','[]'::jsonb))::uuid),
      (p_payload->>'p_pickup_location_id')::uuid,(p_payload->>'p_dropoff_location_id')::uuid);
    v_result:=jsonb_build_object('id',v_booking.id,'booking_reference',v_booking.booking_reference,'status',v_booking.status,
      'quoted_total',v_booking.quoted_total,'quote_currency',v_booking.quote_currency);
  end if;
  update private.booking_gateway_requests set result=v_result where request_key=p_key;
  return jsonb_build_object('state','completed','result',v_result);
end;
$$;

-- Never expose these entrypoints through guest/signed-in PostgREST roles.
revoke all on function public.create_booking_request(uuid,uuid,uuid,uuid,date,date,time,integer,integer,integer,text,text,text,text) from public,anon,authenticated;
revoke all on function public.create_priced_booking_request(uuid,uuid,uuid,uuid,date,date,time,integer,integer,integer,text,text,text,text,uuid[],uuid,uuid) from public,anon,authenticated;
revoke all on function public.create_package_booking_request(uuid,uuid,date,time,integer,integer,text,text,text,text,uuid,uuid) from public,anon,authenticated;
revoke all on function public.request_trip_bookings(uuid,uuid) from public,anon,authenticated;
revoke insert on public.booking_enquiries from public,anon,authenticated;
revoke all on function public.booking_gateway_attempt(text,text,boolean) from public,anon,authenticated;
revoke all on function public.booking_gateway_lookup(uuid,uuid,text,jsonb) from public,anon,authenticated;
revoke all on function public.booking_gateway_authorize(uuid,uuid,text,jsonb) from public,anon,authenticated;
revoke all on function public.booking_gateway_submit(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.booking_gateway_attempt(text,text,boolean),public.booking_gateway_lookup(uuid,uuid,text,jsonb),public.booking_gateway_authorize(uuid,uuid,text,jsonb),public.booking_gateway_submit(uuid,uuid,text,jsonb) to service_role;
notify pgrst,'reload schema';
