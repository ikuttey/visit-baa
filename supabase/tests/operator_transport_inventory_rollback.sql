begin;
do $qa$
declare
 b public.businesses; other_owner uuid; l_id uuid; r_id uuid; a_id uuid; req uuid:=gen_random_uuid(); d date:=current_date+1;
 v public.availability;
begin
 select * into b from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active order by id limit 1;
 select owner_id into other_owner from public.businesses where business_name like 'Visit Baa QA%' and status='verified' and is_active and owner_id<>b.owner_id limit 1;
 if b.id is null or other_owner is null then raise exception 'Two QA operators required'; end if;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 insert into public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active)
 values(b.id,'QA isolated transfer transaction','transfer',b.island,'QA transaction only','Synthetic departure for a rollback-only inventory safety test.',10,'per_person',10,10,10,'draft',false) returning id into l_id;
 insert into public.listing_schedule_rules(listing_id,day_of_week,start_time,end_time,capacity,valid_from,valid_until,is_active) values(l_id,extract(dow from d)::smallint,'08:00','09:00',10,d,d,true) returning id into r_id;
 perform public.operator_generate_listing_schedule(l_id,d,d);
 select id into a_id from public.availability where schedule_rule_id=r_id and available_date=d;
 if a_id is null then raise exception 'No departure generated'; end if;
 perform public.operator_create_external_transport_booking(a_id,req,'direct','QA passenger',6,'QA-only');
 perform public.operator_create_external_transport_booking(a_id,req,'direct','QA passenger',6,'QA-only');
 select * into v from public.availability where id=a_id;
 if v.remaining_spaces<>4 or v.external_booked_spaces<>6 then raise exception 'Incorrect inventory or duplicate count'; end if;
 begin
   perform public.operator_create_external_transport_booking(a_id,gen_random_uuid(),'walk_in','QA excess',5,null);
   raise exception 'TEST FAILURE: overbooking accepted';
 exception when others then if sqlerrm not like '%Not enough remaining seats%' then raise; end if; end;
 begin
   perform public.operator_upsert_schedule_exception(l_id,d,'08:00',false,null,null,5,null);
   raise exception 'TEST FAILURE: capacity reduced below occupied';
 exception when others then if sqlerrm not like '%Departure capacity cannot be lower%' then raise; end if; end;
 begin
   perform public.operator_upsert_schedule_exception(l_id,d,'08:00',false,'08:30','09:30',10,null);
   raise exception 'TEST FAILURE: booked departure moved';
 exception when others then if sqlerrm not like '%Departure times cannot change%' then raise; end if; end;
 perform public.operator_upsert_schedule_exception(l_id,d,'08:00',true,null,null,10,'QA close');
 select * into v from public.availability where id=a_id;
 if not v.is_blocked or v.remaining_spaces<>0 or v.external_booked_spaces<>6 then raise exception 'Closure lost booked inventory'; end if;
 perform public.operator_delete_schedule_exception(l_id,d,'08:00');
 select * into v from public.availability where id=a_id;
 if v.remaining_spaces<>4 then raise exception 'Restore failed'; end if;
 perform public.operator_set_schedule_rule_state(r_id,false);
 select * into v from public.availability where id=a_id;
 if not v.is_blocked or v.remaining_spaces<>0 then raise exception 'Pause failed'; end if;
 perform public.operator_set_schedule_rule_state(r_id,true);
 perform set_config('request.jwt.claim.sub',other_owner::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',other_owner,'role','authenticated')::text,true);
 begin
   perform public.operator_cancel_external_transport_booking(req);
   raise exception 'TEST FAILURE: unrelated operator cancelled reservation';
 exception when others then if sqlerrm not like '%External booking access denied%' then raise; end if; end;
 perform set_config('request.jwt.claim.sub',b.owner_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 perform public.operator_cancel_external_transport_booking(req);
 perform public.operator_cancel_external_transport_booking(req);
 select * into v from public.availability where id=a_id;
 if v.remaining_spaces<>10 or v.external_booked_spaces<>0 then raise exception 'Cancellation did not restore seats'; end if;
end;
$qa$;
rollback;