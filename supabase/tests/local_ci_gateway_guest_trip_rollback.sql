-- Disposable local CI only. Uses fixture from the concurrent cancellation test.
-- Real database gateway transactions; no external CAPTCHA requests or mail.
begin;
do $qa$
declare
 f private.local_ci_cancel_fixture; l uuid; g uuid:=gen_random_uuid(); t uuid; too_many uuid;
 key uuid:=gen_random_uuid(); other_key uuid:=gen_random_uuid(); p jsonb; r jsonb; replay jsonb;
 guest_id uuid; quote numeric; i integer;
begin
 select * into strict f from private.local_ci_cancel_fixture;
 select listing_id into strict l from public.accommodation_rooms where id=f.room_id;
 p:=jsonb_build_object('p_listing_id',l,'p_room_id',f.room_id,'p_requested_date',f.arrival+4,'p_check_out_date',f.arrival+5,
     'p_adults',2,'p_rooms',1,'p_guest_full_name','Local Guest','p_guest_email','gateway-guest@example.invalid','p_guest_phone','+960 7771234');
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(g,null,'single',p);
 r:=public.booking_gateway_submit(g,null,'single',p);
 replay:=public.booking_gateway_submit(g,null,'single',p);
 execute 'reset role';
 guest_id:=(r->'result'->>'id')::uuid;
 if r->>'state'<>'completed' or r is distinct from replay or guest_id is null then raise exception 'Guest booking or replay failed';end if;
 if (select count(*) from public.booking_enquiries where guest_email='gateway-guest@example.invalid' and listing_id=l and traveler_id is null)<>1 then raise exception 'Guest ownership or duplicate booking incorrect';end if;
 select quoted_total into strict quote from public.booking_enquiries where id=guest_id;
 if quote is null or quote<=0 then raise exception 'Expected a real positive guest room quote';end if;
 insert into public.trips(user_id,name,start_date,end_date,adult_count) values(f.traveler_id,'Local 10-service test',f.arrival+5,f.arrival+15,2) returning id into t;
 for i in 0..9 loop
   insert into public.trip_items(trip_id,listing_id,room_id,item_kind,planned_date,planned_end_date,adult_count,sort_order,draft_subtotal,quote_currency,deposit_percentage)
   values(t,l,f.room_id,'accommodation',f.arrival+5+i,f.arrival+6+i,2,i,case when i=1 then quote+1 else quote end,'USD',0);
 end loop;
 p:=jsonb_build_object('p_trip_id',t);
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(key,f.traveler_id,'trip',p);
 begin
   perform public.booking_gateway_submit(key,f.traveler_id,'trip',p);
   raise exception 'Intentionally invalid second item unexpectedly accepted';
 exception when others then
   if sqlerrm not like '%Published price changed for a selected service%' then raise;end if;
 end;
 execute 'reset role';
 if exists(select 1 from public.booking_enquiries where trip_id=t) or exists(select 1 from public.trip_booking_batches where trip_id=t) then raise exception 'Partial trip committed after failure';end if;
 if exists(select 1 from public.trip_items where trip_id=t and booking_status<>'not_requested') then raise exception 'Partial trip status changed';end if;
 update public.trip_items set draft_subtotal=quote where trip_id=t;
 execute 'set local role service_role';
 if public.booking_gateway_lookup(key,f.traveler_id,'trip',p)->>'state'<>'verified' then raise exception 'Trip retry lost verification';end if;
 r:=public.booking_gateway_submit(key,f.traveler_id,'trip',p);
 replay:=public.booking_gateway_submit(key,f.traveler_id,'trip',p);
 execute 'reset role';
 if r->>'state'<>'completed' or jsonb_array_length(r->'result')<>10 or r is distinct from replay then raise exception 'Ten-service trip submission or replay failed';end if;
 if (select count(*) from public.booking_enquiries where trip_id=t and traveler_id=f.traveler_id)<>10 then raise exception 'Trip ownership/duplication failure';end if;
 insert into public.trips(user_id,name,adult_count) values(f.traveler_id,'Local 11-service test',2) returning id into too_many;
 for i in 0..10 loop
   insert into public.trip_items(trip_id,listing_id,room_id,item_kind,planned_date,planned_end_date,adult_count,sort_order,draft_subtotal,quote_currency,deposit_percentage)
   values(too_many,l,f.room_id,'accommodation',f.arrival+5+i,f.arrival+6+i,2,i,quote,'USD',0);
 end loop;
 p:=jsonb_build_object('p_trip_id',too_many);
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(other_key,f.traveler_id,'trip',p);
 begin
   perform public.booking_gateway_submit(other_key,f.traveler_id,'trip',p);
   raise exception 'Eleven-service trip unexpectedly accepted';
 exception when others then if sqlerrm not like '%Select no more than 10 services%' then raise;end if;
 end;
 execute 'reset role';
 if exists(select 1 from public.booking_enquiries where trip_id=too_many) then raise exception 'Over-limit trip created booking';end if;
end;$qa$;
rollback;
