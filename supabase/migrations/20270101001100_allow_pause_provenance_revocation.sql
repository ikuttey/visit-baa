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
    -- NULL is a safe, irreversible revocation. Non-NULL values are
    -- never accepted from callers; only a fresh valid pause assigns one.
    if new.operator_paused_by is not null then
      new.operator_paused_by:=old.operator_paused_by;
    end if;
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



