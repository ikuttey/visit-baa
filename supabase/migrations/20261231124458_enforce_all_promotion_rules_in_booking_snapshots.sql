CREATE OR REPLACE FUNCTION private.refresh_enquiry_price_snapshot()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_listing public.listings; v_snapshot jsonb; v_nights integer:=1; v_subtotal numeric(12,2); v_discount numeric(12,2);
begin
  select * into v_listing from public.listings where id=new.listing_id;
  if v_listing.id is null then return new; end if;
  if v_listing.category='accommodation' and new.check_out_date is not null then v_nights:=new.check_out_date-new.requested_date; end if;
  v_snapshot:=private.build_listing_price_snapshot(new.listing_id,new.adult_count,new.child_count,0,new.rooms_requested,v_nights,new.selected_price_component_ids);
  if v_listing.category='accommodation' and v_listing.pricing_mode='main_plus_components'
    and not exists(select 1 from public.listing_price_components where listing_id=new.listing_id and is_active)
    and new.quoted_subtotal is not null then
    v_snapshot:=v_snapshot||jsonb_build_object('lines',jsonb_build_array(jsonb_build_object('component_id',null,'name','Accommodation booking quote',
      'status','required','operator_price',null,'currency',new.quote_currency,'unit','fixed_stay','quantity',1,
      'calculated_amount',new.quoted_subtotal,'selected',true)),'required_total',new.quoted_subtotal,
      'selected_optional_total',0,'final_total',new.quoted_subtotal,'price_pending',false);
  end if;
  new.price_snapshot:=v_snapshot;new.price_snapshot_created_at:=now();
  v_subtotal:=(v_snapshot->>'final_total')::numeric;
  if v_subtotal is null then
    new.quoted_subtotal:=null;new.discount_amount:=0;new.quoted_total:=null;new.quote_status:='availability_confirmation_required';
  elsif v_listing.category<>'accommodation' or v_listing.pricing_mode='components_only' or exists(select 1 from public.listing_price_components where listing_id=new.listing_id and is_active) then
    v_discount:=private.calculate_promotion_discount(new.listing_id,new.rate_plan_id,new.requested_date,v_nights,v_subtotal);
    v_discount:=least(v_subtotal,coalesce(v_discount,0));new.quoted_subtotal:=v_subtotal;new.discount_amount:=v_discount;
    new.quoted_total:=greatest(0,v_subtotal-v_discount+coalesce(new.taxes_amount,0)+coalesce(new.fees_amount,0));
  end if;
  new.price_snapshot:=new.price_snapshot||jsonb_build_object('discount_amount',new.discount_amount,'taxes_amount',new.taxes_amount,
    'fees_amount',new.fees_amount,'quoted_total',new.quoted_total);
  return new;
end;
$function$
;
