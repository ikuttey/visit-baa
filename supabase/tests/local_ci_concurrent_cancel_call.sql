-- Two separate transactions execute the identical cancellation concurrently.
begin;
select set_config('request.jwt.claim.sub',traveler_id::text,true),
       set_config('request.jwt.claims',json_build_object('sub',traveler_id,'role','authenticated')::text,true),
       set_config('app.qa_cancel_id',booking_id::text,true)
from private.local_ci_cancel_fixture;
set local role authenticated;
do $$declare q public.booking_enquiries; begin
 q:=public.traveler_cancel_booking(current_setting('app.qa_cancel_id')::uuid);
 if q.status<>'cancelled' or q.inventory_committed then raise exception 'Concurrent cancellation status incorrect';end if;
end $$;
-- Deliberately retain the booking row lock so the second session overlaps.
select pg_sleep(5);
commit;
