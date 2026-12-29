-- PENDING: database approval expired. Review and apply via Supabase migration before moving to migrations/.
-- Guard generated transport sessions against capacity and time changes that conflict with bookings.
CREATE OR REPLACE FUNCTION public.operator_generate_listing_schedule(p_listing_id uuid, p_start_date date DEFAULT CURRENT_DATE, p_end_date date DEFAULT (CURRENT_DATE + 365))
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_listing public.listings; v_rule public.listing_schedule_rules; v_exception public.listing_schedule_exceptions;
  v_day date; v_start time; v_end time; v_capacity integer; v_cancelled boolean; v_count integer:=0; v_availability_id uuid; v_current public.availability;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_start_date is null or p_end_date is null or p_end_date<p_start_date then raise exception 'Choose a valid date range'; end if;
  if p_start_date<current_date or p_end_date>current_date+366 then raise exception 'Generate only today through the next 12 months'; end if;
  if p_end_date>p_start_date+366 then raise exception 'Generate at most 12 months at a time'; end if;
  select * into v_listing from public.listings where id=p_listing_id;
  if v_listing.id is null then raise exception 'Listing not found'; end if;
  if v_listing.category='accommodation' then raise exception 'Accommodation uses the room calendar'; end if;
  if not private.has_business_permission(v_listing.business_id,'calendar',auth.uid()) then raise exception 'Schedule access denied'; end if;
  for v_day in select generate_series(p_start_date,p_end_date,interval '1 day')::date loop
    for v_rule in select * from public.listing_schedule_rules where listing_id=p_listing_id and is_active and day_of_week=extract(dow from v_day)::smallint and v_day>=valid_from and (valid_until is null or v_day<=valid_until) order by start_time loop
      v_start:=v_rule.start_time;v_end:=v_rule.end_time;v_capacity:=v_rule.capacity;v_cancelled:=false;
      select * into v_exception from public.listing_schedule_exceptions where listing_id=p_listing_id and available_date=v_day and start_time=v_rule.start_time;
      if v_exception.id is not null then v_cancelled:=v_exception.is_cancelled;v_start:=coalesce(v_exception.override_start_time,v_start);v_end:=coalesce(v_exception.override_end_time,v_end);v_capacity:=coalesce(v_exception.override_capacity,v_capacity); end if;
      v_availability_id:=null;
      select id into v_availability_id from public.availability where schedule_rule_id=v_rule.id and available_date=v_day order by created_at limit 1 for update;
      if v_availability_id is null then
        if exists(select 1 from public.availability where listing_id=p_listing_id and available_date=v_day and start_time=v_start) then continue; end if;
        insert into public.availability(listing_id,available_date,start_time,end_time,max_capacity,remaining_spaces,sellable_capacity,is_blocked,stop_sell,schedule_rule_id)
        values(p_listing_id,v_day,v_start,v_end,v_capacity,case when v_cancelled then 0 else v_capacity end,v_capacity,v_cancelled,v_cancelled,v_rule.id)
        returning id into v_availability_id;
      else
        -- Recalculate under the same row lock used by inventory reservations.
        v_current:=private.recalculate_availability_inventory(v_availability_id);
        if v_capacity < coalesce(v_current.booked_spaces,0)+coalesce(v_current.held_spaces,0) then
          raise exception 'Departure capacity cannot be lower than booked and held seats';
        end if;
        if coalesce(v_current.booked_spaces,0)+coalesce(v_current.held_spaces,0)>0
           and (v_start is distinct from v_current.start_time or v_end is distinct from v_current.end_time) then
          raise exception 'Departure times cannot change while seats are booked or held';
        end if;
        update public.availability set start_time=v_start,end_time=v_end,max_capacity=v_capacity,sellable_capacity=v_capacity,is_blocked=v_cancelled,stop_sell=v_cancelled,schedule_rule_id=v_rule.id,updated_at=now() where id=v_availability_id;
      end if;
      perform private.recalculate_availability_inventory(v_availability_id);v_count:=v_count+1;
    end loop;
  end loop;
  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION public.operator_delete_schedule_exception(p_listing_id uuid, p_available_date date, p_start_time time without time zone)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_business uuid;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_available_date is null or p_available_date<current_date then raise exception 'Choose today or a future date'; end if;
  select business_id into v_business from public.listings where id=p_listing_id;
  if v_business is null then raise exception 'Listing not found'; end if;
  if not private.has_business_permission(v_business,'calendar',auth.uid()) then raise exception 'Schedule access denied'; end if;
  delete from public.listing_schedule_exceptions where listing_id=p_listing_id and available_date=p_available_date and start_time=p_start_time;
  perform public.operator_generate_listing_schedule(p_listing_id,p_available_date,p_available_date);return true;
end;
$function$;

CREATE OR REPLACE FUNCTION public.operator_set_schedule_rule_state(p_rule_id uuid, p_active boolean)
 RETURNS listing_schedule_rules
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_rule public.listing_schedule_rules; v_av public.availability; v_until date;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into v_rule from public.listing_schedule_rules where id=p_rule_id for update;
  if v_rule.id is null then raise exception 'Schedule rule not found'; end if;
  if not private.has_business_permission((select business_id from public.listings where id=v_rule.listing_id),'calendar',auth.uid()) then raise exception 'Schedule access denied'; end if;
  update public.listing_schedule_rules set is_active=p_active,updated_at=now() where id=p_rule_id returning * into v_rule;
  v_until:=least(coalesce(v_rule.valid_until,current_date+365),current_date+365);
  if p_active then
    if greatest(current_date,v_rule.valid_from)<=v_until then perform public.operator_generate_listing_schedule(v_rule.listing_id,greatest(current_date,v_rule.valid_from),v_until); end if;
  else
    for v_av in select * from public.availability where schedule_rule_id=p_rule_id and available_date>=current_date for update loop
      update public.availability set stop_sell=true,is_blocked=true,updated_at=now() where id=v_av.id;perform private.recalculate_availability_inventory(v_av.id);
    end loop;
  end if;
  return v_rule;
end;
$function$;

CREATE OR REPLACE FUNCTION public.operator_upsert_schedule_exception(p_listing_id uuid, p_available_date date, p_start_time time without time zone, p_is_cancelled boolean DEFAULT false, p_override_start_time time without time zone DEFAULT NULL::time without time zone, p_override_end_time time without time zone DEFAULT NULL::time without time zone, p_override_capacity integer DEFAULT NULL::integer, p_note text DEFAULT NULL::text)
 RETURNS listing_schedule_exceptions
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_listing public.listings; v_result public.listing_schedule_exceptions;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_available_date is null or p_available_date<current_date then raise exception 'Choose today or a future date'; end if;
  if p_start_time is null then raise exception 'Choose the recurring start time'; end if;
  if p_override_capacity is not null and p_override_capacity<1 then raise exception 'Override capacity must be at least 1'; end if;
  if p_override_start_time is not null and p_override_end_time is not null and p_override_end_time<=p_override_start_time then raise exception 'Override end time must be after start time'; end if;
  select * into v_listing from public.listings where id=p_listing_id;
  if v_listing.id is null or v_listing.category='accommodation' then raise exception 'Choose a scheduled service listing'; end if;
  if not private.has_business_permission(v_listing.business_id,'calendar',auth.uid()) then raise exception 'Schedule access denied'; end if;
  if not exists(select 1 from public.listing_schedule_rules r where r.listing_id=p_listing_id and r.is_active and r.day_of_week=extract(dow from p_available_date)::smallint and r.start_time=p_start_time and p_available_date>=r.valid_from and (r.valid_until is null or p_available_date<=r.valid_until)) then raise exception 'No recurring schedule matches this date and start time'; end if;
  insert into public.listing_schedule_exceptions(listing_id,available_date,start_time,is_cancelled,override_start_time,override_end_time,override_capacity,note)
  values(p_listing_id,p_available_date,p_start_time,coalesce(p_is_cancelled,false),p_override_start_time,p_override_end_time,p_override_capacity,nullif(trim(coalesce(p_note,'')),''))
  on conflict(listing_id,available_date,start_time) do update set is_cancelled=excluded.is_cancelled,override_start_time=excluded.override_start_time,override_end_time=excluded.override_end_time,override_capacity=excluded.override_capacity,note=excluded.note,updated_at=now()
  returning * into v_result;
  perform public.operator_generate_listing_schedule(p_listing_id,p_available_date,p_available_date);return v_result;
end;
$function$;

