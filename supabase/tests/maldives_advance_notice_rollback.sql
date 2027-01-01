-- Isolated local/staging only. Exercise all three real booking branches with
-- fixed transaction time, UTC session and a threshold that the old code accepts.
begin;
set local timezone='UTC';
do $qa$
declare
 b public.businesses; admin_id uuid; l_id uuid; r_id uuid; t_id uuid; a_id uuid;
 d date:=private.maldives_today()+3;
 h integer:=floor(extract(epoch from ((d::timestamp at time zone 'Indian/Maldives')-now()))/3600)::integer;
 k integer; cutoff integer; q public.booking_enquiries; expected text;
begin
 select * into b from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active order by id limit 1;
 select user_id into admin_id from public.user_roles where role='admin' limit 1;
 if b.id is null or admin_id is null then raise exception 'Dedicated local QA business/admin required';end if;
 update private.qa_business_visibility set is_hidden=false where business_id=b.id;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active,property_type,room_type,maximum_guests,number_of_rooms)
 values(b.id,'QA advance notice accommodation','accommodation',b.island,'QA transaction only','Synthetic room for advance notice boundary testing.',90,'per_room_per_night',8,4,4,'draft',false,'Guesthouse','Double',2,4) returning id into l_id;
 insert into public.accommodation_rooms(listing_id,name,maximum_guests,adult_capacity,child_capacity,bed_configuration,quantity,base_price)
 values(l_id,'QA Double',2,2,0,'Double bed',4,90) returning id into r_id;
 perform public.operator_set_room_calendar_range(r_id,null,d,d+1,4,null,null,null,h);
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active)
 values(b.id,'QA advance notice transfer','transfer',b.island,'QA transaction only','Synthetic transfer for advance notice boundary testing.',10,'per_person',10,10,10,'draft',false) returning id into t_id;
 update public.listings set status='pending_review' where id in(l_id,t_id);
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',admin_id,'role','authenticated')::text,true);
 perform public.admin_review_listing(l_id,'published','QA rollback only');
 perform public.admin_review_listing(t_id,'published','QA rollback only');
 execute 'reset role';
 -- Legacy accommodation without a room selection and scheduled non-room service.
 insert into public.availability(listing_id,available_date,max_capacity,sellable_capacity,remaining_spaces,min_advance_hours)
 values(l_id,d,4,4,4,h);
 insert into public.availability(listing_id,available_date,start_time,end_time,max_capacity,sellable_capacity,remaining_spaces,min_advance_hours)
 values(t_id,d,'08:00','09:00',10,10,10,h) returning id into a_id;
 -- The original code treats UTC midnight as the requested midnight: at h+1
 -- all three bookings would be accepted. The corrected code must reject them.
 for cutoff in h..h+1 loop
   update public.room_availability set min_advance_hours=cutoff where room_id=r_id and available_date=d;
   update public.availability set min_advance_hours=cutoff where listing_id in(l_id,t_id) and available_date=d;
   for k in 1..3 loop
     expected:=case k when 1 then 'requires at least' when 2 then 'requires more advance notice' else 'requires more advance notice' end;
     begin
       q:=public.create_booking_request(p_listing_id=>case when k=3 then t_id else l_id end,
         p_room_id=>case when k=1 then r_id end,
         p_availability_id=>case when k=3 then a_id end,
         p_requested_date=>d,p_check_out_date=>case when k<>3 then d+1 end,
         p_guest_full_name=>'Local QA Guest',p_guest_email=>'notice@example.invalid',p_guest_phone=>'+960 7771234');
       if cutoff>h then raise exception 'BUG: notice threshold accepted for branch %',k;end if;
       if q.id is null then raise exception 'Expected booking at allowed threshold';end if;
     exception when others then
       if cutoff=h or position(expected in sqlerrm)=0 then raise;end if;
     end;
   end loop;
 end loop;
end;$qa$;
rollback;
