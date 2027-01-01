-- Disposable local or explicitly authorized staging database only. Rollback.
begin;
do $qa$
declare
  expired uuid:=gen_random_uuid(); active_key uuid:=gen_random_uuid();
  grace uuid:=gen_random_uuid(); completed uuid:=gen_random_uuid();
  old_scope text:='cleanup-fixture-old-'||gen_random_uuid();
  new_scope text:='cleanup-fixture-new-'||gen_random_uuid(); outcome jsonb;
begin
  insert into private.booking_gateway_rate_buckets(scope,window_start,attempts) values
  (old_scope,now()-interval '49 hours',1),(new_scope,now()-interval '47 hours',1);
  insert into private.booking_gateway_requests(request_key,kind,payload_hash,verified_until,result) values
  (expired,'single','cleanup-test',now()-interval '2 hours',null),
  (grace,'single','cleanup-test',now()-interval '30 minutes',null),
  (active_key,'single','cleanup-test',now()+interval '3 minutes',null),
  (completed,'single','cleanup-test',now()-interval '7 days','{"booking_reference":"qa-completed"}');
  if not exists(select 1 from cron.job where jobname='visit_baa_booking_gateway_cleanup' and schedule='17 * * * *' and active and command='select private.cleanup_booking_gateway();') then
    raise exception 'Missing active scheduled cleanup';end if;
  if has_function_privilege('anon','private.cleanup_booking_gateway()','EXECUTE')
    or has_function_privilege('authenticated','private.cleanup_booking_gateway()','EXECUTE')
    or has_function_privilege('service_role','private.cleanup_booking_gateway()','EXECUTE') then raise exception 'Cleanup unexpectedly exposed';end if;
  outcome:=private.cleanup_booking_gateway();
  if (outcome->>'rate_buckets_deleted')::int<1 or (outcome->>'unfinished_requests_deleted')::int<1 then raise exception 'Cleanup removed no stale fixture';end if;
  if exists(select 1 from private.booking_gateway_rate_buckets where scope=old_scope)
    or exists(select 1 from private.booking_gateway_requests where request_key=expired) then raise exception 'Stale fixture survived cleanup';end if;
  if not exists(select 1 from private.booking_gateway_rate_buckets where scope=new_scope)
    or (select count(*) from private.booking_gateway_requests where request_key in(active_key,grace,completed))<>3
    or (select result->>'booking_reference' from private.booking_gateway_requests where request_key=completed) is distinct from 'qa-completed' then
    raise exception 'Cleanup deleted current quota, recent/active ticket or completed key';end if;
end;$qa$;
rollback;
