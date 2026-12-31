-- Reuse the V2 inventory ledger/recalculation paths. Neither manual counter
-- increments nor a second release of a converted hold are safe.
create or replace function public.traveler_cancel_booking(p_enquiry_id uuid)
returns public.booking_enquiries
language plpgsql security definer set search_path='' as $$
declare
  v_enquiry public.booking_enquiries;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into v_enquiry from public.booking_enquiries where id=p_enquiry_id for update;
  if v_enquiry.id is null or v_enquiry.traveler_id is distinct from auth.uid() then raise exception 'Booking access denied'; end if;
  -- A retried cancellation does not restore the same inventory again.
  if v_enquiry.status='cancelled' then return v_enquiry; end if;
  if v_enquiry.status not in ('new','accepted','changes_requested','confirmed') then raise exception 'This booking can no longer be cancelled online'; end if;

  if v_enquiry.inventory_committed then
    perform private.release_confirmed_booking_inventory(p_enquiry_id,'Traveler cancelled confirmed booking');
  else
    -- Internally locks the hold and returns without changes if absent,
    -- already expired/released/converted. New bookings therefore restore zero.
    perform private.release_booking_hold(p_enquiry_id,'released','Traveler cancelled booking request');
  end if;

  perform set_config('app.booking_rpc','true',true);
  update public.booking_enquiries
  set status='cancelled',inventory_committed=false,
      hold_expires_at=null
  where id=p_enquiry_id returning * into v_enquiry;
  return v_enquiry;
end;
$$;
revoke all on function public.traveler_cancel_booking(uuid) from public,anon;
grant execute on function public.traveler_cancel_booking(uuid) to authenticated;
