-- Guest bookings exercise the protected server gateway using staged service-role authorization.
begin;
do $qa$
declare b public.businesses; admin_id uuid; l_id uuid; r_id uuid; flex_id uuid; other_id uuid; d date:=current_date+15; q1 public.booking_enquiries; q2 public.booking_enquiries; q3 public.booking_enquiries; v_key uuid; v_payload jsonb; v_gateway jsonb;
begin
 select * into b from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active order by id limit 1;
 -- Temporarily unhide the dedicated fixture only inside this rollback transaction.
 update private.qa_business_visibility set is_hidden=false where business_id=b.id;
 if not found then raise exception 'Dedicated QA quarantine marker missing';end if;
 select user_id into admin_id from public.user_roles where role='admin' limit 1;
 if b.id is null or admin_id is null then raise exception 'QA business or admin unavailable';end if;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active,property_type,room_type,maximum_guests,number_of_rooms)
 values(b.id,'QA rollback promotion eligibility','accommodation',b.island,'QA transaction only','Synthetic accommodation booking promotion eligibility and component calculation test for a rollback-only transaction.',90,'per_room_per_night',8,4,4,'draft',false,'Guesthouse','Double',2,4) returning id into l_id;
 insert into public.accommodation_rooms(listing_id,name,maximum_guests,adult_capacity,child_capacity,bed_configuration,quantity,base_price) values(l_id,'QA Double',2,2,0,'Double bed',4,90) returning id into r_id;
 insert into public.room_rate_plans(room_id,name,nightly_price,pricing_mode) values(r_id,'QA Flexible',90,'fixed') returning id into flex_id;
 insert into public.room_rate_plans(room_id,name,nightly_price,pricing_mode) values(r_id,'QA Other',90,'fixed') returning id into other_id;
 insert into public.listing_price_components(listing_id,name,component_type,charge_status,amount,currency,price_unit) values(l_id,'QA Required fee','custom','required',10,'USD','per_booking');
 insert into public.promotions(listing_id,name,discount_type,discount_value,valid_from,valid_until,minimum_nights,is_active,promotion_kind,minimum_lead_days,applies_to_rate_plan_id,booking_from,booking_until,stacking_mode)
 values(l_id,'QA Early Bird 10%','percent',10,current_date,current_date+90,2,true,'early_bird',30,flex_id,current_date-1,current_date+5,'best_only');
 perform public.operator_set_room_calendar_range(r_id,null,d,d+2,4);
 perform public.operator_set_room_calendar_range(r_id,null,d+20,d+22,4);
 update public.listings set status='pending_review' where id=l_id;
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',admin_id,'role','authenticated')::text,true);
 perform public.admin_review_listing(l_id,'published','QA only rollback');
 execute 'reset role';
 perform set_config('request.jwt.claim.sub','',true);
 perform set_config('request.jwt.claims','{"role":"anon"}',true);
 v_key:=gen_random_uuid(); v_payload:=jsonb_build_object('p_listing_id',l_id, 'p_room_id',r_id, 'p_rate_plan_id',flex_id, 'p_requested_date',d, 'p_check_out_date',d+2, 'p_adults',2, 'p_rooms',1, 'p_guest_full_name','QA Early Traveler', 'p_guest_email','qa-early@example.invalid', 'p_guest_phone','0000000');
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(v_key,null,'single',v_payload);
 v_gateway:=public.booking_gateway_submit(v_key,null,'single',v_payload);
 execute 'reset role';
 select * into q1 from public.booking_enquiries where id=(v_gateway->'result'->>'id')::uuid;
 if q1.id is null or q1.traveler_id is not null then raise exception 'Protected guest booking failed';end if;
 v_key:=gen_random_uuid(); v_payload:=jsonb_build_object('p_listing_id',l_id, 'p_room_id',r_id, 'p_rate_plan_id',other_id, 'p_requested_date',d+20, 'p_check_out_date',d+22, 'p_adults',2, 'p_rooms',1, 'p_guest_full_name','QA Wrong Rate Traveler', 'p_guest_email','qa-wrong-rate@example.invalid', 'p_guest_phone','0000000');
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(v_key,null,'single',v_payload);
 v_gateway:=public.booking_gateway_submit(v_key,null,'single',v_payload);
 execute 'reset role';
 select * into q2 from public.booking_enquiries where id=(v_gateway->'result'->>'id')::uuid;
 if q2.id is null or q2.traveler_id is not null then raise exception 'Protected guest booking failed';end if;
 v_key:=gen_random_uuid(); v_payload:=jsonb_build_object('p_listing_id',l_id, 'p_room_id',r_id, 'p_rate_plan_id',flex_id, 'p_requested_date',d+20, 'p_check_out_date',d+22, 'p_adults',2, 'p_rooms',1, 'p_guest_full_name','QA Eligible Traveler', 'p_guest_email','qa-eligible@example.invalid', 'p_guest_phone','0000000');
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(v_key,null,'single',v_payload);
 v_gateway:=public.booking_gateway_submit(v_key,null,'single',v_payload);
 execute 'reset role';
 select * into q3 from public.booking_enquiries where id=(v_gateway->'result'->>'id')::uuid;
 if q3.id is null or q3.traveler_id is not null then raise exception 'Protected guest booking failed';end if;
 if q1.quoted_subtotal is distinct from 190::numeric or q1.discount_amount is distinct from 0::numeric or q1.quoted_total is distinct from 190::numeric then raise exception 'Too early quote: subtotal %, discount %, total %',q1.quoted_subtotal,q1.discount_amount,q1.quoted_total;end if;
 if q2.quoted_subtotal is distinct from 190::numeric or q2.discount_amount is distinct from 0::numeric or q2.quoted_total is distinct from 190::numeric then raise exception 'Wrong rate quote: subtotal %, discount %, total %',q2.quoted_subtotal,q2.discount_amount,q2.quoted_total;end if;
 if q3.quoted_subtotal is distinct from 190::numeric or q3.discount_amount is distinct from 19::numeric or q3.quoted_total is distinct from 171::numeric then raise exception 'Eligible quote: subtotal %, discount %, total %',q3.quoted_subtotal,q3.discount_amount,q3.quoted_total;end if;
 execute 'reset role';
end;$qa$;
rollback;
