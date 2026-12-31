-- Require contact phone for NEW traveler Auth signups only; existing profiles remain editable.
create or replace function private.handle_new_auth_user()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_category public.operator_category;
  v_island public.baa_island;
  v_is_traveler boolean := coalesce(new.raw_user_meta_data ->> 'account_type', '') = 'traveler';
  v_name text := coalesce(nullif(new.raw_user_meta_data ->> 'full_name', ''), 'New traveler');
  v_business_id uuid;
  v_default_service text;
begin
  if v_is_traveler and (
    coalesce(btrim(new.raw_user_meta_data ->> 'phone'),'') !~ '^\+?[0-9][0-9 ().-]*$'
    or char_length(coalesce(btrim(new.raw_user_meta_data ->> 'phone'),'')) > 80
    or char_length(regexp_replace(coalesce(new.raw_user_meta_data ->> 'phone',''),'[^0-9]','','g')) not between 7 and 15
  ) then
    raise exception 'A valid phone or WhatsApp number is required for traveler signup' using errcode='22023';
  end if;
  insert into public.profiles (id,full_name,phone)
  values (new.id,v_name,nullif(btrim(new.raw_user_meta_data ->> 'phone'),''));
  if v_is_traveler then
    insert into public.user_roles(user_id,role) values(new.id,'traveler');
    insert into public.traveler_profiles(user_id,display_name,phone)
    values(new.id,v_name,nullif(btrim(new.raw_user_meta_data ->> 'phone'),''));
    return new;
  end if;
  begin v_category := (new.raw_user_meta_data ->> 'operator_category')::public.operator_category;
  exception when others then v_category := 'other_tourism_service'; end;
  begin v_island := (new.raw_user_meta_data ->> 'island')::public.baa_island;
  exception when others then v_island := 'Dharavandhoo'; end;
  insert into public.user_roles(user_id,role) values(new.id,'operator');
  if nullif(new.raw_user_meta_data ->> 'business_name','') is not null then
    insert into public.businesses(
      owner_id,contact_person_name,business_name,registration_number,category,island,email,phone,
      business_address,website_url,description,accuracy_confirmed,terms_accepted
    ) values (
      new.id,v_name,new.raw_user_meta_data ->> 'business_name',
      coalesce(nullif(new.raw_user_meta_data ->> 'registration_number',''),'PENDING-'||new.id::text),
      v_category,v_island,coalesce(new.email,''),coalesce(new.raw_user_meta_data ->> 'phone',''),
      coalesce(new.raw_user_meta_data ->> 'business_address',''),nullif(new.raw_user_meta_data ->> 'website_url',''),
      coalesce(nullif(new.raw_user_meta_data ->> 'description',''),'Business profile awaiting completion.'),
      coalesce((new.raw_user_meta_data ->> 'accuracy_confirmed')::boolean,false),
      coalesce((new.raw_user_meta_data ->> 'terms_accepted')::boolean,false)
    ) returning id into v_business_id;

    if jsonb_typeof(new.raw_user_meta_data -> 'business_service_slugs')='array' then
      insert into public.business_service_categories(business_id,service_category_id)
      select v_business_id,sc.id from public.service_categories sc
      join jsonb_array_elements_text(new.raw_user_meta_data -> 'business_service_slugs') requested(slug)
        on requested.slug=sc.slug
      where sc.is_active on conflict do nothing;
    end if;
    if not exists(select 1 from public.business_service_categories where business_id=v_business_id) then
      v_default_service:=case v_category::text
        when 'guesthouse_hotel' then 'accommodation' when 'dive_centre' then 'diving'
        when 'snorkelling_excursion' then 'excursions' when 'fishing_operator' then 'fishing'
        when 'watersports_provider' then 'watersports' when 'restaurant_cafe' then 'food-dining'
        when 'speedboat_transfer' then 'transport' when 'conservation_community' then 'conservation'
        else 'other' end;
      insert into public.business_service_categories(business_id,service_category_id)
      select v_business_id,id from public.service_categories where slug=v_default_service;
    end if;
  end if;
  return new;
end;
$$;
