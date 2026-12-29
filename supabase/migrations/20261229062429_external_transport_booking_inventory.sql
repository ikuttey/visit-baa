-- External transport reservations and atomic departure counts.
alter table public.availability add column if not exists external_booked_spaces integer not null default 0 check (external_booked_spaces>=0);
create table public.external_transport_bookings (
 id uuid primary key default gen_random_uuid(),
 business_id uuid not null references public.businesses(id) on delete restrict,
 availability_id uuid not null references public.availability(id) on delete restrict,
 source text not null check (source in ('direct','walk_in','agent','other')),
 guest_name text not null check (length(trim(guest_name)) between 1 and 160),
 reference text check (reference is null or length(reference)<=160),
 seats integer not null check (seats>0),
 status text not null default 'active' check (status in ('active','cancelled')),
 created_at timestamptz not null default now(),
 cancelled_at timestamptz
);
create index external_transport_business_departure_idx on public.external_transport_bookings(business_id,availability_id);
create index external_transport_availability_idx on public.external_transport_bookings(availability_id) where status='active';
create unique index external_transport_active_reference_idx on public.external_transport_bookings(availability_id,source,reference) where status='active' and reference is not null;
alter table public.external_transport_bookings enable row level security;
revoke all on public.external_transport_bookings from public,anon,authenticated;
grant select on public.external_transport_bookings to authenticated;
create policy external_transport_operator_read on public.external_transport_bookings for select to authenticated using ((select private.has_business_permission(business_id,'reservations',auth.uid())));
-- Clients cannot directly change counted inventory; all application writes use checked RPCs.
revoke insert,update,delete on public.availability from anon,authenticated;
create policy availability_calendar_staff_read on public.availability for select to authenticated using ((select private.has_listing_permission(listing_id,'calendar')));
-- Internal departure notes are not part of the public marketplace.
drop policy if exists listing_schedule_exceptions_public_select on public.listing_schedule_exceptions;

CREATE OR REPLACE FUNCTION private.recalculate_availability_inventory(p_availability_id uuid)
 RETURNS availability
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row public.availability;
  v_booked integer := 0;
  v_held integer := 0;
  v_external integer := 0;
  v_sellable integer;
begin
  select * into v_row
  from public.availability
  where id=p_availability_id
  for update;

  if v_row.id is null then
    raise exception 'Availability session not found';
  end if;

  select coalesce(sum(be.guest_count),0)::integer
  into v_booked
  from public.booking_enquiries be
  where be.availability_id=p_availability_id
    and be.inventory_committed
    and be.status in ('confirmed','completed','no_show');

  select coalesce(sum(h.quantity),0)::integer
  into v_held
  from public.booking_inventory_holds h
  where h.availability_id=p_availability_id
    and h.status='active'
    and h.expires_at>now();

  select coalesce(sum(e.seats),0)::integer into v_external
  from public.external_transport_bookings e where e.availability_id=p_availability_id and e.status='active';
  v_sellable := greatest(0,coalesce(v_row.sellable_capacity,v_row.max_capacity));

  update public.availability
  set sellable_capacity=v_sellable,
      booked_spaces=v_booked,
      held_spaces=v_held,
      external_booked_spaces=v_external,
      remaining_spaces=case
        when is_blocked or stop_sell then 0
        else greatest(0,v_sellable-v_booked-v_held-v_external)
      end,
      updated_at=now()
  where id=v_row.id
  returning * into v_row;

  return v_row;
end;
$function$;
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
      update public.availability set stop_sell=true,is_blocked=true,remaining_spaces=0,updated_at=now() where id=v_av.id;perform private.recalculate_availability_inventory(v_av.id);
    end loop;
  end if;
  return v_rule;
end;
$function$;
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
  for v_av in select * from public.availability where schedule_rule_id=p_rule_id and available_date>=current_date for update loop
    update public.availability set stop_sell=true,is_blocked=true,remaining_spaces=0,updated_at=now() where id=v_av.id;perform private.recalculate_availability_inventory(v_av.id);
  end loop;
  delete from public.listing_schedule_rules where id=p_rule_id;return true;
end;
$function$;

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
 if v_slot.available_date < current_date then raise exception 'Choose a current or future departure'; end if;
 if v_slot.is_blocked or v_slot.stop_sell then raise exception 'Departure is closed to new bookings'; end if;
 if v_slot.remaining_spaces < p_seats then raise exception 'Not enough remaining seats'; end if;
 insert into public.external_transport_bookings(id,business_id,availability_id,source,guest_name,reference,seats) values(p_request_id,v_listing.business_id,p_departure_id,p_source,trim(p_guest_name),v_reference,p_seats) returning id into v_id;
 perform private.recalculate_availability_inventory(p_departure_id);
 return v_id;
end;
$$;
revoke all on function public.operator_create_external_transport_booking(uuid,uuid,text,text,integer,text) from public,anon;
grant execute on function public.operator_create_external_transport_booking(uuid,uuid,text,text,integer,text) to authenticated;

create or replace function public.operator_cancel_external_transport_booking(p_booking_id uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_booking public.external_transport_bookings;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 select * into v_booking from public.external_transport_bookings where id=p_booking_id;
 if v_booking.id is null or not private.has_business_permission(v_booking.business_id,'reservations',auth.uid()) then raise exception 'External booking access denied'; end if;
 perform private.recalculate_availability_inventory(v_booking.availability_id);
 update public.external_transport_bookings set status='cancelled',cancelled_at=now() where id=p_booking_id and status='active';
 perform private.recalculate_availability_inventory(v_booking.availability_id);
 return true;
end;
$$;
revoke all on function public.operator_cancel_external_transport_booking(uuid) from public,anon;
grant execute on function public.operator_cancel_external_transport_booking(uuid) to authenticated;
