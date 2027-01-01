begin;
do $qa$
declare b public.businesses; traveler_id uuid; outsider uuid; fin_staff uuid; admin_id uuid; l_id uuid; r_id uuid; t_id uuid; item_id uuid; key_id uuid:=gen_random_uuid(); q1 public.booking_enquiries; pay_id uuid; pay2 uuid; pay3 uuid; d date:=current_date+10; n int; invalid_item uuid; v_payload jsonb; v_gateway jsonb;
begin
 select * into b from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active order by id limit 1;
 -- Temporarily unhide the dedicated fixture only inside this rollback transaction.
 update private.qa_business_visibility set is_hidden=false where business_id=b.id;
 if not found then raise exception 'Dedicated QA quarantine marker missing';end if;
 select owner_id into traveler_id from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active and owner_id<>b.owner_id order by id limit 1;
 select owner_id into outsider from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active and owner_id not in (b.owner_id,traveler_id) order by id limit 1;
 select owner_id into fin_staff from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active and owner_id not in (b.owner_id,traveler_id,outsider) order by id limit 1;
 select user_id into admin_id from public.user_roles where role='admin' limit 1;
 insert into public.user_roles(user_id,role) values(traveler_id,'traveler') on conflict do nothing;
 update public.profiles set phone='0000000' where id=traveler_id;
 insert into public.business_staff(business_id,user_id,role) values(b.id,fin_staff,'finance');
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active,property_type,room_type,maximum_guests,number_of_rooms)
 values(b.id,'QA isolated payment repair','accommodation',b.island,'QA transaction only','Synthetic room for rollback-only payment reference test.',90,'per_room_per_night',8,4,4,'draft',false,'Guesthouse','Double',2,4) returning id into l_id;
 insert into public.accommodation_rooms(listing_id,name,maximum_guests,adult_capacity,bed_configuration,quantity,base_price) values(l_id,'QA Double',2,2,'Double bed',4,90) returning id into r_id;
 insert into public.listing_policies(listing_id,payment_condition,deposit_percentage) values(l_id,'deposit_required',50);
 perform public.operator_set_room_calendar_range(r_id,null,d,d+1,4);
 update public.listings set status='pending_review' where id=l_id;
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',admin_id,'role','authenticated')::text,true);
 perform public.admin_review_listing(l_id,'published','QA no real payment');
 perform set_config('request.jwt.claim.sub',traveler_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',traveler_id,'role','authenticated')::text,true);
 insert into public.trips(user_id,name,start_date,end_date,adult_count,rooms_requested) values(traveler_id,'QA test trip',d,d+2,2,1) returning id into t_id;
 insert into public.trip_items(trip_id,listing_id,item_kind,planned_date,planned_end_date,room_id,adult_count,rooms_requested,draft_subtotal,quote_currency,price_unit,deposit_percentage) values(t_id,l_id,'accommodation',d,d+2,r_id,2,1,180,'USD','per_room_per_night',50) returning id into item_id;
 -- Two services: the first is valid, the second has a stale total. The
 -- entire batch must roll back, while the verified ticket remains reusable.
 insert into public.trip_items(trip_id,listing_id,item_kind,planned_date,planned_end_date,room_id,adult_count,rooms_requested,draft_subtotal,quote_currency,price_unit,deposit_percentage,sort_order)
 values(t_id,l_id,'accommodation',d+1,d+2,r_id,2,1,91,'USD','per_room_per_night',50,100) returning id into invalid_item;
 -- Eleven selected services must be rejected before any inventory changes.
 insert into public.trip_items(trip_id,listing_id,item_kind,planned_date,planned_end_date,room_id,adult_count,rooms_requested,draft_subtotal,quote_currency,price_unit,deposit_percentage,sort_order)
 select t_id,l_id,'accommodation',d+day_offset,d+day_offset+1,r_id,2,1,90,'USD','per_room_per_night',50,100+day_offset from generate_series(2,10) as offsets(day_offset);
 v_payload:=jsonb_build_object('p_trip_id',t_id);
 execute 'reset role';
 execute 'set local role service_role';
 perform public.booking_gateway_authorize(key_id,traveler_id,'trip',v_payload);
 begin
   perform public.booking_gateway_submit(key_id,traveler_id,'trip',v_payload);
   raise exception 'TEST FAILURE: eleven services were accepted';
 exception when others then if sqlerrm not like '%Select no more than 10 services per submission%' then raise;end if;end;
 execute 'reset role';
 if exists(select 1 from public.booking_enquiries where trip_id=t_id) then raise exception 'Oversized trip created bookings';end if;
 execute 'set local role authenticated';
 delete from public.trip_items where trip_id=t_id and sort_order>100;
 execute 'reset role';
 execute 'set local role service_role';
 begin
   perform public.booking_gateway_submit(key_id,traveler_id,'trip',v_payload);
   raise exception 'TEST FAILURE: partial trip was accepted';
 exception when others then if sqlerrm not like '%Published price changed for a selected service%' then raise;end if;end;
 execute 'reset role';
 if exists(select 1 from public.booking_enquiries where trip_id=t_id) then raise exception 'Partial trip created a booking';end if;
 if public.booking_gateway_lookup(key_id,traveler_id,'trip',v_payload)->>'state'<>'verified' then raise exception 'Verified retry ticket lost';end if;
 execute 'set local role authenticated';
 delete from public.trip_items where id=invalid_item;
 execute 'reset role';
 execute 'set local role service_role';
 v_gateway:=public.booking_gateway_submit(key_id,traveler_id,'trip',v_payload);
 execute 'reset role';
 execute 'set local role authenticated';
 select * into q1 from public.booking_enquiries where id=(v_gateway->'result'->0->>'id')::uuid;
 if q1.id is null or q1.quoted_total<>180 or q1.deposit_amount<>90 or q1.payment_status<>'unpaid' then raise exception 'Trip booking did not set correct deposit/total % % %',q1.quoted_total,q1.deposit_amount,q1.payment_status;end if;
 execute 'reset role';
 execute 'set local role service_role';
 v_gateway:=public.booking_gateway_submit(key_id,traveler_id,'trip',v_payload);
 n:=jsonb_array_length(v_gateway->'result');
 execute 'reset role';
 execute 'set local role authenticated';
 if n<>1 or (select count(*) from public.booking_enquiries where trip_id=t_id)<>1 then raise exception 'Trip retry was not idempotent';end if;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 perform public.operator_update_booking(q1.id,'accepted','QA accept payment test');
 perform set_config('request.jwt.claim.sub',traveler_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',traveler_id,'role','authenticated')::text,true);
 insert into public.payment_references(booking_id,trip_id,trip_item_id,listing_id,traveler_id,operator_id,amount,currency,payment_method,payment_date,payment_reference) values(q1.id,t_id,item_id,l_id,traveler_id,b.owner_id,90,'USD','QA test only',current_date,'QA-DEPOSIT') returning id into pay_id;
 if not exists(select 1 from public.booking_enquiries where id=q1.id and payment_status='submitted') then raise exception 'Payment submission status missing';end if;
 begin
  insert into public.payment_references(booking_id,trip_id,trip_item_id,listing_id,traveler_id,operator_id,amount,currency,payment_method,payment_date,payment_reference) values(q1.id,t_id,item_id,l_id,traveler_id,b.owner_id,100,'USD','QA test only',current_date,'QA-EXCESS');
  raise exception 'TEST FAILURE: overpayment reference accepted';
 exception when others then if sqlerrm not like '%exceed the operator booking total%' then raise;end if;end;
 perform set_config('request.jwt.claim.sub',outsider::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',outsider,'role','authenticated')::text,true);
 begin
  perform public.operator_review_payment_reference(pay_id,'confirmed','QA not authorized');
  raise exception 'TEST FAILURE: cross operator confirmed payment';
 exception when others then if sqlerrm not like '%Payment access denied%' then raise;end if;end;
 perform set_config('request.jwt.claim.sub',fin_staff::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',fin_staff,'role','authenticated')::text,true);
 if not exists(select 1 from public.operator_finance_payment_queue(b.id) where payment_id=pay_id) then raise exception 'Finance staff cannot see payment queue';end if;
 perform public.operator_review_payment_reference(pay_id,'rejected','QA staff rejection');
 if not exists(select 1 from public.operator_finance_payment_queue(b.id) where payment_id=pay_id and reference_status='rejected') then raise exception 'Staff rejection not recorded';end if;
 perform public.operator_review_payment_reference(pay_id,'confirmed','QA staff re-review');
 if not exists(select 1 from public.operator_finance_payment_queue(b.id) where payment_id=pay_id and reference_status='confirmed' and booking_payment_status='partially_paid') then raise exception 'Staff approval did not update deposit status';end if;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 if not exists(select 1 from public.booking_enquiries where id=q1.id and payment_status='partially_paid' and balance_due=90) then raise exception 'Deposit balance not updated';end if;
 begin
  perform public.operator_review_payment_reference(pay_id,'rejected','QA prohibited reversal');
  raise exception 'TEST FAILURE: approved reference re-rejected';
 exception when others then if sqlerrm not like '%cannot be reviewed from its current state%' then raise;end if;end;
 perform set_config('request.jwt.claim.sub',traveler_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',traveler_id,'role','authenticated')::text,true);
 insert into public.payment_references(booking_id,trip_id,trip_item_id,listing_id,traveler_id,operator_id,amount,currency,payment_method,payment_date,payment_reference) values(q1.id,t_id,item_id,l_id,traveler_id,b.owner_id,90,'USD','QA test only',current_date,'QA-BALANCE') returning id into pay2;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 perform public.operator_review_payment_reference(pay2,'confirmed','QA simulated balance');
 if not exists(select 1 from public.booking_enquiries where id=q1.id and payment_status='paid' and balance_due=0) then raise exception 'Final payment balance not updated';end if;
 begin
   update public.payment_references set amount=1 where id=pay2;
   raise exception 'TEST FAILURE: operator could change payment amount directly';
 exception when insufficient_privilege then null;end;
 q1:=public.operator_update_booking(q1.id,'confirmed','QA confirm');
 q1:=public.operator_record_service_payment(q1.id,true,'QA record only');
 if q1.operator_payment_confirmed_at is null then raise exception 'Service payment recording failed';end if;
 q1:=public.operator_record_service_payment(q1.id,false,'QA undo');
 if q1.operator_payment_confirmed_at is not null then raise exception 'Service payment reversal failed';end if;
 execute 'reset role';
end;$qa$;
rollback;