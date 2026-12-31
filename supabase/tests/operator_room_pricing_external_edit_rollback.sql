-- Guest bookings exercise the protected server gateway using staged service-role authorization.
begin;
do $qa$
declare b public.businesses; other_owner uuid; admin_id uuid; l_id uuid; r_id uuid; plan_id uuid; d date:=current_date+7; q1 public.booking_enquiries; q2 public.booking_enquiries; q3 public.booking_enquiries; v_key uuid; v_payload jsonb; v_gateway jsonb; v public.room_availability; e public.external_accommodation_bookings;
begin
 select * into b from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active order by id limit 1;
 -- Temporarily unhide the dedicated fixture only inside this rollback transaction.
 update private.qa_business_visibility set is_hidden=false where business_id=b.id;
 if not found then raise exception 'Dedicated QA quarantine marker missing';end if;
 select owner_id into other_owner from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active and owner_id<>b.owner_id limit 1;
 select user_id into admin_id from public.user_roles where role='admin' limit 1;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active,property_type,room_type,maximum_guests,number_of_rooms)
 values(b.id,'QA isolated accommodation fix test','accommodation',b.island,'QA transaction only','Synthetic room for rollback-only booking lifecycle.',90,'per_room_per_night',8,4,4,'draft',false,'Guesthouse','Double',2,4) returning id into l_id;
 insert into public.accommodation_rooms(listing_id,name,maximum_guests,adult_capacity,child_capacity,bed_configuration,quantity,base_price) values(l_id,'QA Double',2,2,0,'Double bed',4,90) returning id into r_id;
 insert into public.room_rate_plans(room_id,name,nightly_price,pricing_mode) values(r_id,'QA Breakfast',130,'fixed') returning id into plan_id;
 perform public.operator_set_room_calendar_range(r_id,null,d,d+2,4,p_price_override=>100);
 perform public.operator_set_room_calendar_range(r_id,plan_id,d,d,null,p_price_override=>150);
 e:=public.create_external_accommodation_booking(r_id,'direct',d,d+2,1,'QA room external','QA guest',null);
 update public.listings set status='pending_review' where id=l_id;
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',admin_id,'role','authenticated')::text,true);
 perform public.admin_review_listing(l_id,'published','QA only rollback');
 execute 'reset role';
 perform set_config('request.jwt.claim.sub','',true);
 perform set_config('request.jwt.claims','{"role":"anon"}',true);
 v_key:=gen_random_uuid(); v_payload:=jsonb_build_object('p_listing_id',l_id, 'p_room_id',r_id, 'p_requested_date',d, 'p_check_out_date',d+2, 'p_adults',4, 'p_rooms',2, 'p_guest_full_name','QA Room Traveler One', 'p_guest_email','qa-room@example.invalid', 'p_guest_phone','0000000');
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(v_key,null,'single',v_payload);
 v_gateway:=public.booking_gateway_submit(v_key,null,'single',v_payload);
 execute 'reset role';
 select * into q1 from public.booking_enquiries where id=(v_gateway->'result'->>'id')::uuid;
 if q1.id is null or q1.traveler_id is not null then raise exception 'Protected guest booking failed';end if;
 v_key:=gen_random_uuid(); v_payload:=jsonb_build_object('p_listing_id',l_id, 'p_room_id',r_id, 'p_requested_date',d, 'p_check_out_date',d+2, 'p_adults',3, 'p_rooms',2, 'p_guest_full_name','QA Room Traveler Two', 'p_guest_email','qa-room-two@example.invalid', 'p_guest_phone','0000000');
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(v_key,null,'single',v_payload);
 v_gateway:=public.booking_gateway_submit(v_key,null,'single',v_payload);
 execute 'reset role';
 select * into q2 from public.booking_enquiries where id=(v_gateway->'result'->>'id')::uuid;
 if q2.id is null or q2.traveler_id is not null then raise exception 'Protected guest booking failed';end if;
 v_key:=gen_random_uuid(); v_payload:=jsonb_build_object('p_listing_id',l_id, 'p_room_id',r_id, 'p_rate_plan_id',plan_id, 'p_requested_date',d, 'p_check_out_date',d+2, 'p_adults',2, 'p_rooms',1, 'p_guest_full_name','QA Named Rate', 'p_guest_email','qa-plan@example.invalid', 'p_guest_phone','0000000');
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(v_key,null,'single',v_payload);
 v_gateway:=public.booking_gateway_submit(v_key,null,'single',v_payload);
 execute 'reset role';
 select * into q3 from public.booking_enquiries where id=(v_gateway->'result'->>'id')::uuid;
 if q3.id is null or q3.traveler_id is not null then raise exception 'Protected guest booking failed';end if;
 if q1.status<>'new' or q1.quoted_subtotal<>400 then raise exception 'Room rate override incorrect subtotal %',q1.quoted_subtotal;end if;
 if q3.quoted_subtotal<>280 then raise exception 'Named plan override incorrect subtotal %',q3.quoted_subtotal;end if;
 execute 'reset role';
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 q1:=public.operator_update_booking(q1.id,'accepted','QA accepting');
 if (select count(*) from public.room_availability where room_id=r_id and available_date in (d,d+1) and held_quantity=2 and available_quantity=1 and external_booked_quantity=1)<>2 then raise exception 'Incorrect inventory held across full stay';end if;
 begin
  perform public.operator_update_booking(q2.id,'accepted','QA excess');
  raise exception 'TEST FAILURE: room hold oversold capacity';
 exception when others then if sqlerrm not like '%Room inventory changed%' then raise;end if;end;
 q1:=public.operator_update_booking(q1.id,'confirmed','QA confirmed');
 if (select count(*) from public.room_availability where room_id=r_id and available_date in (d,d+1) and booked_quantity=2 and held_quantity=0 and available_quantity=1)<>2 then raise exception 'Incorrect confirmed inventory across full stay';end if;
 q1:=public.operator_update_booking(q1.id,'cancelled','QA cancel');
 if (select count(*) from public.room_availability where room_id=r_id and available_date in (d,d+1) and booked_quantity=0 and available_quantity=3)<>2 then raise exception 'Incorrect room cancellation inventory';end if;
 perform set_config('request.jwt.claim.sub',other_owner::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',other_owner,'role','authenticated')::text,true);
 begin
  perform public.operator_update_external_accommodation_booking(e.id,r_id,'agoda',d+1,d+3,2,'QA amended','QA changed',null);
  raise exception 'TEST FAILURE: other operator changed external booking';
 exception when others then if sqlerrm not like '%External booking access denied%' then raise;end if;end;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 perform public.operator_update_external_accommodation_booking(e.id,r_id,'agoda',d+1,d+3,2,'QA amended','QA changed',null);
 if (select count(*) from public.room_availability where room_id=r_id and available_date in (d+1,d+2) and external_booked_quantity=2 and available_quantity=2)<>2 then raise exception 'External booking amendment did not update both nights';end if;
 select * into v from public.room_availability where room_id=r_id and available_date=d;
 if v.external_booked_quantity<>0 or v.available_quantity<>4 then raise exception 'External edit did not restore old nights';end if;
 begin
   perform public.operator_update_external_accommodation_booking(e.id,r_id,'agoda',d+1,d+3,5,'QA too many','QA changed',null);
   raise exception 'TEST FAILURE: external overbooking edit succeeded';
 exception when others then if sqlerrm not like '%exceed this room type quantity%' then raise;end if;end;
 perform public.cancel_external_accommodation_booking(e.id);
 if (select count(*) from public.room_availability where room_id=r_id and available_date in (d,d+1,d+2) and external_booked_quantity=0 and available_quantity=4)<>3 then raise exception 'External cancellation did not restore all nights';end if;
 execute 'reset role';
 if not exists(select 1 from public.inventory_ledger where external_booking_id=e.id and movement_type='external_booking_updated') then raise exception 'External booking update audit event missing';end if;
end;$qa$;
rollback;