-- QA fixtures stay available for private management, not public discovery or booking.
-- All synthetic changes are rolled back and never visible to another database session.
BEGIN;
DO $qa$
DECLARE
 b public.businesses; other_owner uuid; admin_id uuid; listing_id_v uuid; genuine_count int; v_key uuid:=gen_random_uuid(); v_payload jsonb;
BEGIN
 SELECT * INTO b FROM public.businesses WHERE business_name LIKE 'Visit Baa QA%' AND status='verified' AND is_active ORDER BY id LIMIT 1;
 SELECT owner_id INTO other_owner FROM public.businesses WHERE business_name LIKE 'Visit Baa QA%' AND owner_id<>b.owner_id ORDER BY id LIMIT 1;
 SELECT user_id INTO admin_id FROM public.user_roles WHERE role='admin' LIMIT 1;
 IF b.id IS NULL OR other_owner IS NULL OR admin_id IS NULL THEN RAISE EXCEPTION 'Dedicated QA fixture required'; END IF;
 SELECT count(*) INTO genuine_count FROM public.businesses business WHERE status='verified' AND is_active
  AND NOT EXISTS (SELECT 1 FROM private.qa_business_visibility q WHERE q.business_id=business.id AND q.is_hidden);
 IF EXISTS (SELECT 1 FROM public.businesses business WHERE business_name LIKE 'Visit Baa QA%' AND NOT EXISTS
  (SELECT 1 FROM private.qa_business_visibility q WHERE q.business_id=business.id AND q.is_hidden)) THEN RAISE EXCEPTION 'QA marker missing'; END IF;
 IF has_table_privilege('anon','private.qa_business_visibility','SELECT') OR has_table_privilege('authenticated','private.qa_business_visibility','UPDATE')
   OR has_table_privilege('authenticated','private.qa_business_visibility','DELETE') THEN RAISE EXCEPTION 'QA marker exposed'; END IF;
 PERFORM set_config('request.jwt.claim.sub','',true);
 PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
 EXECUTE 'SET LOCAL ROLE anon';
 IF EXISTS (SELECT 1 FROM public.businesses WHERE id=b.id) OR EXISTS (SELECT 1 FROM public.public_businesses WHERE id=b.id)
   OR (SELECT count(*) FROM public.public_businesses)<>genuine_count OR private.public_business_contact(b.id)<>'{}'::jsonb
 THEN RAISE EXCEPTION 'Anonymous public catalogue or contact regression'; END IF;
 EXECUTE 'RESET ROLE';
 PERFORM set_config('request.jwt.claim.sub',other_owner::text,true);
 PERFORM set_config('request.jwt.claims',json_build_object('sub',other_owner,'role','authenticated')::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 IF EXISTS (SELECT 1 FROM public.businesses WHERE id=b.id) OR EXISTS (SELECT 1 FROM public.public_businesses WHERE id=b.id) THEN RAISE EXCEPTION 'Unrelated user sees QA business'; END IF;
 PERFORM set_config('request.jwt.claim.sub',b.owner_id::text,true);
 PERFORM set_config('request.jwt.claims',json_build_object('sub',b.owner_id,'role','authenticated')::text,true);
 IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id=b.id) OR EXISTS (SELECT 1 FROM public.public_businesses WHERE id=b.id) THEN RAISE EXCEPTION 'Owner private access or public hiding regression'; END IF;
 INSERT INTO public.listings(business_id,title,category,island,summary,description,price,price_unit,max_capacity,available_spaces,sellable_spaces,status,is_active,property_type,room_type,maximum_guests,number_of_rooms)
 VALUES(b.id,'QA quarantine regression','accommodation',b.island,'QA transaction only','Synthetic fixture for QA visibility rollback test.',90,'per_room_per_night',8,4,4,'draft',false,'Guesthouse','Double',2,4)
 RETURNING id INTO listing_id_v;
 UPDATE public.listings SET status='pending_review' WHERE id=listing_id_v;
 PERFORM set_config('request.jwt.claim.sub',admin_id::text,true);
 PERFORM set_config('request.jwt.claims',json_build_object('sub',admin_id,'role','authenticated')::text,true);
 PERFORM public.admin_review_listing(listing_id_v,'published','QA rollback only');
 IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id=b.id) OR NOT EXISTS (SELECT 1 FROM public.listings WHERE id=listing_id_v)
   OR EXISTS (SELECT 1 FROM public.public_businesses WHERE id=b.id) OR EXISTS (SELECT 1 FROM public.public_listings WHERE id=listing_id_v)
 THEN RAISE EXCEPTION 'Admin private/public visibility regression'; END IF;
 EXECUTE 'RESET ROLE';
 PERFORM set_config('request.jwt.claim.sub','',true);
 PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
 EXECUTE 'SET LOCAL ROLE anon';
 IF EXISTS (SELECT 1 FROM public.listings WHERE id=listing_id_v) OR EXISTS (SELECT 1 FROM public.public_listings WHERE id=listing_id_v)
   OR private.is_public_listing(listing_id_v) THEN RAISE EXCEPTION 'Hidden QA listing exposed'; END IF;
 EXECUTE 'RESET ROLE';
 EXECUTE 'SET LOCAL ROLE service_role';
 v_payload:=jsonb_build_object('p_listing_id',listing_id_v,'p_requested_date',current_date+9,'p_check_out_date',current_date+10,'p_guest_full_name','QA blocked traveler','p_guest_email','qa-hidden@example.invalid','p_guest_phone','0000000');
 PERFORM public.booking_gateway_authorize(v_key,null,'single',v_payload);
 BEGIN
  PERFORM public.booking_gateway_submit(v_key,null,'single',v_payload);
  RAISE EXCEPTION 'TEST FAILURE: hidden listing accepted a booking';
 EXCEPTION WHEN OTHERS THEN IF SQLERRM NOT LIKE '%This listing is not available%' THEN RAISE; END IF;
 END;
 EXECUTE 'RESET ROLE';
END;
$qa$;
ROLLBACK;
