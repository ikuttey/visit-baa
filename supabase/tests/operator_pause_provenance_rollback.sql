-- Disposable local database only; all changes rolled back.
begin;
do $qa$
declare b public.businesses; a uuid; l uuid; room uuid; denied boolean;
begin
 select * into b from public.businesses where business_name like 'Visit Baa QA Local CI %' and status='verified' and is_active limit 1;
 select user_id into a from public.user_roles where role='admin' limit 1;
 if b.id is null or a is null then raise exception 'Missing local fixtures'; end if;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active,property_type,room_type,maximum_guests,number_of_rooms)
 values(b.id,'QA pause','accommodation',b.island,'QA transaction only','Synthetic accommodation room for rollback-only pause provenance and linked content regression testing.',90,'per_room_per_night',8,4,4,'draft',false,'Guesthouse','Double',2,4) returning id into l;
 insert into public.accommodation_rooms(listing_id,name,maximum_guests,adult_capacity,child_capacity,bed_configuration,quantity,base_price)
 values(l,'QA Double',2,2,0,'Double bed',4,90) returning id into room;
 update public.listings set status='pending_review' where id=l;
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',a,'role','authenticated')::text,true);
 perform public.admin_review_listing(l,'published','QA only');
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 update public.listings set status='paused' where id=l;
 if not exists(select 1 from public.listings where id=l and status='paused' and not is_active and operator_paused_by=b.owner_id) then raise exception 'Operator pause provenance failed'; end if;
 update public.listings set status='published' where id=l;
 if not exists(select 1 from public.listings where id=l and status='published' and is_active and operator_paused_by is null) then raise exception 'Operator resume failed'; end if;
 -- Regression: a linked room edit must invalidate a voluntary pause.
 update public.listings set status='paused' where id=l;
 update public.accommodation_rooms set name='Changed while paused' where id=room;
 denied:=false;
 begin
   update public.listings set status='published' where id=l;
 exception when others then
   if position('status transition' in sqlerrm)=0 then raise; end if;
   denied:=true;
 end;
 if not denied then raise exception 'BUG: room edit allowed resume'; end if;
 if exists(select 1 from public.listings where id=l and operator_paused_by is not null) then raise exception 'BUG: room edit retained provenance'; end if;
 -- Restore approved state for the independent administrator suspension test.
 update public.listings set status='pending_review' where id=l;
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',a,'role','authenticated')::text,true);
 perform public.admin_review_listing(l,'published','QA reapproval');
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',a,'role','authenticated')::text,true);
 -- Administrator can suspend a listing already voluntarily paused.
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 update public.listings set status='paused' where id=l;
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',a,'role','authenticated')::text,true);
 perform public.admin_review_listing(l,'paused','QA administrator suspension');
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 denied:=false;
 begin
 update public.listings set status='published',operator_paused_by=b.owner_id where id=l;
 exception when others then
 if position('status transition' in sqlerrm)=0 then raise; end if;
 denied:=true;
 end;
 if not denied then raise exception 'Administrator pause bypassed'; end if;
 raise notice 'PASS: own pause/resume and administrator pause spoof rejection';
end $qa$;
rollback;
