-- Safe production read-only regression. Raises on configuration or integrity errors;
-- no customer data is returned, no records are created/changed.
begin read only;
do $qa$
begin
 if exists (select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
            where n.nspname='public' and c.relkind in ('r','p') and not c.relrowsecurity)
 then raise exception 'Public base table without RLS'; end if;
 if exists (select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
            where n.nspname='public' and c.relkind='v' and c.relname like 'public_%'
              and not coalesce(c.reloptions,array[]::text[]) @> array['security_invoker=true'])
 then raise exception 'Public catalog view does not respect caller RLS'; end if;
 if exists (select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
            cross join (values ('anon'),('authenticated')) r(role_name)
            where n.nspname='public' and c.relkind in ('r','p')
            and (has_table_privilege(r.role_name,c.oid,'TRUNCATE')
              or has_table_privilege(r.role_name,c.oid,'TRIGGER')
              or has_table_privilege(r.role_name,c.oid,'REFERENCES')))
 then raise exception 'API role has an administrative table privilege'; end if;
 if current_setting('server_version_num')::integer>=170000 then
   if exists(select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
     cross join (values ('anon'),('authenticated')) r(role_name)
     where n.nspname='public' and c.relkind in ('r','p') and has_table_privilege(r.role_name,c.oid,'MAINTAIN'))
   then raise exception 'API role has MAINTAIN privilege'; end if;
 end if;
 if exists(select 1 from storage.buckets where id in ('business-logos','business-gallery','listing-covers','listing-gallery','payment-proofs','room-gallery') and public)
 then raise exception 'A protected bucket is public';end if;
 if has_table_privilege('anon','public.booking_enquiries','SELECT')
 or has_table_privilege('anon','public.payment_references','SELECT')
 or has_table_privilege('anon','public.enquiry_messages','SELECT')
 then raise exception 'Anonymous user has access to private customer tables';end if;
 if exists(select 1 from public.room_availability a join public.accommodation_rooms r on r.id=a.room_id
   where least(a.available_quantity,a.total_quantity,a.sellable_quantity,a.held_quantity,a.booked_quantity,a.external_booked_quantity)<0
     or a.available_quantity>a.sellable_quantity or a.sellable_quantity>r.quantity
     or a.held_quantity+a.booked_quantity+a.external_booked_quantity>a.sellable_quantity)
 then raise exception 'Room inventory integrity failure'; end if;
 if exists(select 1 from public.availability
   where least(remaining_spaces,sellable_capacity,held_spaces,booked_spaces,external_booked_spaces)<0
     or remaining_spaces>sellable_capacity or sellable_capacity>max_capacity or held_spaces+booked_spaces+external_booked_spaces>sellable_capacity)
 then raise exception 'Service inventory integrity failure';end if;
 if exists(select 1 from public.external_accommodation_bookings e left join public.accommodation_rooms r on r.id=e.room_id where r.id is null)
 then raise exception 'Orphan external booking';end if;
 if exists(select 1 from public.listings a left join public.listings b on a.revision_of_listing_id=b.id where a.revision_of_listing_id is not null and b.id is null)
 then raise exception 'Orphan listing revision';end if;
 if exists(select 1 from public.listing_schedule_rules group by listing_id,day_of_week,start_time,valid_from,valid_until having count(*)>1)
 then raise exception 'Duplicate recurring schedule rule';end if;
 if exists(select 1 from public.booking_enquiries where quoted_total<0 or balance_due<0 or deposit_amount>quoted_total
   or abs(quoted_total-(coalesce(quoted_subtotal,0)-coalesce(discount_amount,0)+coalesce(taxes_amount,0)+coalesce(fees_amount,0)))>0.01)
 then raise exception 'Invalid booking currency totals';end if;
 if exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
          where n.nspname='public' and p.prosecdef and has_function_privilege('anon',p.oid,'EXECUTE')
            and p.proname not in ('create_booking_request','create_package_booking_request','create_priced_booking_request','track_listing_view'))
 then raise exception 'Unexpected anonymous SECURITY DEFINER function';end if;
end;
$qa$;
rollback;
