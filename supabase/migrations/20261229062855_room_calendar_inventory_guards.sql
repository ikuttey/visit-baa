-- Protect accommodation inventory updates against booked and held rooms.
CREATE OR REPLACE FUNCTION public.operator_set_room_calendar_range(p_room_id uuid, p_rate_plan_id uuid, p_start_date date, p_end_date date, p_sellable_quantity integer DEFAULT NULL::integer, p_price_override numeric DEFAULT NULL::numeric, p_minimum_stay integer DEFAULT NULL::integer, p_maximum_stay integer DEFAULT NULL::integer, p_min_advance_hours integer DEFAULT NULL::integer, p_max_advance_days integer DEFAULT NULL::integer, p_closed_to_arrival boolean DEFAULT false, p_closed_to_departure boolean DEFAULT false, p_stop_sell boolean DEFAULT false, p_is_blocked boolean DEFAULT false)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_room public.accommodation_rooms; v_plan public.room_rate_plans; v_listing public.listings; v_business public.businesses; v_day date; v_count integer:=0; v_sellable integer; v_current public.room_availability;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_start_date is null or p_end_date is null or p_end_date<p_start_date then raise exception 'Choose a valid date range'; end if;
  if p_start_date<current_date or p_end_date>current_date+365 then raise exception 'Calendar changes can only apply to today through the next 365 days'; end if;
  if p_price_override is not null and p_price_override<0 then raise exception 'Price override cannot be negative'; end if;
  if p_minimum_stay is not null and p_minimum_stay<1 then raise exception 'Minimum stay must be at least 1'; end if;
  if p_maximum_stay is not null and p_maximum_stay<1 then raise exception 'Maximum stay must be at least 1'; end if;
  if p_minimum_stay is not null and p_maximum_stay is not null and p_maximum_stay<p_minimum_stay then raise exception 'Maximum stay cannot be lower than minimum stay'; end if;
  select * into v_room from public.accommodation_rooms where id=p_room_id and is_active;
  if v_room.id is null then raise exception 'Room type not found'; end if;
  select * into v_listing from public.listings where id=v_room.listing_id;
  select * into v_business from public.businesses where id=v_listing.business_id;
  if not private.has_business_permission(v_business.id,'calendar',auth.uid()) then raise exception 'Calendar access denied'; end if;
  if p_rate_plan_id is not null then select * into v_plan from public.room_rate_plans where id=p_rate_plan_id and room_id=p_room_id and is_active; if v_plan.id is null then raise exception 'Rate plan not found for this room'; end if; end if;
  v_sellable:=coalesce(p_sellable_quantity,v_room.quantity);
  if v_sellable<0 or v_sellable>v_room.quantity then raise exception 'Rooms for sale must be between 0 and the room quantity'; end if;
  for v_day in select generate_series(p_start_date,p_end_date,interval '1 day')::date loop
    if p_rate_plan_id is null then
      -- Recalculate and lock before changing the sellable quantity.
      v_current:=private.recalculate_room_inventory(p_room_id,v_day);
      if v_sellable<v_current.booked_quantity+v_current.held_quantity+v_current.external_booked_quantity then
        raise exception 'Rooms for sale cannot be lower than booked, held and external rooms on %',v_day;
      end if;
      update public.room_availability set
        total_quantity=v_room.quantity,sellable_quantity=v_sellable,
        available_quantity=case when p_is_blocked or p_stop_sell then 0 else greatest(0,v_sellable-v_current.booked_quantity-v_current.held_quantity-v_current.external_booked_quantity) end,
        price_override=p_price_override,is_blocked=p_is_blocked,minimum_stay=p_minimum_stay,maximum_stay=p_maximum_stay,
        min_advance_hours=p_min_advance_hours,max_advance_days=p_max_advance_days,closed_to_arrival=p_closed_to_arrival,
        closed_to_departure=p_closed_to_departure,stop_sell=p_stop_sell,updated_at=now()
      where id=v_current.id;
      perform private.recalculate_room_inventory(p_room_id,v_day);
    else
      insert into public.room_rate_calendar(room_id,rate_plan_id,available_date,price_override,minimum_stay,maximum_stay,min_advance_hours,max_advance_days,closed_to_arrival,closed_to_departure,stop_sell)
      values(p_room_id,p_rate_plan_id,v_day,p_price_override,p_minimum_stay,p_maximum_stay,p_min_advance_hours,p_max_advance_days,p_closed_to_arrival,p_closed_to_departure,p_stop_sell)
      on conflict(room_id,rate_plan_id,available_date) do update set price_override=excluded.price_override,minimum_stay=excluded.minimum_stay,maximum_stay=excluded.maximum_stay,min_advance_hours=excluded.min_advance_hours,max_advance_days=excluded.max_advance_days,closed_to_arrival=excluded.closed_to_arrival,closed_to_departure=excluded.closed_to_departure,stop_sell=excluded.stop_sell,updated_at=now();
    end if;
    v_count:=v_count+1;
  end loop;
  return v_count;
end;
$function$;
revoke insert,update,delete on public.room_availability from anon,authenticated;
