-- Business dates in Maldives local time. Keep the database/session timezone, all
-- existing instants, hold expiry timestamps, and UTC date-only arithmetic unchanged.
-- Existing function bodies, security mode, ACLs, arguments and view options are preserved.
create or replace function private.maldives_today(p_instant timestamptz default now())
returns date
language sql stable security invoker set search_path=''
as $$ select (p_instant at time zone 'Indian/Maldives')::date $$;
revoke all on function private.maldives_today(timestamptz) from public;
grant execute on function private.maldives_today(timestamptz) to anon,authenticated;


-- Date-only change to private.fill_enquiry_ownership (latest: 20260823174513_multi_business_services_and_excursion_packages.sql).
create or replace function private.fill_enquiry_ownership()
returns trigger language plpgsql security definer set search_path='' as $$
declare
  v_business_id uuid; v_operator_id uuid; v_capacity integer;
  v_listing_title text; v_listing_kind text; v_activity_slugs text[]; v_business_name text;
  v_package_minimum integer; v_package_maximum integer;
  v_price_unit public.price_unit; v_price numeric(12,2); v_price_confirmed boolean; v_group_capacity integer; v_group_discount numeric(12,2);
begin
  if new.requested_date<private.maldives_today() then raise exception 'Booking enquiries cannot request a past date'; end if;
  select l.business_id,b.owner_id,
    case when new.room_id is not null then r.maximum_guests*new.rooms_requested else coalesce(a.remaining_spaces,l.available_spaces) end,
    l.title,l.listing_kind,l.activity_type_slugs,b.business_name,pd.minimum_guests,pd.maximum_guests,l.price_unit,l.price,l.price_unit_confirmed,l.group_capacity
  into v_business_id,v_operator_id,v_capacity,v_listing_title,v_listing_kind,v_activity_slugs,v_business_name,v_package_minimum,v_package_maximum,v_price_unit,v_price,v_price_confirmed,v_group_capacity
  from public.listings l join public.businesses b on b.id=l.business_id
  left join public.availability a on a.id=new.availability_id and a.listing_id=l.id
  left join public.accommodation_rooms r on r.id=new.room_id and r.listing_id=l.id and r.is_active
  left join public.listing_package_details pd on pd.listing_id=l.id
  where l.id=new.listing_id and l.status='published' and l.is_active and b.status='verified' and b.is_active;
  if v_business_id is null then raise exception 'This listing is not available for enquiries'; end if;
  if new.availability_id is not null and not exists(
    select 1 from public.availability a where a.id=new.availability_id and a.listing_id=new.listing_id
      and not a.is_blocked and a.available_date=new.requested_date
      and (new.requested_time is null or new.requested_time=a.start_time)
  ) then raise exception 'The selected availability does not match this enquiry'; end if;
  if new.room_id is not null and v_capacity is null then raise exception 'The selected room does not belong to this listing'; end if;
  if new.guest_count>v_capacity then raise exception 'Guest count exceeds the available capacity'; end if;
  if v_listing_kind='excursion_package' and (new.guest_count<v_package_minimum or new.guest_count>v_package_maximum) then
    raise exception 'Guest count is outside this package range';
  end if;
  if not v_price_confirmed or v_price_unit='price_on_request' or v_price is null then
    new.quoted_subtotal:=null; new.discount_amount:=0; new.quoted_total:=null; new.quote_status:='availability_confirmation_required';
  end if;
  if v_price_unit='per_group' and new.quote_status='confirmed' then
    if v_group_capacity is null or v_group_capacity<1 then raise exception 'Group capacity is required for group pricing'; end if;
    new.quoted_subtotal:=v_price*ceil(new.guest_count::numeric/v_group_capacity);
    select case when p.discount_type='percent' then round(new.quoted_subtotal*p.discount_value/100,2) else p.discount_value end
      into v_group_discount from public.promotions p
      where p.listing_id=new.listing_id and p.is_active and new.requested_date between p.valid_from and p.valid_until
      order by case when p.discount_type='percent' then new.quoted_subtotal*p.discount_value/100 else p.discount_value end desc limit 1;
    new.discount_amount:=least(new.quoted_subtotal,coalesce(v_group_discount,0));
    new.quoted_total:=greatest(0,new.quoted_subtotal-new.discount_amount+coalesce(new.taxes_amount,0)+coalesce(new.fees_amount,0));
  end if;
  new.business_id:=v_business_id; new.operator_id:=v_operator_id; new.status:='new'; new.operator_response:=null;
  new.listing_title_snapshot:=v_listing_title; new.listing_kind_snapshot:=v_listing_kind;
  new.activity_type_slugs_snapshot:=coalesce(v_activity_slugs,'{}'::text[]); new.provider_business_name_snapshot:=v_business_name;
  return new;
end;
$$;

-- Date-only change to public.create_booking_request (latest: 20261231134221_quarantine_qa_businesses_from_public_catalogue.sql).
CREATE OR REPLACE FUNCTION public.create_booking_request(p_listing_id uuid, p_availability_id uuid DEFAULT NULL::uuid, p_room_id uuid DEFAULT NULL::uuid, p_rate_plan_id uuid DEFAULT NULL::uuid, p_requested_date date DEFAULT NULL::date, p_check_out_date date DEFAULT NULL::date, p_requested_time time without time zone DEFAULT NULL::time without time zone, p_adults integer DEFAULT 1, p_children integer DEFAULT 0, p_rooms integer DEFAULT 1, p_guest_full_name text DEFAULT NULL::text, p_guest_email text DEFAULT NULL::text, p_guest_phone text DEFAULT NULL::text, p_guest_message text DEFAULT NULL::text)
 RETURNS booking_enquiries
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_listing public.listings;
  v_room public.accommodation_rooms;
  v_rate public.room_rate_plans;
  v_slot public.availability;
  v_room_day public.room_availability;
  v_rate_day public.room_rate_calendar;
  v_checkout_room public.room_availability;
  v_checkout_rate public.room_rate_calendar;
  v_result public.booking_enquiries;
  v_nights integer := 1;
  v_guest_count integer := coalesce(p_adults,0)+coalesce(p_children,0);
  v_party_per_room integer;
  v_unit_price numeric(12,2);
  v_subtotal numeric(12,2) := 0;
  v_discount numeric(12,2) := 0;
  v_inventory_days integer;
  v_day date;
  v_min_stay integer;
  v_max_stay integer;
  v_min_advance integer;
  v_max_advance integer;
  v_hours_ahead numeric;
begin
  perform private.expire_booking_holds();

  if p_requested_date is null or p_requested_date<private.maldives_today() then
    raise exception 'Choose a current or future date';
  end if;
  if coalesce(p_adults,0)<1 or coalesce(p_children,0)<0 or coalesce(p_rooms,0)<1 then
    raise exception 'Invalid traveler quantities';
  end if;
  if char_length(trim(coalesce(p_guest_full_name,'')))<2
    or trim(coalesce(p_guest_email,''))=''
    or trim(coalesce(p_guest_phone,''))='' then
    raise exception 'Traveler name, email and phone are required';
  end if;

  select l.* into v_listing
  from public.listings l
  join public.businesses b on b.id=l.business_id
  where l.id=p_listing_id
    and l.status='published'
    and l.is_active
    and b.status='verified'
    and b.is_active
    and private.is_public_business(b.id);

  if v_listing.id is null then raise exception 'This listing is not available'; end if;

  if v_listing.category='accommodation' then
    if p_availability_id is not null then
      raise exception 'Accommodation requests use date-range inventory, not an activity session';
    end if;
    if p_room_id is null and p_rate_plan_id is not null then
      raise exception 'A rate plan requires a room type';
    end if;
    if p_check_out_date is null or p_check_out_date<=p_requested_date then
      raise exception 'Check-out must be after check-in';
    end if;

    v_nights:=p_check_out_date-p_requested_date;

    if p_room_id is not null then
      select * into v_room
      from public.accommodation_rooms
      where id=p_room_id and listing_id=p_listing_id and is_active;

      if v_room.id is null then raise exception 'The selected room is not available'; end if;

      if p_adults>v_room.adult_capacity*p_rooms
        or p_children>v_room.child_capacity*p_rooms
        or v_guest_count>v_room.maximum_guests*p_rooms then
        raise exception 'The selected rooms cannot accommodate this party';
      end if;

      if p_rate_plan_id is not null then
        select * into v_rate
        from public.room_rate_plans
        where id=p_rate_plan_id and room_id=v_room.id and is_active;
        if v_rate.id is null then raise exception 'The selected rate plan is not available'; end if;
      end if;

      select count(*) into v_inventory_days
      from public.room_availability
      where room_id=v_room.id
        and available_date>=p_requested_date
        and available_date<p_check_out_date;

      if v_inventory_days<>v_nights then
        raise exception 'The room is not open for the full stay';
      end if;

      v_party_per_room:=greatest(1,ceil(v_guest_count::numeric/p_rooms)::integer);

      for v_day in
        select generate_series(p_requested_date,p_check_out_date-1,interval '1 day')::date
      loop
        perform private.recalculate_room_inventory(v_room.id,v_day);

        select * into v_room_day
        from public.room_availability
        where room_id=v_room.id and available_date=v_day;

        select * into v_rate_day
        from public.room_rate_calendar
        where room_id=v_room.id
          and rate_plan_id is not distinct from p_rate_plan_id
          and available_date=v_day;

        if v_room_day.is_blocked
          or v_room_day.stop_sell
          or coalesce(v_rate_day.stop_sell,false)
          or v_room_day.available_quantity<p_rooms then
          raise exception 'The room is not available for the full stay';
        end if;

        if v_day=p_requested_date then
          v_min_stay:=coalesce(v_rate_day.minimum_stay,v_room_day.minimum_stay,v_rate.minimum_stay);
          v_max_stay:=coalesce(v_rate_day.maximum_stay,v_room_day.maximum_stay,v_rate.maximum_stay);
          v_min_advance:=coalesce(v_rate_day.min_advance_hours,v_room_day.min_advance_hours,v_rate.min_advance_hours);
          v_max_advance:=coalesce(v_rate_day.max_advance_days,v_room_day.max_advance_days,v_rate.max_advance_days);

          if v_min_stay is not null and v_nights<v_min_stay then
            raise exception 'This rate requires a minimum stay of % nights',v_min_stay;
          end if;
          if v_max_stay is not null and v_nights>v_max_stay then
            raise exception 'This rate allows a maximum stay of % nights',v_max_stay;
          end if;
          if v_room_day.closed_to_arrival or coalesce(v_rate_day.closed_to_arrival,false) then
            raise exception 'Check-in is not available on the selected arrival date';
          end if;

          v_hours_ahead:=extract(epoch from (p_requested_date::timestamp-now()))/3600;
          if v_min_advance is not null and v_hours_ahead<v_min_advance then
            raise exception 'This rate requires at least % hours advance booking',v_min_advance;
          end if;
          if v_max_advance is not null and (p_requested_date-private.maldives_today())>v_max_advance then
            raise exception 'This rate can only be booked up to % days ahead',v_max_advance;
          end if;
        end if;

        v_subtotal:=v_subtotal
          + private.effective_room_rate(p_rate_plan_id,v_room.id,v_day,v_party_per_room)*p_rooms;
      end loop;

      select * into v_checkout_room
      from public.room_availability
      where room_id=v_room.id and available_date=p_check_out_date;

      select * into v_checkout_rate
      from public.room_rate_calendar
      where room_id=v_room.id
        and rate_plan_id is not distinct from p_rate_plan_id
        and available_date=p_check_out_date;

      if coalesce(v_checkout_room.closed_to_departure,false)
        or coalesce(v_checkout_rate.closed_to_departure,false) then
        raise exception 'Check-out is not available on the selected departure date';
      end if;

      v_unit_price:=round(v_subtotal/greatest(1,v_nights*p_rooms),2);
    else
      if v_guest_count>coalesce(v_listing.maximum_guests,1)*p_rooms then
        raise exception 'The listing cannot accommodate this party';
      end if;

      select count(*) into v_inventory_days
      from public.availability
      where listing_id=p_listing_id
        and available_date>=p_requested_date
        and available_date<p_check_out_date
        and start_time is null;

      if v_inventory_days<>v_nights then
        raise exception 'Availability is not configured for the full stay';
      end if;

      for v_day in
        select generate_series(p_requested_date,p_check_out_date-1,interval '1 day')::date
      loop
        select * into v_slot
        from public.availability
        where listing_id=p_listing_id
          and available_date=v_day
          and start_time is null;

        perform private.recalculate_availability_inventory(v_slot.id);
        select * into v_slot from public.availability where id=v_slot.id;

        if v_slot.is_blocked or v_slot.stop_sell or v_slot.remaining_spaces<p_rooms then
          raise exception 'Availability is not configured for the full stay';
        end if;

        if v_day=p_requested_date then
          if v_slot.minimum_stay is not null and v_nights<v_slot.minimum_stay then
            raise exception 'This stay requires at least % nights',v_slot.minimum_stay;
          end if;
          if v_slot.maximum_stay is not null and v_nights>v_slot.maximum_stay then
            raise exception 'This stay allows at most % nights',v_slot.maximum_stay;
          end if;
          if v_slot.min_advance_hours is not null
            and extract(epoch from (p_requested_date::timestamp-now()))/3600<v_slot.min_advance_hours then
            raise exception 'This stay requires more advance notice';
          end if;
          if v_slot.max_advance_days is not null
            and (p_requested_date-private.maldives_today())>v_slot.max_advance_days then
            raise exception 'This stay cannot be booked that far ahead';
          end if;
        end if;
      end loop;

      v_unit_price:=coalesce(v_listing.price_per_night,v_listing.price);
      v_subtotal:=v_unit_price*v_nights*p_rooms;
    end if;
  else
    if p_room_id is not null or p_rate_plan_id is not null or p_check_out_date is not null then
      raise exception 'Room details only apply to accommodation bookings';
    end if;

    if p_availability_id is not null then
      select * into v_slot
      from public.availability
      where id=p_availability_id
        and listing_id=p_listing_id
        and available_date=p_requested_date;

      if v_slot.id is null then raise exception 'The selected session is not available'; end if;

      perform private.recalculate_availability_inventory(v_slot.id);
      select * into v_slot from public.availability where id=v_slot.id;

      if v_slot.is_blocked or v_slot.stop_sell or v_slot.remaining_spaces<v_guest_count then
        raise exception 'The selected session is not available';
      end if;

      if v_slot.min_advance_hours is not null
        and extract(epoch from (p_requested_date::timestamp-now()))/3600<v_slot.min_advance_hours then
        raise exception 'This session requires more advance notice';
      end if;
      if v_slot.max_advance_days is not null
        and (p_requested_date-private.maldives_today())>v_slot.max_advance_days then
        raise exception 'This session cannot be booked that far ahead';
      end if;
    elsif exists (
      select 1 from public.availability
      where listing_id=p_listing_id and available_date=p_requested_date
    ) then
      raise exception 'Choose an available session';
    elsif v_guest_count>v_listing.available_spaces then
      raise exception 'Guest count exceeds available capacity';
    end if;

    v_unit_price:=v_listing.price;
    v_subtotal:=case v_listing.price_unit
      when 'per_person' then v_listing.price*p_adults+coalesce(v_listing.child_price,v_listing.price)*p_children
      when 'per_adult' then v_listing.price*p_adults+coalesce(v_listing.child_price,0)*p_children
      when 'per_child' then v_listing.price*p_children
      else v_listing.price
    end;
  end if;

  v_discount:=private.calculate_promotion_discount(
    p_listing_id,p_rate_plan_id,p_requested_date,v_nights,v_subtotal
  );

  insert into public.booking_enquiries(
    listing_id,availability_id,traveler_id,room_id,rate_plan_id,requested_date,
    check_out_date,requested_time,guest_count,adult_count,child_count,rooms_requested,
    guest_full_name,guest_email,guest_phone,guest_message,quoted_subtotal,discount_amount,
    taxes_amount,fees_amount,quoted_total,quote_currency
  ) values (
    p_listing_id,p_availability_id,
    case when private.is_traveler(auth.uid()) then auth.uid() else null end,
    p_room_id,p_rate_plan_id,p_requested_date,p_check_out_date,p_requested_time,
    v_guest_count,p_adults,p_children,p_rooms,trim(p_guest_full_name),trim(p_guest_email),
    trim(p_guest_phone),nullif(trim(p_guest_message),''),
    v_subtotal,v_discount,v_listing.taxes_amount,v_listing.fees_amount,
    greatest(0,v_subtotal-v_discount+v_listing.taxes_amount+v_listing.fees_amount),
    coalesce(v_room.currency,v_listing.currency)
  )
  returning * into v_result;

  return v_result;
end;
$function$;

-- Date-only change to private.set_payment_reference_ownership (latest: 20261231012636_repair_room_rate_external_edit_payment_review.sql).
CREATE OR REPLACE FUNCTION private.set_payment_reference_ownership()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_booking public.booking_enquiries; v_existing numeric(12,2);
begin
  select * into v_booking from public.booking_enquiries where id=new.booking_id for update;
  if auth.uid() is null or v_booking.id is null or v_booking.traveler_id is distinct from auth.uid() then raise exception 'Payment reference access denied'; end if;
  if v_booking.trip_id is null or v_booking.trip_item_id is null then raise exception 'Payment references require a trip booking'; end if;
  if v_booking.status::text not in ('accepted','confirmed') then raise exception 'The operator must accept the booking before payment is referenced'; end if;
  if v_booking.quote_status<>'confirmed' or v_booking.quoted_total is null then raise exception 'The operator must confirm the total before payment is referenced'; end if;
  if new.payment_date>private.maldives_today() then raise exception 'Payment date cannot be in the future'; end if;
  if new.proof_path is not null and split_part(new.proof_path,'/',1)<>auth.uid()::text then raise exception 'Payment proof path is invalid'; end if;
  select coalesce(sum(amount),0) into v_existing from public.payment_references where booking_id=v_booking.id and status in ('submitted','confirmed');
  if v_existing+new.amount>v_booking.quoted_total then raise exception 'Payment references exceed the operator booking total'; end if;
  new.trip_id:=v_booking.trip_id;new.trip_item_id:=v_booking.trip_item_id;new.listing_id:=v_booking.listing_id;
  new.traveler_id:=v_booking.traveler_id;new.operator_id:=v_booking.operator_id;new.currency:=v_booking.quote_currency;
  new.status:='submitted';new.operator_note:=null;new.confirmed_at:=null;
  return new;
end;
$function$;

-- Date-only change to public.create_external_accommodation_booking (latest: 20260824211218_operator_staff_rpc_permissions_v2.sql).
create or replace function public.create_external_accommodation_booking(p_room_id uuid,p_source text,p_check_in_date date,p_check_out_date date,p_rooms integer default 1,p_external_reference text default null,p_guest_name text default null,p_notes text default null)
returns public.external_accommodation_bookings language plpgsql security definer set search_path='' as $$
declare v_room public.accommodation_rooms;v_listing public.listings;v_business public.businesses;v_day date;v_row public.room_availability;v_result public.external_accommodation_bookings;v_balance integer;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_source not in ('booking_com','agoda','direct','walk_in','other') then raise exception 'Choose a valid booking source'; end if;
  if p_check_in_date is null or p_check_out_date is null or p_check_out_date<=p_check_in_date then raise exception 'Check-out must be after check-in'; end if;
  if p_check_in_date<private.maldives_today() then raise exception 'External bookings can only be added for current or future stays'; end if;
  if coalesce(p_rooms,0)<1 then raise exception 'Rooms booked must be at least 1'; end if;
  select * into v_room from public.accommodation_rooms where id=p_room_id and is_active;if v_room.id is null then raise exception 'Room type not found';end if;if p_rooms>v_room.quantity then raise exception 'Rooms booked exceed this room type quantity';end if;
  select * into v_listing from public.listings where id=v_room.listing_id and category='accommodation';select * into v_business from public.businesses where id=v_listing.business_id;
  if not private.has_business_permission(v_business.id,'reservations',auth.uid()) then raise exception 'External booking access denied'; end if;
  if nullif(trim(coalesce(p_external_reference,'')),'') is not null and exists(select 1 from public.external_accommodation_bookings where business_id=v_business.id and source=p_source and lower(external_reference)=lower(trim(p_external_reference)) and status='active') then raise exception 'This external booking reference is already recorded'; end if;
  for v_day in select generate_series(p_check_in_date,p_check_out_date-1,interval '1 day')::date loop v_row:=private.recalculate_room_inventory(p_room_id,v_day);if v_row.is_blocked or v_row.stop_sell or v_row.available_quantity<p_rooms then raise exception 'Not enough room inventory is available for the full external stay';end if;end loop;
  insert into public.external_accommodation_bookings(business_id,listing_id,room_id,source,external_reference,guest_name,check_in_date,check_out_date,rooms_booked,notes,created_by)
  values(v_business.id,v_listing.id,v_room.id,p_source,nullif(trim(coalesce(p_external_reference,'')),''),nullif(trim(coalesce(p_guest_name,'')),''),p_check_in_date,p_check_out_date,p_rooms,nullif(trim(coalesce(p_notes,'')),''),auth.uid()) returning * into v_result;
  for v_day in select generate_series(p_check_in_date,p_check_out_date-1,interval '1 day')::date loop v_row:=private.recalculate_room_inventory(p_room_id,v_day);v_balance:=v_row.available_quantity;end loop;
  perform private.log_inventory_movement(v_business.id,v_listing.id,v_room.id,null,null,v_result.id,'external_booking_created',-p_rooms,v_balance,p_source||coalesce(' · '||nullif(trim(coalesce(p_external_reference,'')),''),''));return v_result;
end;
$$;

-- Date-only change to private.calculate_promotion_discount (latest: 20260824204611_operator_calendar_schema_v2.sql).
create or replace function private.calculate_promotion_discount(
  p_listing_id uuid,
  p_rate_plan_id uuid,
  p_stay_date date,
  p_nights integer,
  p_subtotal numeric
)
returns numeric
language plpgsql
stable
security definer
set search_path=''
as $$
declare
  v_best numeric := 0;
  v_stack numeric := 0;
  v_discount numeric;
  v record;
  v_lead integer := greatest(0,p_stay_date-private.maldives_today());
begin
  for v in
    select p.*
    from public.promotions p
    where p.listing_id=p_listing_id
      and p.is_active
      and p_stay_date between p.valid_from and p.valid_until
      and (p.booking_from is null or private.maldives_today()>=p.booking_from)
      and (p.booking_until is null or private.maldives_today()<=p.booking_until)
      and (p.minimum_nights is null or p_nights>=p.minimum_nights)
      and (p.minimum_lead_days is null or v_lead>=p.minimum_lead_days)
      and (p.maximum_lead_days is null or v_lead<=p.maximum_lead_days)
      and (p.applies_to_rate_plan_id is null or p.applies_to_rate_plan_id=p_rate_plan_id)
      and (
        p.days_of_week is null
        or extract(isodow from p_stay_date)::smallint=any(p.days_of_week)
      )
    order by p.priority,p.created_at
  loop
    v_discount := case
      when v.discount_type='percent'
        then round(p_subtotal*v.discount_value/100,2)
      else v.discount_value
    end;
    v_discount := least(p_subtotal,greatest(0,v_discount));

    if v.stacking_mode='stackable' then
      v_stack := v_stack+v_discount;
    else
      v_best := greatest(v_best,v_discount);
    end if;
  end loop;

  return least(p_subtotal,greatest(v_best,v_stack));
end;
$$;

-- Date-only change to public.operator_set_room_calendar_range (latest: 20261229062855_room_calendar_inventory_guards.sql).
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
  if p_start_date<private.maldives_today() or p_end_date>private.maldives_today()+365 then raise exception 'Calendar changes can only apply to today through the next 365 days'; end if;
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

-- Date-only change to public.operator_generate_listing_schedule (latest: 20261229062429_external_transport_booking_inventory.sql).
CREATE OR REPLACE FUNCTION public.operator_generate_listing_schedule(p_listing_id uuid, p_start_date date DEFAULT private.maldives_today(), p_end_date date DEFAULT (private.maldives_today() + 365))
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
  if p_start_date<private.maldives_today() or p_end_date>private.maldives_today()+366 then raise exception 'Generate only today through the next 12 months'; end if;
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
        if v_capacity < coalesce(v_current.booked_spaces,0)+coalesce(v_current.held_spaces,0)+coalesce(v_current.external_booked_spaces,0) then
          raise exception 'Departure capacity cannot be lower than booked and held seats';
        end if;
        if coalesce(v_current.booked_spaces,0)+coalesce(v_current.held_spaces,0)+coalesce(v_current.external_booked_spaces,0)>0
           and (v_start is distinct from v_current.start_time or v_end is distinct from v_current.end_time) then
          raise exception 'Departure times cannot change while seats are booked or held';
        end if;
        update public.availability set start_time=v_start,end_time=v_end,max_capacity=v_capacity,sellable_capacity=v_capacity,remaining_spaces=case when v_cancelled then 0 else greatest(0,v_capacity-v_current.booked_spaces-v_current.held_spaces-v_current.external_booked_spaces) end,is_blocked=v_cancelled,stop_sell=v_cancelled,schedule_rule_id=v_rule.id,updated_at=now() where id=v_availability_id;
      end if;
      perform private.recalculate_availability_inventory(v_availability_id);v_count:=v_count+1;
    end loop;
  end loop;
  return v_count;
end;
$function$;

-- Date-only change to public.operator_business_analytics (latest: 20260824211732_operator_analytics_currency_safe_v2.sql).
create or replace function public.operator_business_analytics(p_business_id uuid,p_from date,p_to date)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_from date:=coalesce(p_from,private.maldives_today()-29);
  v_to date:=coalesce(p_to,private.maldives_today());
  v_bookings integer;
  v_confirmed integer;
  v_cancelled integer;
  v_revenue numeric;
  v_room_nights numeric;
  v_sellable_room_nights numeric;
  v_views integer;
  v_avg_stay numeric;
  v_avg_lead numeric;
  v_arrivals integer;
  v_currency_count integer:=0;
  v_single_currency text;
  v_value_by_currency jsonb:='{}'::jsonb;
  v_adr_by_currency jsonb:='{}'::jsonb;
begin
  if auth.uid() is null then raise exception 'Authentication required';end if;
  if v_to<v_from then raise exception 'End date must not be before start date';end if;
  if not private.has_business_permission(p_business_id,'analytics',auth.uid()) then raise exception 'Analytics access denied'; end if;

  select count(*),count(*) filter(where status in ('confirmed','completed','no_show')),count(*) filter(where status='cancelled'),
    coalesce(sum(quoted_total) filter(where status in ('confirmed','completed','no_show')),0),
    coalesce(sum(case when check_out_date is not null and status in ('confirmed','completed','no_show') then (check_out_date-requested_date)*rooms_requested else 0 end),0),
    coalesce(avg(case when check_out_date is not null and status in ('confirmed','completed','no_show') then check_out_date-requested_date end),0),
    coalesce(avg(greatest(0,requested_date-private.maldives_today(created_at))) filter(where status in ('accepted','confirmed','completed','no_show')),0),
    count(*) filter(where requested_date=private.maldives_today() and status in ('accepted','confirmed'))
  into v_bookings,v_confirmed,v_cancelled,v_revenue,v_room_nights,v_avg_stay,v_avg_lead,v_arrivals
  from public.booking_enquiries where business_id=p_business_id and requested_date between v_from and v_to;

  select coalesce(sum(ra.sellable_quantity),0) into v_sellable_room_nights
  from public.room_availability ra join public.accommodation_rooms r on r.id=ra.room_id join public.listings l on l.id=r.listing_id
  where l.business_id=p_business_id and ra.available_date between v_from and v_to;

  select count(*) into v_views from public.listing_views lv join public.listings l on l.id=lv.listing_id
  where l.business_id=p_business_id and lv.viewed_on between v_from and v_to;

  select count(*),max(currency),coalesce(jsonb_object_agg(currency,total),'{}'::jsonb)
  into v_currency_count,v_single_currency,v_value_by_currency
  from (
    select coalesce(nullif(trim(quote_currency),''),'USD') currency,round(sum(quoted_total),2) total
    from public.booking_enquiries
    where business_id=p_business_id and requested_date between v_from and v_to and status in ('confirmed','completed','no_show')
    group by coalesce(nullif(trim(quote_currency),''),'USD')
  ) currency_totals;

  select coalesce(jsonb_object_agg(currency,adr),'{}'::jsonb)
  into v_adr_by_currency
  from (
    select coalesce(nullif(trim(quote_currency),''),'USD') currency,
      case when sum(case when check_out_date is not null then (check_out_date-requested_date)*rooms_requested else 0 end)>0
        then round(sum(quoted_total)/sum(case when check_out_date is not null then (check_out_date-requested_date)*rooms_requested else 0 end),2)
        else null end adr
    from public.booking_enquiries
    where business_id=p_business_id and requested_date between v_from and v_to and status in ('confirmed','completed','no_show')
    group by coalesce(nullif(trim(quote_currency),''),'USD')
  ) adr_totals
  where adr is not null;

  return jsonb_build_object(
    'from',v_from,'to',v_to,'bookings',v_bookings,'confirmed_bookings',v_confirmed,'cancelled_bookings',v_cancelled,
    'confirmed_revenue',case when v_currency_count<=1 then round(v_revenue,2) else null end,
    'currency',case when v_currency_count=1 then v_single_currency else null end,
    'confirmed_value_by_currency',v_value_by_currency,
    'room_nights',v_room_nights,'sellable_room_nights',v_sellable_room_nights,
    'occupancy_percent',case when v_sellable_room_nights>0 then round(100*v_room_nights/v_sellable_room_nights,1) else null end,
    'adr',case when v_currency_count=1 and v_room_nights>0 then round(v_revenue/v_room_nights,2) else null end,
    'adr_by_currency',v_adr_by_currency,
    'cancellation_rate',case when v_bookings>0 then round(100*v_cancelled::numeric/v_bookings,1) else 0 end,
    'average_stay',round(coalesce(v_avg_stay,0),1),'average_lead_days',round(coalesce(v_avg_lead,0),1),
    'listing_views',v_views,'conversion_percent',case when v_views>0 then round(100*v_confirmed::numeric/v_views,2) else 0 end,
    'arrivals_today',v_arrivals
  );
end;
$$;

-- Date-only change to public.operator_listing_analytics_v2 (latest: 20260824211732_operator_analytics_currency_safe_v2.sql).
create or replace function public.operator_listing_analytics_v2(p_business_id uuid,p_from date,p_to date)
returns table(listing_id uuid,title text,category text,views bigint,enquiries bigint,confirmed bigint,revenue_by_currency jsonb,conversion_percent numeric)
language plpgsql
security definer
set search_path=''
as $$
declare v_from date:=coalesce(p_from,private.maldives_today()-29);v_to date:=coalesce(p_to,private.maldives_today());
begin
  if auth.uid() is null then raise exception 'Authentication required';end if;
  if not private.has_business_permission(p_business_id,'analytics',auth.uid()) then raise exception 'Analytics access denied'; end if;
  return query
  select l.id,l.title,l.category::text,coalesce(v.cnt,0),coalesce(b.enquiries,0),coalesce(b.confirmed,0),coalesce(b.revenue_by_currency,'{}'::jsonb),
    case when coalesce(v.cnt,0)>0 then round(100*coalesce(b.confirmed,0)::numeric/v.cnt,2) else 0 end
  from public.listings l
  left join lateral(select count(*) cnt from public.listing_views x where x.listing_id=l.id and x.viewed_on between v_from and v_to)v on true
  left join lateral(
    select count(*) enquiries,
      count(*) filter(where status in ('confirmed','completed','no_show')) confirmed,
      (select coalesce(jsonb_object_agg(currency,total),'{}'::jsonb) from (
        select coalesce(nullif(trim(y.quote_currency),''),'USD') currency,round(sum(y.quoted_total),2) total
        from public.booking_enquiries y
        where y.listing_id=l.id and y.requested_date between v_from and v_to and y.status in ('confirmed','completed','no_show')
        group by coalesce(nullif(trim(y.quote_currency),''),'USD')
      ) currency_totals) revenue_by_currency
    from public.booking_enquiries x where x.listing_id=l.id and x.requested_date between v_from and v_to
  )b on true
  where l.business_id=p_business_id order by coalesce(b.confirmed,0) desc,l.title;
end;
$$;

-- Date-only change to private.apply_listing_revision (latest: 20260824213254_zero_downtime_listing_revisions_v2.sql).
create or replace function private.apply_listing_revision(p_revision_id uuid,p_note text default null)
returns public.listings
language plpgsql
security definer
set search_path=''
as $$
declare
  v_revision public.listings;
  v_source public.listings;
  v_owner uuid;
  v_room record;
  v_date date;
begin
  if not private.is_admin(auth.uid()) then raise exception 'Administrator access required'; end if;
  select * into v_revision from public.listings where id=p_revision_id for update;
  if v_revision.id is null or v_revision.revision_of_listing_id is null then raise exception 'Listing revision not found'; end if;
  if v_revision.status<>'pending_review' then raise exception 'Only a pending revision can be approved'; end if;
  select * into v_source from public.listings where id=v_revision.revision_of_listing_id for update;
  if v_source.id is null then raise exception 'Live listing not found'; end if;
  if v_source.status not in ('published','paused') then raise exception 'The live listing must be published or paused before applying its revision'; end if;

  -- Capacity reductions/removals may not invalidate already held/booked/external rooms.
  if exists(
    select 1
    from public.accommodation_rooms src
    left join public.accommodation_rooms rev on rev.listing_id=v_revision.id and rev.revision_source_room_id=src.id
    where src.listing_id=v_source.id
      and exists(
        select 1 from public.room_availability ra
        where ra.room_id=src.id and ra.available_date>=private.maldives_today()
          and (ra.held_quantity+ra.booked_quantity+ra.external_booked_quantity) > coalesce(case when rev.id is null or not rev.is_active then 0 else rev.quantity end,0)
      )
  ) then
    raise exception 'This revision reduces or removes a room below already held/booked/external inventory. Resolve those reservations or keep enough room capacity.';
  end if;

  perform set_config('app.listing_revision_apply','true',true);

  update public.listings s set
    title=r.title,category=r.category,island=r.island,summary=r.summary,description=r.description,price=r.price,currency=r.currency,
    price_unit=r.price_unit,start_time=r.start_time,end_time=r.end_time,max_capacity=r.max_capacity,available_spaces=r.available_spaces,
    included_items=r.included_items,excluded_items=r.excluded_items,meeting_point=r.meeting_point,requirements=r.requirements,
    cancellation_information=r.cancellation_information,cover_image_path=r.cover_image_path,property_type=r.property_type,room_type=r.room_type,
    maximum_guests=r.maximum_guests,number_of_rooms=r.number_of_rooms,amenities=r.amenities,check_in_time=r.check_in_time,
    check_out_time=r.check_out_time,price_per_night=r.price_per_night,latitude=r.latitude,longitude=r.longitude,child_price=r.child_price,
    taxes_amount=r.taxes_amount,fees_amount=r.fees_amount,price_unit_confirmed=r.price_unit_confirmed,group_capacity=r.group_capacity,
    activity_type_slugs=r.activity_type_slugs,listing_kind=r.listing_kind,pricing_mode=r.pricing_mode,
    service_duration_minutes=r.service_duration_minutes,service_operating_days=r.service_operating_days,
    service_minimum_guests=r.service_minimum_guests,service_pickup_mode=r.service_pickup_mode,service_pickup_notes=r.service_pickup_notes,
    review_note=null,reviewed_by=auth.uid(),reviewed_at=now(),updated_at=now()
  from public.listings r where s.id=v_source.id and r.id=v_revision.id;

  -- Move listing gallery from revision to live listing.
  delete from public.listing_images where listing_id=v_source.id;
  update public.listing_images set listing_id=v_source.id where listing_id=v_revision.id;

  -- Replace one-row listing child records.
  delete from public.listing_policies where listing_id=v_source.id;
  update public.listing_policies set listing_id=v_source.id where listing_id=v_revision.id;

  delete from public.listing_package_details where listing_id=v_source.id;
  update public.listing_package_details set listing_id=v_source.id where listing_id=v_revision.id;

  delete from public.transfer_route_details where listing_id=v_source.id;
  update public.transfer_route_details set listing_id=v_source.id where listing_id=v_revision.id;

  delete from public.package_transfer_options where listing_id=v_source.id;
  update public.package_transfer_options set listing_id=v_source.id where listing_id=v_revision.id;

  delete from public.listing_service_pickup_locations where listing_id=v_source.id;
  update public.listing_service_pickup_locations set listing_id=v_source.id where listing_id=v_revision.id;

  -- Component pricing is snapshotted on bookings, so the approved revision can replace the live component set atomically.
  delete from public.listing_price_components where listing_id=v_source.id;
  update public.listing_price_components
    set listing_id=v_source.id,revision_source_component_id=null
  where listing_id=v_revision.id;

  -- Existing rooms keep their IDs so inventory and bookings remain valid.
  update public.accommodation_rooms src set
    name=rev.name,description=rev.description,maximum_guests=rev.maximum_guests,adult_capacity=rev.adult_capacity,
    child_capacity=rev.child_capacity,bed_configuration=rev.bed_configuration,room_size_sqm=rev.room_size_sqm,
    view_type=rev.view_type,quantity=rev.quantity,base_price=rev.base_price,currency=rev.currency,amenities=rev.amenities,
    is_active=rev.is_active,sort_order=rev.sort_order,updated_at=now()
  from public.accommodation_rooms rev
  where src.id=rev.revision_source_room_id and src.listing_id=v_source.id and rev.listing_id=v_revision.id;

  -- Rooms removed from the revision are deactivated rather than deleted, preserving historical/FK references.
  update public.accommodation_rooms src set is_active=false,updated_at=now()
  where src.listing_id=v_source.id
    and not exists(select 1 from public.accommodation_rooms rev where rev.listing_id=v_revision.id and rev.revision_source_room_id=src.id);

  -- Move revised room images onto the stable live room IDs.
  delete from public.room_images img
  using public.accommodation_rooms src
  where img.room_id=src.id and src.listing_id=v_source.id;

  update public.room_images img set room_id=rev.revision_source_room_id
  from public.accommodation_rooms rev
  where img.room_id=rev.id and rev.listing_id=v_revision.id and rev.revision_source_room_id is not null;

  -- Update stable rate-plan IDs from mapped revision rate plans.
  update public.room_rate_plans src set
    name=rev.name,nightly_price=rev.nightly_price,meal_plan=rev.meal_plan,free_cancellation=rev.free_cancellation,
    cancellation_deadline_hours=rev.cancellation_deadline_hours,is_refundable=rev.is_refundable,is_active=rev.is_active,
    sort_order=rev.sort_order,pricing_mode=rev.pricing_mode,adjustment_value=rev.adjustment_value,cancellation_type=rev.cancellation_type,
    cancellation_penalty=rev.cancellation_penalty,meal_plan_code=rev.meal_plan_code,benefits=rev.benefits,
    minimum_stay=rev.minimum_stay,maximum_stay=rev.maximum_stay,min_advance_hours=rev.min_advance_hours,
    max_advance_days=rev.max_advance_days,occupancy_pricing=rev.occupancy_pricing,updated_at=now()
  from public.room_rate_plans rev
  join public.accommodation_rooms rr on rr.id=rev.room_id and rr.listing_id=v_revision.id
  where src.id=rev.revision_source_rate_plan_id;

  -- Deactivate source rate plans omitted by the revision.
  update public.room_rate_plans src set is_active=false,updated_at=now()
  where exists(select 1 from public.accommodation_rooms room where room.id=src.room_id and room.listing_id=v_source.id)
    and not exists(
      select 1 from public.room_rate_plans rev
      join public.accommodation_rooms rr on rr.id=rev.room_id and rr.listing_id=v_revision.id
      where rev.revision_source_rate_plan_id=src.id
    );

  -- Map parent links for stable plans while clone rows still exist.
  update public.room_rate_plans src set parent_rate_plan_id=
    case when rev.parent_rate_plan_id is null then null else coalesce(parent_rev.revision_source_rate_plan_id,parent_rev.id) end
  from public.room_rate_plans rev
  left join public.room_rate_plans parent_rev on parent_rev.id=rev.parent_rate_plan_id
  join public.accommodation_rooms rr on rr.id=rev.room_id and rr.listing_id=v_revision.id
  where src.id=rev.revision_source_rate_plan_id;

  -- New revision rate plans keep their IDs; map them to stable/new target rooms and parent plans.
  update public.room_rate_plans rev set parent_rate_plan_id=coalesce(parent_rev.revision_source_rate_plan_id,parent_rev.id)
  from public.room_rate_plans parent_rev
  where rev.revision_source_rate_plan_id is null
    and rev.parent_rate_plan_id=parent_rev.id
    and exists(select 1 from public.accommodation_rooms rr where rr.id=rev.room_id and rr.listing_id=v_revision.id);

  update public.room_rate_plans rev set
    room_id=coalesce(rr.revision_source_room_id,rr.id),revision_source_rate_plan_id=null
  from public.accommodation_rooms rr
  where rev.room_id=rr.id and rr.listing_id=v_revision.id and rev.revision_source_rate_plan_id is null;

  -- Clone rate-plan rows that mapped to stable plans have been merged and can now be removed.
  delete from public.room_rate_plans rev
  using public.accommodation_rooms rr
  where rev.room_id=rr.id and rr.listing_id=v_revision.id and rev.revision_source_rate_plan_id is not null;

  -- New rooms keep their revision IDs and become live rooms. Mapped clone rooms are removed after images/rates are merged.
  update public.accommodation_rooms set listing_id=v_source.id,revision_source_room_id=null
  where listing_id=v_revision.id and revision_source_room_id is null;

  delete from public.accommodation_rooms where listing_id=v_revision.id and revision_source_room_id is not null;

  -- Bring live room inventory totals in line with approved room quantities without reducing below committed demand.
  for v_room in select id,quantity from public.accommodation_rooms where listing_id=v_source.id loop
    update public.room_availability
      set total_quantity=v_room.quantity,
          sellable_quantity=least(sellable_quantity,v_room.quantity),
          updated_at=now()
    where room_id=v_room.id and available_date>=private.maldives_today();
    for v_date in select available_date from public.room_availability where room_id=v_room.id and available_date>=private.maldives_today() loop
      perform private.recalculate_room_inventory(v_room.id,v_date);
    end loop;
  end loop;

  select owner_id into v_owner from public.businesses where id=v_source.business_id;

  insert into public.review_history(target_type,target_id,previous_status,new_status,note,reviewed_by)
  values ('listing',v_source.id,v_source.status::text,v_source.status::text,
          coalesce(nullif(trim(p_note),''),'Published revision approved'),auth.uid());

  delete from public.listings where id=v_revision.id;

  perform private.create_operator_notification(
    v_owner,v_source.business_id,'listing_published','Listing revision approved',
    'Your approved changes to '||v_source.title||' are now live.',null,v_source.id,null,
    'operator-content.html?listing='||v_source.id::text
  );

  select * into v_source from public.listings where id=v_source.id;
  return v_source;
end;
$$;

-- Date-only change to public.operator_update_external_accommodation_booking (latest: 20260825104633_operator_v2_audit_hardening.sql).
create or replace function public.operator_update_external_accommodation_booking(
  p_booking_id uuid,p_room_id uuid,p_source text,p_check_in_date date,p_check_out_date date,p_rooms integer,
  p_external_reference text default null,p_guest_name text default null,p_notes text default null
)
returns public.external_accommodation_bookings
language plpgsql security definer set search_path=''
as $$
declare
  v_booking public.external_accommodation_bookings;v_room public.accommodation_rooms;v_listing public.listings;
  v_day date;v_row public.room_availability;v_result public.external_accommodation_bookings;
  v_old_start date;v_old_end date;v_old_room uuid;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into v_booking from public.external_accommodation_bookings where id=p_booking_id for update;
  if v_booking.id is null then raise exception 'External booking not found'; end if;
  if v_booking.status<>'active' then raise exception 'Only active external bookings can be edited'; end if;
  if not private.has_business_permission(v_booking.business_id,'reservations',auth.uid()) then raise exception 'External booking access denied'; end if;
  if p_source not in ('booking_com','agoda','direct','walk_in','other') then raise exception 'Choose a valid booking source'; end if;
  if p_check_in_date is null or p_check_out_date is null or p_check_out_date<=p_check_in_date then raise exception 'Check-out must be after check-in'; end if;
  if p_check_in_date<private.maldives_today() then raise exception 'External bookings can only be changed to current or future stays'; end if;
  if coalesce(p_rooms,0)<1 then raise exception 'Rooms booked must be at least 1'; end if;
  select * into v_room from public.accommodation_rooms where id=p_room_id and is_active;
  if v_room.id is null then raise exception 'Room type not found'; end if;
  if p_rooms>v_room.quantity then raise exception 'Rooms booked exceed this room type quantity'; end if;
  select * into v_listing from public.listings where id=v_room.listing_id and category='accommodation';
  if v_listing.id is null or v_listing.business_id<>v_booking.business_id then raise exception 'Choose a room from the same business'; end if;
  if nullif(trim(coalesce(p_external_reference,'')),'') is not null and exists(
    select 1 from public.external_accommodation_bookings x
    where x.business_id=v_booking.business_id and x.id<>v_booking.id and x.source=p_source
      and lower(x.external_reference)=lower(trim(p_external_reference)) and x.status='active'
  ) then raise exception 'This external booking reference is already recorded'; end if;

  v_old_start:=v_booking.check_in_date;v_old_end:=v_booking.check_out_date;v_old_room:=v_booking.room_id;
  update public.external_accommodation_bookings set status='cancelled',updated_at=now() where id=v_booking.id;
  for v_day in select generate_series(v_old_start,v_old_end-1,interval '1 day')::date loop perform private.recalculate_room_inventory(v_old_room,v_day); end loop;
  for v_day in select generate_series(p_check_in_date,p_check_out_date-1,interval '1 day')::date loop
    v_row:=private.recalculate_room_inventory(p_room_id,v_day);
    if v_row.is_blocked or v_row.stop_sell or v_row.available_quantity<p_rooms then raise exception 'Not enough room inventory is available for the full updated stay'; end if;
  end loop;
  update public.external_accommodation_bookings
  set listing_id=v_listing.id,room_id=p_room_id,source=p_source,
      external_reference=nullif(trim(coalesce(p_external_reference,'')),''),guest_name=nullif(trim(coalesce(p_guest_name,'')),''),
      check_in_date=p_check_in_date,check_out_date=p_check_out_date,rooms_booked=p_rooms,notes=nullif(trim(coalesce(p_notes,'')),''),
      status='active',cancelled_at=null,updated_at=now()
  where id=v_booking.id returning * into v_result;
  for v_day in select generate_series(least(v_old_start,p_check_in_date),greatest(v_old_end,p_check_out_date)-1,interval '1 day')::date loop
    if v_old_room=p_room_id then perform private.recalculate_room_inventory(p_room_id,v_day);
    else
      if v_day>=v_old_start and v_day<v_old_end then perform private.recalculate_room_inventory(v_old_room,v_day); end if;
      if v_day>=p_check_in_date and v_day<p_check_out_date then perform private.recalculate_room_inventory(p_room_id,v_day); end if;
    end if;
  end loop;
  perform private.log_inventory_movement(v_booking.business_id,v_listing.id,p_room_id,null,null,v_result.id,'external_booking_updated',0,null,p_source||coalesce(' · '||nullif(trim(coalesce(p_external_reference,'')),''),''));
  return v_result;
end;
$$;

-- Date-only change to public.operator_set_schedule_rule_state (latest: 20261229062429_external_transport_booking_inventory.sql).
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
  v_until:=least(coalesce(v_rule.valid_until,private.maldives_today()+365),private.maldives_today()+365);
  if p_active then
    if greatest(private.maldives_today(),v_rule.valid_from)<=v_until then perform public.operator_generate_listing_schedule(v_rule.listing_id,greatest(private.maldives_today(),v_rule.valid_from),v_until); end if;
  else
    for v_av in select * from public.availability where schedule_rule_id=p_rule_id and available_date>=private.maldives_today() for update loop
      update public.availability set stop_sell=true,is_blocked=true,remaining_spaces=0,updated_at=now() where id=v_av.id;perform private.recalculate_availability_inventory(v_av.id);
    end loop;
  end if;
  return v_rule;
end;
$function$;

-- Date-only change to public.operator_delete_schedule_rule (latest: 20261229062429_external_transport_booking_inventory.sql).
CREATE OR REPLACE FUNCTION public.operator_delete_schedule_rule(p_rule_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_rule public.listing_schedule_rules; v_av public.availability;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into v_rule from public.listing_schedule_rules where id=p_rule_id for update;
  if v_rule.id is null then return false; end if;
  if not private.has_business_permission((select business_id from public.listings where id=v_rule.listing_id),'calendar',auth.uid()) then raise exception 'Schedule access denied'; end if;
  for v_av in select * from public.availability where schedule_rule_id=p_rule_id and available_date>=private.maldives_today() for update loop
    update public.availability set stop_sell=true,is_blocked=true,remaining_spaces=0,updated_at=now() where id=v_av.id;perform private.recalculate_availability_inventory(v_av.id);
  end loop;
  delete from public.listing_schedule_rules where id=p_rule_id;return true;
end;
$function$;

-- Date-only change to public.operator_upsert_schedule_exception (latest: 20261229061904_operator_departure_booking_guards.sql).
CREATE OR REPLACE FUNCTION public.operator_upsert_schedule_exception(p_listing_id uuid, p_available_date date, p_start_time time without time zone, p_is_cancelled boolean DEFAULT false, p_override_start_time time without time zone DEFAULT NULL::time without time zone, p_override_end_time time without time zone DEFAULT NULL::time without time zone, p_override_capacity integer DEFAULT NULL::integer, p_note text DEFAULT NULL::text)
 RETURNS listing_schedule_exceptions
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_listing public.listings; v_result public.listing_schedule_exceptions;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_available_date is null or p_available_date<private.maldives_today() then raise exception 'Choose today or a future date'; end if;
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

-- Date-only change to public.operator_delete_schedule_exception (latest: 20261229061904_operator_departure_booking_guards.sql).
CREATE OR REPLACE FUNCTION public.operator_delete_schedule_exception(p_listing_id uuid, p_available_date date, p_start_time time without time zone)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_business uuid;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_available_date is null or p_available_date<private.maldives_today() then raise exception 'Choose today or a future date'; end if;
  select business_id into v_business from public.listings where id=p_listing_id;
  if v_business is null then raise exception 'Listing not found'; end if;
  if not private.has_business_permission(v_business,'calendar',auth.uid()) then raise exception 'Schedule access denied'; end if;
  delete from public.listing_schedule_exceptions where listing_id=p_listing_id and available_date=p_available_date and start_time=p_start_time;
  perform public.operator_generate_listing_schedule(p_listing_id,p_available_date,p_available_date);return true;
end;
$function$;

-- Date-only change to public.operator_create_external_transport_booking (latest: 20261229062429_external_transport_booking_inventory.sql).
create or replace function public.operator_create_external_transport_booking(p_departure_id uuid,p_request_id uuid,p_source text,p_guest_name text,p_seats integer,p_reference text default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_slot public.availability; v_listing public.listings; v_existing public.external_transport_bookings; v_id uuid; v_reference text;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_request_id is null or p_seats is null or p_seats<1 or p_guest_name is null or length(trim(p_guest_name)) not between 1 and 160 or p_source is null or p_source not in ('direct','walk_in','agent','other') then raise exception 'Enter a valid source, lead passenger and seat count'; end if;
 -- Authorize before taking the inventory lock; lock the same row as marketplace holds.
 select l.* into v_listing from public.listings l join public.availability a on a.listing_id=l.id where a.id=p_departure_id and l.category='transfer';
 if v_listing.id is null or not private.has_business_permission(v_listing.business_id,'reservations',auth.uid()) then raise exception 'Departure access denied'; end if;
 v_slot:=private.recalculate_availability_inventory(p_departure_id);
 v_reference:=nullif(trim(coalesce(p_reference,'')),'');
 select * into v_existing from public.external_transport_bookings where id=p_request_id;
 if v_existing.id is not null then
   if v_existing.business_id=v_listing.business_id and v_existing.availability_id=p_departure_id and v_existing.source=p_source and v_existing.guest_name=trim(p_guest_name) and v_existing.seats=p_seats and v_existing.reference is not distinct from v_reference and v_existing.status='active' then return v_existing.id; end if;
   raise exception 'Booking request already used';
 end if;
 if v_slot.available_date < private.maldives_today() then raise exception 'Choose a current or future departure'; end if;
 if v_slot.is_blocked or v_slot.stop_sell then raise exception 'Departure is closed to new bookings'; end if;
 if v_slot.remaining_spaces < p_seats then raise exception 'Not enough remaining seats'; end if;
 insert into public.external_transport_bookings(id,business_id,availability_id,source,guest_name,reference,seats) values(p_request_id,v_listing.business_id,p_departure_id,p_source,trim(p_guest_name),v_reference,p_seats) returning id into v_id;
 perform private.recalculate_availability_inventory(p_departure_id);
 return v_id;
end;
$$;

-- Preserve public view security flags and shape (20261231134221_quarantine_qa_businesses_from_public_catalogue.sql).
CREATE OR REPLACE VIEW public.public_availability WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT a.id,
    a.listing_id,
    a.available_date,
    a.start_time,
    a.end_time,
    a.max_capacity,
    a.remaining_spaces,
    a.sellable_capacity,
    a.minimum_stay,
    a.maximum_stay,
    a.min_advance_hours,
    a.max_advance_days,
    a.closed_to_arrival,
    a.closed_to_departure
   FROM ((availability a
     JOIN listings l ON ((l.id = a.listing_id)))
     JOIN businesses b ON ((b.id = l.business_id)))
  WHERE ((a.available_date >= private.maldives_today()) AND (NOT a.is_blocked) AND (NOT a.stop_sell) AND (l.status = 'published'::listing_status) AND l.is_active AND (b.status = 'verified'::business_status) AND b.is_active)
) catalogue
WHERE private.is_public_listing(catalogue.listing_id);

-- Preserve public view security flags and shape (20261231134221_quarantine_qa_businesses_from_public_catalogue.sql).
CREATE OR REPLACE VIEW public.public_room_availability WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT id,
    room_id,
    available_date,
    total_quantity,
    available_quantity,
    price_override,
    sellable_quantity,
    booked_quantity,
    external_booked_quantity,
    held_quantity,
    minimum_stay,
    maximum_stay,
    min_advance_hours,
    max_advance_days,
    closed_to_arrival,
    closed_to_departure
   FROM room_availability
  WHERE ((available_date >= private.maldives_today()) AND (NOT is_blocked) AND (NOT stop_sell))
) catalogue
WHERE EXISTS (SELECT 1 FROM public.accommodation_rooms room WHERE room.id=catalogue.room_id AND private.is_public_listing(room.listing_id));

-- Preserve public view security flags and shape (20261231134221_quarantine_qa_businesses_from_public_catalogue.sql).
CREATE OR REPLACE VIEW public.public_promotions WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT id,
    listing_id,
    name,
    description,
    discount_type,
    discount_value,
    valid_from,
    valid_until,
    minimum_nights,
    promotion_kind,
    booking_from,
    booking_until,
    applies_to_rate_plan_id,
    minimum_lead_days,
    maximum_lead_days,
    days_of_week,
    stacking_mode,
    priority
   FROM promotions
  WHERE (is_active AND (valid_until >= private.maldives_today()) AND ((booking_from IS NULL) OR (private.maldives_today() >= booking_from)) AND ((booking_until IS NULL) OR (private.maldives_today() <= booking_until)))
) catalogue
WHERE private.is_public_listing(catalogue.listing_id);

ALTER POLICY "visit_baa_authenticated_select" ON public."availability" TO "authenticated"
  USING ((( SELECT private.has_listing_permission(availability.listing_id, 'calendar'::text) AS has_listing_permission)) OR (((available_date >= private.maldives_today()) AND (NOT is_blocked) AND ( SELECT private.is_public_listing(availability.listing_id) AS is_public_listing))) OR ((( SELECT private.owns_verified_listing(availability.listing_id) AS owns_verified_listing) OR ( SELECT private.is_admin() AS is_admin))));

ALTER POLICY "visit_baa_anon_select" ON public."availability" TO "anon"
  USING ((((available_date >= private.maldives_today()) AND (NOT is_blocked) AND ( SELECT private.is_public_listing(availability.listing_id) AS is_public_listing))));

ALTER POLICY "visit_baa_authenticated_select" ON public."promotions" TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))) OR ((is_active AND ((private.maldives_today() >= valid_from) AND (private.maldives_today() <= valid_until)) AND ( SELECT private.is_public_listing(promotions.listing_id) AS is_public_listing))));

ALTER POLICY "visit_baa_anon_select" ON public."promotions" TO "anon"
  USING (((is_active AND ((private.maldives_today() >= valid_from) AND (private.maldives_today() <= valid_until)) AND ( SELECT private.is_public_listing(promotions.listing_id) AS is_public_listing))));

ALTER POLICY "visit_baa_authenticated_select" ON public."room_availability" TO "authenticated"
  USING (((( SELECT private.has_room_permission(room_availability.room_id, 'calendar'::text) AS has_room_permission) OR ( SELECT private.is_admin() AS is_admin))) OR (((available_date >= private.maldives_today()) AND (NOT is_blocked) AND (EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_availability.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing)))))));

ALTER POLICY "visit_baa_anon_select" ON public."room_availability" TO "anon"
  USING ((((available_date >= private.maldives_today()) AND (NOT is_blocked) AND (EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_availability.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing)))))));

-- Civil-date defaults (no backfill of historical data).
alter table public.listing_schedule_rules alter column valid_from set default private.maldives_today();
alter table public.listing_views alter column viewed_on set default private.maldives_today();
