do $$declare f private.local_ci_cancel_fixture;begin
 select * into strict f from private.local_ci_cancel_fixture;
 if (select count(*) from public.room_availability where room_id=f.room_id and available_date in(f.arrival,f.arrival+1) and available_quantity=3 and held_quantity=0 and booked_quantity=0 and external_booked_quantity=1)<>2 then raise exception 'Concurrent cancellation changed inventory incorrectly';end if;
 if (select count(*) from public.inventory_ledger where enquiry_id=f.booking_id and movement_type in ('hold_released','booking_cancelled'))<>1 then raise exception 'Concurrent cancellation released twice or not at all';end if;
 if exists(select 1 from public.booking_inventory_holds where enquiry_id=f.booking_id and status='active') then raise exception 'Concurrent cancellation left active hold';end if;
end $$;
