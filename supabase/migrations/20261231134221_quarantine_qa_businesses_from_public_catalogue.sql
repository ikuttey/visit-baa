-- Keep dedicated QA fixtures usable by their operators and administrators, but never expose
-- them in public catalogues or create an actual traveler reservation for a hidden fixture.
-- The marker is stored outside the exposed API and persists even if a fixture changes its name.
SET LOCAL lock_timeout = '5s';
SET LOCAL search_path = public, pg_catalog;
CREATE TABLE private.qa_business_visibility (
  business_id uuid PRIMARY KEY REFERENCES public.businesses(id) ON DELETE CASCADE,
  is_hidden boolean NOT NULL DEFAULT true
);
ALTER TABLE private.qa_business_visibility ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.qa_business_visibility FROM PUBLIC, anon, authenticated;
INSERT INTO private.qa_business_visibility (business_id)
SELECT id FROM public.businesses WHERE business_name LIKE 'Visit Baa QA%';

CREATE FUNCTION private.mark_qa_business_fixture() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $mark$
BEGIN
  IF NEW.business_name LIKE 'Visit Baa QA%' THEN
    INSERT INTO private.qa_business_visibility (business_id) VALUES (NEW.id)
    ON CONFLICT (business_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$mark$;
REVOKE ALL ON FUNCTION private.mark_qa_business_fixture() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER businesses_mark_qa_fixture AFTER INSERT OR UPDATE OF business_name ON public.businesses
FOR EACH ROW EXECUTE FUNCTION private.mark_qa_business_fixture();

CREATE OR REPLACE FUNCTION private.is_public_business(p_business_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1 from public.businesses b
    where b.id = p_business_id and b.status = 'verified' and b.is_active
      and not exists (select 1 from private.qa_business_visibility qa where qa.business_id=b.id and qa.is_hidden)
  );
$function$;

CREATE OR REPLACE FUNCTION private.is_public_listing(p_listing_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1
    from public.listings l
    join public.businesses b on b.id = l.business_id
    where l.id = p_listing_id
      and l.status = 'published'
      and l.is_active
      and b.status = 'verified'
      and b.is_active
      and private.is_public_business(b.id)
  );
$function$;

CREATE OR REPLACE FUNCTION private.public_business_contact(p_business_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce((
    select case when private.is_public_business(b.id) and b.public_contact then
      jsonb_build_object('email',b.email,'phone',b.phone,'website_url',b.website_url,'business_address',b.business_address)
    else '{}'::jsonb end
    from public.businesses b where b.id=p_business_id
  ), '{}'::jsonb);
$function$;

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

  if p_requested_date is null or p_requested_date<current_date then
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
          if v_max_advance is not null and (p_requested_date-current_date)>v_max_advance then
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
            and (p_requested_date-current_date)>v_slot.max_advance_days then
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
        and (p_requested_date-current_date)>v_slot.max_advance_days then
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

-- Separate public eligibility from owner/admin privileges in the underlying table.
ALTER POLICY visit_baa_anon_select ON public.businesses
 USING (private.is_public_business(id));
ALTER POLICY visit_baa_authenticated_select ON public.businesses
 USING ((owner_id = (SELECT auth.uid())) OR (SELECT private.is_admin()) OR private.is_public_business(id));

CREATE OR REPLACE VIEW public.public_accommodation_rooms WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT id,
    listing_id,
    name,
    description,
    maximum_guests,
    adult_capacity,
    child_capacity,
    bed_configuration,
    room_size_sqm,
    view_type,
    quantity,
    base_price,
    currency,
    amenities,
    sort_order
   FROM accommodation_rooms
  WHERE is_active
) catalogue
WHERE private.is_public_listing(catalogue.listing_id);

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
  WHERE ((a.available_date >= CURRENT_DATE) AND (NOT a.is_blocked) AND (NOT a.stop_sell) AND (l.status = 'published'::listing_status) AND l.is_active AND (b.status = 'verified'::business_status) AND b.is_active)
) catalogue
WHERE private.is_public_listing(catalogue.listing_id);

CREATE OR REPLACE VIEW public.public_businesses WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT b.id,
    b.business_name,
    b.category,
    b.island,
    b.description,
    b.logo_path,
    (c.contact ->> 'email'::text) AS contact_email,
    (c.contact ->> 'phone'::text) AS contact_phone,
    (c.contact ->> 'website_url'::text) AS website_url,
    (c.contact ->> 'business_address'::text) AS business_address,
    b.updated_at,
    b.latitude,
    b.longitude,
    true AS is_verified,
    COALESCE(s.service_category_slugs, '{}'::text[]) AS service_category_slugs,
    COALESCE(s.service_category_names, '{}'::text[]) AS service_category_names
   FROM ((businesses b
     CROSS JOIN LATERAL ( SELECT private.public_business_contact(b.id) AS contact) c)
     LEFT JOIN LATERAL ( SELECT array_agg(sc.slug ORDER BY sc.sort_order, sc.name) AS service_category_slugs,
            array_agg(sc.name ORDER BY sc.sort_order, sc.name) AS service_category_names
           FROM (business_service_categories bsc
             JOIN service_categories sc ON ((sc.id = bsc.service_category_id)))
          WHERE ((bsc.business_id = b.id) AND sc.is_active)) s ON (true))
  WHERE ((b.status = 'verified'::business_status) AND b.is_active)
) catalogue
WHERE private.is_public_business(catalogue.id);

CREATE OR REPLACE VIEW public.public_listing_policies WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT listing_id,
    cancellation_type,
    cancellation_deadline_hours,
    cancellation_penalty,
    check_in_from,
    check_in_until,
    check_out_from,
    check_out_until,
    children_allowed,
    minimum_child_age,
    child_pricing_notes,
    pets_policy,
    smoking_policy,
    payment_condition,
    updated_at,
    deposit_percentage,
    booking_hold_hours
   FROM listing_policies
) catalogue
WHERE private.is_public_listing(catalogue.listing_id);

CREATE OR REPLACE VIEW public.public_listings WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT l.id,
    l.business_id,
    b.business_name,
    b.logo_path AS business_logo_path,
    l.title,
    l.category,
    l.island,
    l.summary,
    l.description,
    l.price,
    l.currency,
    l.price_unit,
    l.start_time,
    l.end_time,
    l.max_capacity,
    l.available_spaces,
    l.included_items,
    l.excluded_items,
    l.meeting_point,
    l.requirements,
    l.cancellation_information,
    l.cover_image_path,
    l.property_type,
    l.room_type,
    l.maximum_guests,
    l.number_of_rooms,
    l.amenities,
    l.check_in_time,
    l.check_out_time,
    l.price_per_night,
    (c.contact ->> 'email'::text) AS contact_email,
    (c.contact ->> 'phone'::text) AS contact_phone,
    (c.contact ->> 'website_url'::text) AS website_url,
    l.updated_at,
    COALESCE(l.latitude, b.latitude) AS latitude,
    COALESCE(l.longitude, b.longitude) AS longitude,
    l.child_price,
    l.taxes_amount,
    l.fees_amount,
    true AS is_verified,
    l.price_unit_confirmed,
    l.group_capacity,
    l.activity_type_slugs,
    l.listing_kind,
    (l.listing_kind = 'excursion_package'::text) AS is_package,
    COALESCE(l.service_duration_minutes, pd.duration_minutes) AS duration_minutes,
        CASE
            WHEN (l.listing_kind = 'excursion_package'::text) THEN pd.operating_days
            ELSE l.service_operating_days
        END AS operating_days,
        CASE
            WHEN (l.listing_kind = 'excursion_package'::text) THEN pd.minimum_guests
            ELSE l.service_minimum_guests
        END AS package_minimum_guests,
        CASE
            WHEN (l.listing_kind = 'excursion_package'::text) THEN pd.maximum_guests
            ELSE l.max_capacity
        END AS package_maximum_guests,
    pd.infant_policy,
    pd.shared_trip_price,
    pd.private_trip_price,
    pd.equipment_included,
    pd.meal_included,
    pd.drinking_water_included,
    COALESCE(pd.pickup_mode, l.service_pickup_mode) AS pickup_mode,
    COALESCE(pd.pickup_notes, l.service_pickup_notes) AS pickup_notes,
    pd.airport_pickup,
    pd.dropoff_mode,
    pd.dropoff_notes,
    pd.booking_lead_hours,
    COALESCE(bs.service_category_slugs, '{}'::text[]) AS provider_service_category_slugs,
    COALESCE(pt.transfer_options, '[]'::jsonb) AS package_transfer_options,
    lower(concat_ws(' '::text, b.business_name, l.title, (l.island)::text, (l.category)::text, l.summary, array_to_string(l.activity_type_slugs, ' '::text), array_to_string(bs.service_category_slugs, ' '::text))) AS search_text,
    l.pricing_mode,
    COALESCE(pc.price_components, '[]'::jsonb) AS price_components,
    ARRAY( SELECT DISTINCT locations.pickup_name
           FROM unnest((COALESCE(pt.pickup_locations, '{}'::text[]) || COALESCE(sl.pickup_locations, '{}'::text[]))) locations(pickup_name)
          ORDER BY locations.pickup_name) AS pickup_location_names,
    COALESCE(sl.pickup_options, '[]'::jsonb) AS service_pickup_locations
   FROM (((((((listings l
     JOIN businesses b ON ((b.id = l.business_id)))
     CROSS JOIN LATERAL ( SELECT private.public_business_contact(b.id) AS contact) c)
     LEFT JOIN listing_package_details pd ON ((pd.listing_id = l.id)))
     LEFT JOIN LATERAL ( SELECT array_agg(sc.slug ORDER BY sc.sort_order, sc.name) AS service_category_slugs
           FROM (business_service_categories bsc
             JOIN service_categories sc ON ((sc.id = bsc.service_category_id)))
          WHERE ((bsc.business_id = b.id) AND sc.is_active)) bs ON (true))
     LEFT JOIN LATERAL ( SELECT jsonb_agg(jsonb_build_object('direction', pto.direction, 'location_id', pto.location_id, 'location', tl.name, 'availability', pto.availability, 'fee', pto.fee, 'currency', pto.currency, 'notes', pto.notes) ORDER BY pto.direction, tl.sort_order, tl.name) AS transfer_options,
            array_agg(tl.name ORDER BY tl.sort_order, tl.name) FILTER (WHERE ((pto.direction = 'pickup'::text) AND (pto.availability <> 'not_available'::text))) AS pickup_locations
           FROM (package_transfer_options pto
             JOIN transport_locations tl ON ((tl.id = pto.location_id)))
          WHERE (pto.listing_id = l.id)) pt ON (true))
     LEFT JOIN LATERAL ( SELECT jsonb_agg(jsonb_build_object('id', component.id, 'component_type', component.component_type, 'name', component.name, 'charge_status', component.charge_status, 'amount', component.amount, 'currency', component.currency, 'price_unit', component.price_unit, 'group_capacity', component.group_capacity, 'customer_description', component.customer_description, 'sort_order', component.sort_order, 'tiers', COALESCE(( SELECT jsonb_agg(jsonb_build_object('id', tier.id, 'minimum_guests', tier.minimum_guests, 'maximum_guests', tier.maximum_guests, 'amount', tier.amount, 'calculation_kind', tier.calculation_kind, 'sort_order', tier.sort_order) ORDER BY tier.sort_order, tier.minimum_guests) AS jsonb_agg
                   FROM listing_price_tiers tier
                  WHERE (tier.component_id = component.id)), '[]'::jsonb)) ORDER BY component.sort_order, component.name) AS price_components
           FROM listing_price_components component
          WHERE ((component.listing_id = l.id) AND component.is_active)) pc ON (true))
     LEFT JOIN LATERAL ( SELECT array_agg(tl.name ORDER BY location.sort_order, tl.name) AS pickup_locations,
            jsonb_agg(jsonb_build_object('location_id', location.location_id, 'location', tl.name) ORDER BY location.sort_order, tl.name) AS pickup_options
           FROM (listing_service_pickup_locations location
             JOIN transport_locations tl ON ((tl.id = location.location_id)))
          WHERE (location.listing_id = l.id)) sl ON (true))
  WHERE ((l.status = 'published'::listing_status) AND l.is_active AND (b.status = 'verified'::business_status) AND b.is_active AND (EXISTS ( SELECT 1
           FROM (business_service_categories eligible
             JOIN service_categories sc ON (((sc.id = eligible.service_category_id) AND sc.is_active)))
          WHERE ((eligible.business_id = l.business_id) AND (l.category = ANY (sc.listing_categories))))))
) catalogue
WHERE private.is_public_business(catalogue.business_id);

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
  WHERE (is_active AND (valid_until >= CURRENT_DATE) AND ((booking_from IS NULL) OR (CURRENT_DATE >= booking_from)) AND ((booking_until IS NULL) OR (CURRENT_DATE <= booking_until)))
) catalogue
WHERE private.is_public_listing(catalogue.listing_id);

CREATE OR REPLACE VIEW public.public_reviews WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT r.id,
    r.listing_id,
    r.display_name,
    r.overall_rating,
    r.cleanliness_rating,
    r.staff_rating,
    r.location_rating,
    r.comfort_rating,
    r.guide_rating,
    r.organization_rating,
    r.safety_rating,
    r.value_rating,
    r.title,
    r.body,
    r.created_at,
    rr.body AS operator_response,
    rr.created_at AS response_created_at
   FROM (reviews r
     LEFT JOIN review_responses rr ON ((rr.review_id = r.id)))
  WHERE (r.status = 'published'::text)
) catalogue
WHERE private.is_public_listing(catalogue.listing_id);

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
  WHERE ((available_date >= CURRENT_DATE) AND (NOT is_blocked) AND (NOT stop_sell))
) catalogue
WHERE EXISTS (SELECT 1 FROM public.accommodation_rooms room WHERE room.id=catalogue.room_id AND private.is_public_listing(room.listing_id));

CREATE OR REPLACE VIEW public.public_room_images WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT ri.id,
    ri.room_id,
    ri.storage_path,
    ri.caption,
    ri.sort_order
   FROM (room_images ri
     JOIN accommodation_rooms r ON ((r.id = ri.room_id)))
  WHERE r.is_active
) catalogue
WHERE EXISTS (SELECT 1 FROM public.accommodation_rooms room WHERE room.id=catalogue.room_id AND private.is_public_listing(room.listing_id));

CREATE OR REPLACE VIEW public.public_room_rate_plans WITH (security_invoker=true,security_barrier=true) AS
SELECT catalogue.* FROM (
SELECT id,
    room_id,
    name,
    nightly_price,
    meal_plan,
    free_cancellation,
    cancellation_deadline_hours,
    is_refundable,
    sort_order,
    pricing_mode,
    parent_rate_plan_id,
    adjustment_value,
    cancellation_type,
    cancellation_penalty,
    meal_plan_code,
    benefits,
    minimum_stay,
    maximum_stay,
    min_advance_hours,
    max_advance_days,
    occupancy_pricing
   FROM room_rate_plans
  WHERE is_active
) catalogue
WHERE EXISTS (SELECT 1 FROM public.accommodation_rooms room WHERE room.id=catalogue.room_id AND private.is_public_listing(room.listing_id));

