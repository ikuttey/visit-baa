begin;
do $qa$
declare b public.businesses;l_id uuid;r_id uuid;e public.external_accommodation_bookings;d date:=current_date+1;v public.room_availability;
begin
 select * into b from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active order by id limit 1;
 if b.id is null then raise exception 'QA operator required';end if;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active,property_type,room_type,maximum_guests,number_of_rooms)
 values(b.id,'QA isolated room transaction','accommodation',b.island,'QA transaction only','Synthetic room for rollback-only room inventory safety test.',90,'per_room_per_night',8,4,4,'draft',false,'Guesthouse','Double',2,4) returning id into l_id;
 insert into public.accommodation_rooms(listing_id,name,maximum_guests,adult_capacity,bed_configuration,quantity,base_price) values(l_id,'QA Double',2,2,'Double bed',4,90) returning id into r_id;
 perform public.operator_set_room_calendar_range(r_id,null,d,d,4);
 e:=public.create_external_accommodation_booking(r_id,'direct',d,d+1,2,'QA only','QA guest',null);
 select * into v from public.room_availability where room_id=r_id and available_date=d;
 if v.available_quantity<>2 or v.external_booked_quantity<>2 then raise exception 'External room inventory incorrect';end if;
 begin
   perform public.operator_set_room_calendar_range(r_id,null,d,d,1);
   raise exception 'TEST FAILURE: room capacity reduced below occupied';
 exception when others then if sqlerrm not like '%Rooms for sale cannot be lower%' then raise;end if;end;
 perform public.operator_set_room_calendar_range(r_id,null,d,d,4,p_is_blocked=>true);
 select * into v from public.room_availability where room_id=r_id and available_date=d;
 if not v.is_blocked or v.available_quantity<>0 or v.external_booked_quantity<>2 then raise exception 'Room closure incorrect';end if;
 perform public.operator_set_room_calendar_range(r_id,null,d,d,4,p_is_blocked=>false);
 select * into v from public.room_availability where room_id=r_id and available_date=d;
 if v.available_quantity<>2 then raise exception 'Room reopen incorrect';end if;
 perform public.cancel_external_accommodation_booking(e.id);
 select * into v from public.room_availability where room_id=r_id and available_date=d;
 if v.available_quantity<>4 or v.external_booked_quantity<>0 then raise exception 'Room cancellation did not restore stock';end if;
end;
$qa$;
rollback;