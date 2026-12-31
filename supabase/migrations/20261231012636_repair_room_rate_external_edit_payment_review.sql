-- Repair three live operator workflow defects. No existing records are rewritten.
CREATE OR REPLACE FUNCTION private.effective_room_rate(p_rate_plan_id uuid, p_room_id uuid, p_day date, p_party_size integer DEFAULT NULL::integer)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_room public.accommodation_rooms;
  v_plan public.room_rate_plans;
  v_parent public.room_rate_plans;
  v_calendar public.room_rate_calendar;
  v_price numeric;
  v_occ_key text;
  v_occ numeric;
  v_room_calendar_price numeric;
begin
  select * into v_room from public.accommodation_rooms where id=p_room_id;
  if v_room.id is null then raise exception 'Room type not found'; end if;

  if p_rate_plan_id is null then
    v_price := v_room.base_price;
  else
    select * into v_plan
    from public.room_rate_plans
    where id=p_rate_plan_id and room_id=p_room_id and is_active;

    if v_plan.id is null then raise exception 'Rate plan is not available'; end if;

    if v_plan.pricing_mode='fixed' then
      v_price := v_plan.nightly_price;
    else
      if v_plan.parent_rate_plan_id is not null then
        select * into v_parent
        from public.room_rate_plans
        where id=v_plan.parent_rate_plan_id
          and room_id=p_room_id
          and is_active;
      end if;
      v_price := coalesce(v_parent.nightly_price,v_room.base_price);
      if v_plan.pricing_mode='derived_percent' then
        v_price := round(v_price*(1+v_plan.adjustment_value/100),2);
      elsif v_plan.pricing_mode='derived_amount' then
        v_price := v_price+v_plan.adjustment_value;
      end if;
      v_price := greatest(0,v_price);
    end if;

    if p_party_size is not null and jsonb_typeof(v_plan.occupancy_pricing)='object' then
      v_occ_key := least(v_room.maximum_guests,greatest(1,p_party_size))::text;
      if v_plan.occupancy_pricing ? v_occ_key then
        begin
          v_occ := (v_plan.occupancy_pricing->>v_occ_key)::numeric;
          if v_occ>=0 then v_price:=v_occ; end if;
        exception when others then null;
        end;
      end if;
    end if;
  end if;

  select * into v_calendar
  from public.room_rate_calendar
  where room_id=p_room_id
    and rate_plan_id is not distinct from p_rate_plan_id
    and available_date=p_day;

  if v_calendar.id is not null and v_calendar.price_override is not null then
    v_price := v_calendar.price_override;
  else
    select * into v_calendar
    from public.room_rate_calendar
    where room_id=p_room_id
      and rate_plan_id is null
      and available_date=p_day;
    if v_calendar.id is not null and v_calendar.price_override is not null then
      v_price := v_calendar.price_override;
    end if;
  end if;

  -- The standard room calendar is written to room_availability by the operator RPC.
  -- Named rate plans retain their own daily overrides and pricing rules.
  if p_rate_plan_id is null then
    select price_override into v_room_calendar_price
    from public.room_availability
    where room_id=p_room_id and available_date=p_day;
    v_price:=coalesce(v_room_calendar_price,v_price);
  end if;

  return greatest(0,coalesce(v_price,v_room.base_price));
end;
$function$;
-- Permit the explicit audit event already emitted by the external booking edit RPC.
alter table public.inventory_ledger
  drop constraint inventory_ledger_movement_type_check,
  add constraint inventory_ledger_movement_type_check
  check (movement_type in ('hold_created','hold_released','hold_expired','hold_converted',
    'booking_cancelled','external_booking_created','external_booking_cancelled',
    'external_booking_updated','sellable_inventory_changed','manual_reconciliation'));

-- Serialize payment references against their booking and verify the actual traveler.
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
  if new.payment_date>current_date then raise exception 'Payment date cannot be in the future'; end if;
  if new.proof_path is not null and split_part(new.proof_path,'/',1)<>auth.uid()::text then raise exception 'Payment proof path is invalid'; end if;
  select coalesce(sum(amount),0) into v_existing from public.payment_references where booking_id=v_booking.id and status in ('submitted','confirmed');
  if v_existing+new.amount>v_booking.quoted_total then raise exception 'Payment references exceed the operator booking total'; end if;
  new.trip_id:=v_booking.trip_id;new.trip_item_id:=v_booking.trip_item_id;new.listing_id:=v_booking.listing_id;
  new.traveler_id:=v_booking.traveler_id;new.operator_id:=v_booking.operator_id;new.currency:=v_booking.quote_currency;
  new.status:='submitted';new.operator_note:=null;new.confirmed_at:=null;
  return new;
end;
$function$;

-- Validate all immutable fields by comparing the real row shape; never reference a
-- removed column. Use the same business permission checks as the reviewed RPC.
create or replace function private.protect_payment_reference_update()
returns trigger language plpgsql security definer set search_path to ''
as $function$
declare v_booking public.booking_enquiries; v_reserved numeric;
begin
  select * into v_booking from public.booking_enquiries where id=old.booking_id for update;
  if auth.uid() is null or v_booking.id is null or not
    (private.has_business_permission(v_booking.business_id,'finance',auth.uid()) or
     private.has_business_permission(v_booking.business_id,'reservations',auth.uid())) then
    raise exception 'Payment reference updates are not allowed for this account';
  end if;
  if (to_jsonb(new)-'status'-'operator_note'-'confirmed_at'-'updated_at') is distinct from
     (to_jsonb(old)-'status'-'operator_note'-'confirmed_at'-'updated_at') then
    raise exception 'Payment reference details cannot be changed';
  end if;
  if not ((old.status='submitted' and new.status in ('confirmed','rejected'))
      or (old.status='rejected' and new.status='confirmed')) then
    raise exception 'Invalid payment reference status transition';
  end if;
  if new.status='confirmed' then
    select coalesce(sum(amount),0) into v_reserved from public.payment_references
    where booking_id=old.booking_id and id<>old.id and status in ('submitted','confirmed');
    if v_booking.quoted_total is null or v_reserved+old.amount>v_booking.quoted_total then
      raise exception 'Payment references exceed the operator booking total';
    end if;
    new.confirmed_at:=now();
  else
    new.confirmed_at:=null;
  end if;
  return new;
end;
$function$;

-- Keep the second existing trigger in agreement, rather than letting its obsolete
-- owner-only check override authorized finance/reservations staff.
create or replace function private.protect_payment_reference()
returns trigger language plpgsql security definer set search_path to ''
as $function$
declare v_business_id uuid;
begin
  select business_id into v_business_id from public.booking_enquiries where id=old.booking_id;
  if auth.uid() is null or v_business_id is null or not
    (private.has_business_permission(v_business_id,'finance',auth.uid()) or
     private.has_business_permission(v_business_id,'reservations',auth.uid())) then
    raise exception 'Payment confirmation access denied';
  end if;
  if (to_jsonb(new)-'status'-'operator_note'-'confirmed_at'-'updated_at') is distinct from
     (to_jsonb(old)-'status'-'operator_note'-'confirmed_at'-'updated_at') then
    raise exception 'Payment reference details cannot be changed';
  end if;
  if not ((old.status='submitted' and new.status in ('confirmed','rejected'))
      or (old.status='rejected' and new.status='confirmed')) then
    raise exception 'Invalid payment reference status transition';
  end if;
  if (new.status='confirmed') is distinct from (new.confirmed_at is not null) then
    raise exception 'confirmed_at must match the confirmed payment status';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.operator_review_payment_reference(p_reference_id uuid, p_status text, p_note text DEFAULT NULL::text)
 RETURNS payment_references
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v public.payment_references; v_business_id uuid;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_status not in ('confirmed','rejected') then raise exception 'Payment status must be confirmed or rejected'; end if;
  select * into v from public.payment_references where id=p_reference_id for update;
  if v.id is null then raise exception 'Payment reference not found'; end if;
  select business_id into v_business_id from public.listings where id=v.listing_id;
  if not (private.has_business_permission(v_business_id,'finance',auth.uid()) or private.has_business_permission(v_business_id,'reservations',auth.uid())) then raise exception 'Payment access denied'; end if;
  if not (v.status='submitted' or (v.status='rejected' and p_status='confirmed')) then
    raise exception 'This payment reference cannot be reviewed from its current state';
  end if;
  update public.payment_references set status=p_status,operator_note=nullif(trim(coalesce(p_note,'')),''),confirmed_at=case when p_status='confirmed' then now() else null end where id=p_reference_id returning * into v;
  return v;
end;
$function$;
-- Review stays an authenticated RPC; direct UPDATE privileges are not restored.
revoke execute on function public.operator_review_payment_reference(uuid,text,text) from public, anon;
grant execute on function public.operator_review_payment_reference(uuid,text,text) to authenticated;
