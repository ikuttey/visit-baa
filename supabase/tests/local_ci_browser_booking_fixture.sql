-- Disposable local CI only; users are created through the LOCAL Auth Admin API.
begin;
do $qa$
declare b public.businesses; admin_id uuid; l_id uuid; r_id uuid; d date:=(now() at time zone 'Indian/Maldives')::date+14;
begin
 select b0.* into strict b from public.businesses b0 join auth.users u on u.id=b0.owner_id where u.email='qa-browser-owner@example.invalid';
 select user_id into strict admin_id from public.user_roles where role='admin' limit 1;
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',admin_id,'role','authenticated')::text,true);
 perform public.admin_review_business(b.id,'verified','Disposable browser fixture');
 update private.qa_business_visibility set is_hidden=false where business_id=b.id;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active,property_type,room_type,maximum_guests,number_of_rooms)
 values(b.id,'QA browser lifecycle room','accommodation',b.island,'Browser test only','Synthetic local test room only.',90,'per_room_per_night',8,4,4,'draft',false,'Guesthouse','Double',2,4) returning id into l_id;
 insert into public.accommodation_rooms(listing_id,name,maximum_guests,adult_capacity,child_capacity,bed_configuration,quantity,base_price)
 values(l_id,'QA Double',2,2,0,'Double bed',4,90) returning id into r_id;
 perform public.operator_set_room_calendar_range(r_id,null,d,d+30,4);
 update public.listings set status='pending_review' where id=l_id;
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',admin_id,'role','authenticated')::text,true);
 perform public.admin_review_listing(l_id,'published','Local browser only');
 execute 'reset role';
end;$qa$;
commit;
