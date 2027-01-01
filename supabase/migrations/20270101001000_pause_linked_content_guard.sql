create or replace function private.enforce_listing_workflow()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
declare
  v_verified boolean;
begin
  -- Provenance is assigned by the server, never by the caller.
  if tg_op='INSERT' then
    new.operator_paused_by:=null;
  else
    new.operator_paused_by:=old.operator_paused_by;
    if new.status is distinct from old.status then
      new.operator_paused_by:=null;
      if old.status='published' and new.status='paused'
         and not private.is_admin(auth.uid())
         and private.has_verified_business_permission(old.business_id,'content',auth.uid()) then
        new.operator_paused_by:=auth.uid();
        new.is_active:=false;
      end if;
    elsif old.status='paused' and (new is distinct from old or private.is_admin(auth.uid())) then
      -- Any edit while paused invalidates the shortcut back to publication.
      new.operator_paused_by:=null;
    end if;
  end if;
  if private.is_admin(auth.uid()) then return new; end if;

  if tg_op='INSERT' then
    if not private.has_verified_business_permission(new.business_id,'content',auth.uid()) then
      raise exception 'A verified business with content access is required to create listings';
    end if;
    if new.status<>'draft' then raise exception 'New operator listings must start as drafts'; end if;
    new.review_note:=null; new.reviewed_by:=null; new.reviewed_at:=null;
    return new;
  end if;

  if new.business_id is distinct from old.business_id then raise exception 'A listing cannot be moved to another business'; end if;
  if new.revision_of_listing_id is distinct from old.revision_of_listing_id
     or new.revision_number is distinct from old.revision_number then
    raise exception 'Listing revision linkage cannot be changed directly';
  end if;
  if new.review_note is distinct from old.review_note
     or new.reviewed_by is distinct from old.reviewed_by
     or new.reviewed_at is distinct from old.reviewed_at then
    raise exception 'Listing review fields can only be changed by an administrator';
  end if;

  if current_setting('app.listing_withdraw_for_edit',true)='true'
     and old.status='pending_review' and new.status='draft'
     and private.has_verified_business_permission(new.business_id,'content',auth.uid()) then
    return new;
  end if;

  if old.status in ('pending_review','published') and new.status=old.status and new is distinct from old then
    raise exception 'Listings cannot be edited while pending review or published';
  end if;

  if new.status is distinct from old.status then
    v_verified:=private.has_verified_business_permission(new.business_id,'content',auth.uid());
    if old.status in ('draft','changes_requested','rejected','paused') and new.status='pending_review' and v_verified then
      return new;
    elsif old.status='published' and new.status='paused' and v_verified then
      if (to_jsonb(new)-array['status','is_active','operator_paused_by','updated_at']) is distinct from
         (to_jsonb(old)-array['status','is_active','operator_paused_by','updated_at']) then
        raise exception 'Pause cannot change listing content';
      end if;
      return new;
    elsif old.status='paused' and new.status='published' and v_verified
          and old.operator_paused_by is not null
          and (old.operator_paused_by=auth.uid() or exists(
            select 1 from public.businesses b where b.id=old.business_id and b.owner_id=auth.uid()))
          and old.revision_of_listing_id is null then
      if (to_jsonb(new)-array['status','is_active','operator_paused_by','updated_at']) is distinct from
         (to_jsonb(old)-array['status','is_active','operator_paused_by','updated_at']) then
        raise exception 'Resume cannot change listing content';
      end if;
      new.is_active:=true;
      return new;
    elsif old.status in ('changes_requested','rejected','paused') and new.status='draft' and v_verified then
      return new;
    else
      raise exception 'This listing status transition is not allowed for operators';
    end if;
  end if;
  return new;
end;
$$;



create or replace function public.admin_review_listing(p_listing_id uuid,p_status public.listing_status,p_note text default null)
returns public.listings
language plpgsql
security definer
set search_path=''
as $$
declare
  v_previous public.listing_status;
  v_listing public.listings;
  v_source_id uuid;
begin
  if not private.is_admin(auth.uid()) then raise exception 'Administrator access required'; end if;
  if p_status not in ('published','changes_requested','rejected','paused') then raise exception 'Invalid administrator listing decision'; end if;

  select status,revision_of_listing_id into v_previous,v_source_id from public.listings where id=p_listing_id for update;
  if v_previous is null then raise exception 'Listing not found'; end if;

  if v_source_id is not null then
    if p_status='paused' then raise exception 'A revision cannot be paused; review or reject it'; end if;
    if v_previous<>'pending_review' then raise exception 'Only pending revisions can receive a review decision'; end if;
    if p_status='published' then return private.apply_listing_revision(p_listing_id,p_note); end if;
    update public.listings set status=p_status,review_note=nullif(trim(p_note),''),reviewed_by=auth.uid(),reviewed_at=now()
    where id=p_listing_id returning * into v_listing;
    insert into public.review_history(target_type,target_id,previous_status,new_status,note,reviewed_by)
    values ('listing_revision',p_listing_id,v_previous::text,p_status::text,nullif(trim(p_note),''),auth.uid());
    return v_listing;
  end if;

  if p_status in ('published','changes_requested','rejected') and v_previous<>'pending_review' then raise exception 'Only pending listings can receive a review decision'; end if;
  if p_status='paused' and v_previous not in ('published','paused') then raise exception 'Only published listings can be paused'; end if;
  if p_status='published' and not exists(
    select 1 from public.listings l join public.businesses b on b.id=l.business_id
    where l.id=p_listing_id and b.status='verified' and b.is_active
  ) then raise exception 'Only listings from verified businesses can be published'; end if;

  update public.listings set status=p_status,review_note=nullif(trim(p_note),''),reviewed_by=auth.uid(),reviewed_at=now(),is_active=p_status<>'paused'
  where id=p_listing_id returning * into v_listing;
  insert into public.review_history(target_type,target_id,previous_status,new_status,note,reviewed_by)
  values ('listing',p_listing_id,v_previous::text,p_status::text,nullif(trim(p_note),''),auth.uid());
  return v_listing;
end;
$$;


-- Lock the parent listing before content changes, serializing against resume.
create or replace function private.invalidate_listing_pause_from_child()
returns trigger language plpgsql security definer set search_path='' as $$
declare j jsonb; lid uuid; ids uuid[]:=array[]::uuid[];
begin
 for j in select x from unnest(array[case when tg_op<>'INSERT' then to_jsonb(old) end,case when tg_op<>'DELETE' then to_jsonb(new) end]) x where x is not null loop
   lid:=null;
   if j ? 'listing_id' then lid:=(j->>'listing_id')::uuid;
   elsif j ? 'room_id' then select listing_id into lid from public.accommodation_rooms where id=(j->>'room_id')::uuid;
   elsif j ? 'component_id' then select listing_id into lid from public.listing_price_components where id=(j->>'component_id')::uuid;
   elsif j ? 'rate_plan_id' then select r.listing_id into lid from public.room_rate_plans p join public.accommodation_rooms r on r.id=p.room_id where p.id=(j->>'rate_plan_id')::uuid;
   end if;
   if lid is not null then ids:=array_append(ids,lid); end if;
 end loop;
 for lid in select id from public.listings where id=any(ids) order by id for update loop
   update public.listings set operator_paused_by=null where id=lid and status='paused' and operator_paused_by is not null;
 end loop;
 if tg_op='DELETE' then return old; end if;
 return new;
end $$;
revoke all on function private.invalidate_listing_pause_from_child() from public,anon,authenticated;
do $$
declare t text;
begin
 foreach t in array array['listing_images','accommodation_rooms','room_images','room_rate_plans','listing_policies','listing_price_components','listing_price_tiers','listing_package_details','package_transfer_options','listing_service_pickup_locations','transfer_route_details'] loop
 execute format('create trigger invalidate_operator_pause before insert or update or delete on public.%I for each row execute function private.invalidate_listing_pause_from_child()',t);
 end loop;
end $$;
