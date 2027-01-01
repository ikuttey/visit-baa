-- Server-admin-only durable rate configuration. Identity thresholds remain separate
-- from the shared-IP ceiling; guest email is never a globally blockable key.
create table private.booking_gateway_rate_config (
  singleton boolean primary key default true check (singleton),
  ip_attempts_per_10_minutes integer not null default 60 check (ip_attempts_per_10_minutes between 1 and 10000),
  account_attempts_per_hour integer not null default 6 check (account_attempts_per_hour between 1 and 1000),
  guest_pair_attempts_per_hour integer not null default 6 check (guest_pair_attempts_per_hour between 1 and 1000)
);
insert into private.booking_gateway_rate_config(singleton) values(true);
alter table private.booking_gateway_rate_config enable row level security;
revoke all on private.booking_gateway_rate_config from public,anon,authenticated,service_role;

create or replace function public.booking_gateway_attempt(p_ip_digest text,p_identity_digest text,p_authenticated boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_now timestamptz := clock_timestamp();
  v_ip_window timestamptz := to_timestamp(floor(extract(epoch from v_now)/600)*600);
  v_identity_window timestamptz := to_timestamp(floor(extract(epoch from v_now)/3600)*3600);
  v_limits private.booking_gateway_rate_config;
  v_ip_count integer; v_identity_count integer; v_retry integer := 0;
begin
  if p_ip_digest is null or p_ip_digest !~ '^[0-9a-f]{64}$'
    or p_identity_digest is null or p_identity_digest !~ '^[0-9a-f]{64}$'
    or p_authenticated is null then raise exception 'Invalid rate-limit scope'; end if;
  select * into strict v_limits from private.booking_gateway_rate_config where singleton;
  insert into private.booking_gateway_rate_buckets as b(scope,window_start,attempts)
    values('ip:'||p_ip_digest,v_ip_window,1)
    on conflict(scope,window_start) do update set attempts=least(b.attempts,1000000)+1 returning attempts into v_ip_count;
  -- Do not consume another identity's quota when the IP is already blocked.
  if v_ip_count > v_limits.ip_attempts_per_10_minutes then
    return jsonb_build_object('allowed',false,'retry_after',greatest(1,ceil(extract(epoch from v_ip_window+interval '10 minutes'-v_now))::integer));
  end if;
  insert into private.booking_gateway_rate_buckets as b(scope,window_start,attempts)
    values((case when p_authenticated then 'account:' else 'ip-email:' end)||p_identity_digest,v_identity_window,1)
    on conflict(scope,window_start) do update set attempts=least(b.attempts,1000000)+1 returning attempts into v_identity_count;
  if v_identity_count > (case when p_authenticated then v_limits.account_attempts_per_hour else v_limits.guest_pair_attempts_per_hour end) then
    v_retry:=greatest(1,ceil(extract(epoch from v_identity_window+interval '1 hour'-v_now))::integer);
  end if;
  return jsonb_build_object('allowed',v_retry=0,'retry_after',v_retry);
end;
$$;

revoke all on function public.booking_gateway_attempt(text,text,boolean) from public,anon,authenticated;
grant execute on function public.booking_gateway_attempt(text,text,boolean) to service_role;
notify pgrst,'reload schema';
