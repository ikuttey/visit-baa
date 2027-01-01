-- Local/staging ONLY. Requires one verified Visit Baa QA fixture and staging admin.
-- All synthetic contacts, bookings and inventory are rolled back; no mail/payments.
begin;
do $qa$
declare
 b public.businesses; admin_id uuid; l_id uuid; r_id uuid;
 traveler uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
 d date:=(now() at time zone 'Indian/Maldives')::date+7;
 q public.booking_enquiries; initial_status public.enquiry_status; ledger_count integer; v_key uuid; v_payload jsonb; v_gateway jsonb;
begin
 select * into b from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active order by id limit 1;
 if b.id is null then raise exception 'Dedicated staging QA operator required';end if;
 select user_id into admin_id from public.user_roles where role='admin' limit 1;
 if admin_id is null then raise exception 'Dedicated staging admin required';end if;
 update private.qa_business_visibility set is_hidden=false where business_id=b.id;
 if not found then raise exception 'QA quarantine marker missing';end if;
 insert into auth.users(id,email,raw_user_meta_data) values
 (traveler,traveler::text||'@example.invalid','{"account_type":"traveler","full_name":"QA Traveler","phone":"+960 7771234"}'),
 (outsider,outsider::text||'@example.invalid','{"account_type":"traveler","full_name":"QA Outsider","phone":"+960 7771235"}');
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active,property_type,room_type,maximum_guests,number_of_rooms)
 values(b.id,'QA traveler cancellation','accommodation',b.island,'QA transaction only','Synthetic room for rollback-only cancellation.',90,'per_room_per_night',8,4,4,'draft',false,'Guesthouse','Double',2,4) returning id into l_id;
 insert into public.accommodation_rooms(listing_id,name,maximum_guests,adult_capacity,child_capacity,bed_configuration,quantity,base_price)
 values(l_id,'QA Double',2,2,0,'Double bed',4,90) returning id into r_id;
 perform public.operator_set_room_calendar_range(r_id,null,d,d+1,4);
 perform public.create_external_accommodation_booking(r_id,'direct',d,d+2,1,'QA cancellation external','QA guest',null);
 update public.listings set status='pending_review' where id=l_id;
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',admin_id,'role','authenticated')::text,true);
 perform public.admin_review_listing(l_id,'published','QA rollback only');
 execute 'reset role';
 foreach initial_status in array array['new','accepted','confirmed']::public.enquiry_status[] loop
   perform set_config('request.jwt.claim.sub',traveler::text,true);
   perform set_config('request.jwt.claims',json_build_object('sub',traveler,'role','authenticated')::text,true);
   v_key:=gen_random_uuid();
   v_payload:=jsonb_build_object('p_listing_id',l_id,'p_room_id',r_id,'p_requested_date',d,'p_check_out_date',d+2,'p_adults',2,'p_rooms',1,'p_guest_full_name','QA Traveler','p_guest_email',traveler::text||'@example.invalid','p_guest_phone','+960 7771234');
   execute 'set local role service_role';
   perform public.booking_gateway_authorize(v_key,traveler,'single',v_payload);
   v_gateway:=public.booking_gateway_submit(v_key,traveler,'single',v_payload);
   execute 'reset role';
   execute 'set local role authenticated';
   select * into q from public.booking_enquiries where id=(v_gateway->'result'->>'id')::uuid;
   if q.traveler_id is distinct from traveler then raise exception 'Booking must belong to test traveler';end if;
   execute 'reset role';
   if (select count(*) from public.room_availability where room_id=r_id and available_date in(d,d+1) and available_quantity=3 and held_quantity=0 and booked_quantity=0 and external_booked_quantity=1)<>2 then raise exception 'New request incorrectly changed inventory';end if;
   execute 'set local role authenticated';
   if initial_status<>'new' then
     perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
     perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
     q:=public.operator_update_booking(q.id,'accepted','QA accept');
     execute 'reset role';
     if (select count(*) from public.room_availability where room_id=r_id and available_date in(d,d+1) and available_quantity=2 and held_quantity=1 and booked_quantity=0 and external_booked_quantity=1)<>2 then raise exception 'Acceptance did not hold exactly one room';end if;
     execute 'set local role authenticated';
     if initial_status='confirmed' then q:=public.operator_update_booking(q.id,'confirmed','QA confirm');end if;
   end if;
   execute 'reset role';
   if (select count(*) from public.room_availability where room_id=r_id and available_date in(d,d+1) and external_booked_quantity=1 and available_quantity=case when initial_status='new' then 3 else 2 end and held_quantity=case when initial_status='accepted' then 1 else 0 end and booked_quantity=case when initial_status='confirmed' then 1 else 0 end)<>2 then raise exception 'Incorrect initial room counts: %',initial_status;end if;
   perform set_config('request.jwt.claim.sub',outsider::text,true);
   perform set_config('request.jwt.claims',json_build_object('sub',outsider,'role','authenticated')::text,true);
   execute 'set local role authenticated';
   begin
     perform public.traveler_cancel_booking(q.id);
     raise exception 'Cross-account cancellation unexpectedly succeeded';
   exception when others then if sqlerrm not like '%Booking access denied%' then raise;end if;end;
   perform set_config('request.jwt.claim.sub',traveler::text,true);
   perform set_config('request.jwt.claims',json_build_object('sub',traveler,'role','authenticated')::text,true);
   q:=public.traveler_cancel_booking(q.id);
   if q.status<>'cancelled' or q.inventory_committed then raise exception 'Cancellation status incorrect';end if;
   execute 'reset role';
   if (select count(*) from public.room_availability where room_id=r_id and available_date in(d,d+1) and available_quantity=3 and held_quantity=0 and booked_quantity=0 and external_booked_quantity=1)<>2 then raise exception 'Cancellation did not restore exactly one room on each night: %',initial_status;end if;
   if exists(select 1 from public.booking_inventory_holds where enquiry_id=q.id and status='active') then raise exception 'Cancellation left active hold';end if;
   select count(*) into ledger_count from public.inventory_ledger where enquiry_id=q.id and movement_type in ('hold_released','booking_cancelled');
   if ledger_count<>(case when initial_status='new' then 0 else 1 end) then raise exception 'Unexpected release ledger count % for %',ledger_count,initial_status;end if;
   execute 'set local role authenticated';
   q:=public.traveler_cancel_booking(q.id);
   execute 'reset role';
   if (select count(*) from public.inventory_ledger where enquiry_id=q.id and movement_type in ('hold_released','booking_cancelled'))<>ledger_count then raise exception 'Repeated cancellation released inventory twice';end if;
   if (select count(*) from public.room_availability where room_id=r_id and available_date in(d,d+1) and available_quantity=3 and held_quantity=0 and booked_quantity=0 and external_booked_quantity=1)<>2 then raise exception 'Repeated cancellation changed counts';end if;
 end loop;
end;$qa$;
rollback;
