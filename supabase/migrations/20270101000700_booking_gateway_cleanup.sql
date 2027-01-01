-- Retention only for stale quotas and unfinished, expired verification tickets.
-- Completed results remain indefinitely to preserve booking idempotency.
-- pg_cron was installed by 20260824203942_operator_inventory_holds_v2.
create index if not exists booking_gateway_rate_window_cleanup_idx
  on private.booking_gateway_rate_buckets(window_start);
create index if not exists booking_gateway_unfinished_cleanup_idx
  on private.booking_gateway_requests(verified_until) where result is null;

-- Invoker rights: cron runs as the migration owner. Never expose this as an RPC.
create function private.cleanup_booking_gateway()
returns jsonb language plpgsql security invoker set search_path='' as $$
declare v_now timestamptz:=clock_timestamp(); v_buckets integer; v_requests integer;
begin
  -- Bound each run; avoid waiting for ongoing submissions or quota updates.
  with stale as (
    select scope,window_start from private.booking_gateway_rate_buckets
      where window_start < v_now - interval '48 hours'
      order by window_start limit 10000 for update skip locked
  )
  delete from private.booking_gateway_rate_buckets b using stale s
    where b.scope=s.scope and b.window_start=s.window_start
      and b.window_start < v_now - interval '48 hours';
  get diagnostics v_buckets=row_count;
  -- A grace hour protects near-expiry retries; a locked submission is skipped.
  with stale as (
    select request_key from private.booking_gateway_requests
      where result is null and verified_until < v_now - interval '1 hour'
      order by verified_until limit 10000 for update skip locked
  )
  delete from private.booking_gateway_requests r using stale s
    where r.request_key=s.request_key and r.result is null
      and r.verified_until < v_now - interval '1 hour';
  get diagnostics v_requests=row_count;
  return jsonb_build_object('rate_buckets_deleted',v_buckets,'unfinished_requests_deleted',v_requests);
end;
$$;
revoke all on function private.cleanup_booking_gateway() from public,anon,authenticated,service_role;
select cron.schedule('visit_baa_booking_gateway_cleanup','17 * * * *',
  'select private.cleanup_booking_gateway();');
