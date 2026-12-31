-- Optimize direct auth.uid() calls and combine overlapping PERMISSIVE policies.
-- Preserve role/command scope and the exact OR of prior USING / WITH CHECK predicates.
-- ALL policies are split into the four individual commands. No grants or RLS settings change.
SET LOCAL lock_timeout = '5s';
SET LOCAL search_path = public, pg_catalog;

-- accommodation_rooms: rooms_business_content_select, rooms_public_select
DROP POLICY "rooms_business_content_select" ON public."accommodation_rooms";
DROP POLICY "rooms_public_select" ON public."accommodation_rooms";
CREATE POLICY "visit_baa_authenticated_select" ON public."accommodation_rooms" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, (select auth.uid())) OR private.has_listing_permission(listing_id, 'calendar'::text, (select auth.uid())) OR private.is_admin((select auth.uid())))) OR ((is_active AND ( SELECT private.is_public_listing(accommodation_rooms.listing_id) AS is_public_listing))));
CREATE POLICY "visit_baa_anon_select" ON public."accommodation_rooms" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((is_active AND ( SELECT private.is_public_listing(accommodation_rooms.listing_id) AS is_public_listing))));

-- activity_types: activity_types_admin_all, activity_types_public_read
DROP POLICY "activity_types_admin_all" ON public."activity_types";
DROP POLICY "activity_types_public_read" ON public."activity_types";
CREATE POLICY "visit_baa_authenticated_select" ON public."activity_types" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)) OR ((is_active AND customer_selectable)));
CREATE POLICY "visit_baa_authenticated_insert" ON public."activity_types" AS PERMISSIVE FOR INSERT TO "authenticated"
  WITH CHECK ((( SELECT private.is_admin() AS is_admin)));
CREATE POLICY "visit_baa_authenticated_update" ON public."activity_types" AS PERMISSIVE FOR UPDATE TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)))
  WITH CHECK ((( SELECT private.is_admin() AS is_admin)));
CREATE POLICY "visit_baa_authenticated_delete" ON public."activity_types" AS PERMISSIVE FOR DELETE TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)));
CREATE POLICY "visit_baa_anon_select" ON public."activity_types" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((is_active AND customer_selectable)));

-- availability: availability_calendar_staff_read, availability_select_published_public, availability_select_verified_owner_or_admin
DROP POLICY "availability_calendar_staff_read" ON public."availability";
DROP POLICY "availability_select_published_public" ON public."availability";
DROP POLICY "availability_select_verified_owner_or_admin" ON public."availability";
CREATE POLICY "visit_baa_authenticated_select" ON public."availability" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING ((( SELECT private.has_listing_permission(availability.listing_id, 'calendar'::text) AS has_listing_permission)) OR (((available_date >= CURRENT_DATE) AND (NOT is_blocked) AND ( SELECT private.is_public_listing(availability.listing_id) AS is_public_listing))) OR ((( SELECT private.owns_verified_listing(availability.listing_id) AS owns_verified_listing) OR ( SELECT private.is_admin() AS is_admin))));
CREATE POLICY "visit_baa_anon_select" ON public."availability" AS PERMISSIVE FOR SELECT TO "anon"
  USING ((((available_date >= CURRENT_DATE) AND (NOT is_blocked) AND ( SELECT private.is_public_listing(availability.listing_id) AS is_public_listing))));

-- booking_enquiries: enquiries_operator_or_admin_select, enquiries_staff_select, enquiries_traveler_select
DROP POLICY "enquiries_operator_or_admin_select" ON public."booking_enquiries";
DROP POLICY "enquiries_staff_select" ON public."booking_enquiries";
DROP POLICY "enquiries_traveler_select" ON public."booking_enquiries";
CREATE POLICY "visit_baa_authenticated_select" ON public."booking_enquiries" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING ((((operator_id = ( SELECT auth.uid() AS uid)) OR ( SELECT private.is_admin() AS is_admin))) OR ((private.has_business_permission(business_id, 'reservations'::text, (select auth.uid())) OR private.is_admin((select auth.uid())))) OR ((traveler_id = (select auth.uid()))));

-- businesses: businesses_select_own_or_admin, businesses_select_verified_public
DROP POLICY "businesses_select_own_or_admin" ON public."businesses";
DROP POLICY "businesses_select_verified_public" ON public."businesses";
CREATE POLICY "visit_baa_authenticated_select" ON public."businesses" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING ((((owner_id = ( SELECT auth.uid() AS uid)) OR ( SELECT private.is_admin() AS is_admin))) OR (((status = 'verified'::business_status) AND is_active)));
CREATE POLICY "visit_baa_anon_select" ON public."businesses" AS PERMISSIVE FOR SELECT TO "anon"
  USING ((((status = 'verified'::business_status) AND is_active)));

-- listing_arrival_guides: listing_arrival_guides_arrival_select, listing_arrival_guides_public_select
DROP POLICY "listing_arrival_guides_arrival_select" ON public."listing_arrival_guides";
DROP POLICY "listing_arrival_guides_public_select" ON public."listing_arrival_guides";
CREATE POLICY "visit_baa_authenticated_select" ON public."listing_arrival_guides" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'arrival'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))) OR (( SELECT private.is_public_listing(listing_arrival_guides.listing_id) AS is_public_listing)));
CREATE POLICY "visit_baa_anon_select" ON public."listing_arrival_guides" AS PERMISSIVE FOR SELECT TO "anon"
  USING ((( SELECT private.is_public_listing(listing_arrival_guides.listing_id) AS is_public_listing)));

-- listing_package_details: package_details_content_select, package_details_public_read
DROP POLICY "package_details_content_select" ON public."listing_package_details";
DROP POLICY "package_details_public_read" ON public."listing_package_details";
CREATE POLICY "visit_baa_authenticated_select" ON public."listing_package_details" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))) OR ((( SELECT private.is_public_listing(listing_package_details.listing_id) AS is_public_listing) OR ( SELECT private.owns_listing(listing_package_details.listing_id) AS owns_listing) OR ( SELECT private.is_admin() AS is_admin))));
CREATE POLICY "visit_baa_anon_select" ON public."listing_package_details" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((( SELECT private.is_public_listing(listing_package_details.listing_id) AS is_public_listing) OR ( SELECT private.owns_listing(listing_package_details.listing_id) AS owns_listing) OR ( SELECT private.is_admin() AS is_admin))));

-- listing_policies: listing_policies_business_content_select, listing_policies_public_select
DROP POLICY "listing_policies_business_content_select" ON public."listing_policies";
DROP POLICY "listing_policies_public_select" ON public."listing_policies";
CREATE POLICY "visit_baa_authenticated_select" ON public."listing_policies" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))) OR (( SELECT private.is_public_listing(listing_policies.listing_id) AS is_public_listing)));
CREATE POLICY "visit_baa_anon_select" ON public."listing_policies" AS PERMISSIVE FOR SELECT TO "anon"
  USING ((( SELECT private.is_public_listing(listing_policies.listing_id) AS is_public_listing)));

-- listing_schedule_rules: listing_schedule_rules_calendar_all, listing_schedule_rules_public_select
DROP POLICY "listing_schedule_rules_calendar_all" ON public."listing_schedule_rules";
DROP POLICY "listing_schedule_rules_public_select" ON public."listing_schedule_rules";
CREATE POLICY "visit_baa_authenticated_select" ON public."listing_schedule_rules" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((( SELECT private.has_listing_permission(listing_schedule_rules.listing_id, 'calendar'::text) AS has_listing_permission) OR ( SELECT private.is_admin() AS is_admin))) OR ((is_active AND ( SELECT private.is_public_listing(listing_schedule_rules.listing_id) AS is_public_listing))));
CREATE POLICY "visit_baa_authenticated_insert" ON public."listing_schedule_rules" AS PERMISSIVE FOR INSERT TO "authenticated"
  WITH CHECK (((( SELECT private.has_listing_permission(listing_schedule_rules.listing_id, 'calendar'::text) AS has_listing_permission) OR ( SELECT private.is_admin() AS is_admin))));
CREATE POLICY "visit_baa_authenticated_update" ON public."listing_schedule_rules" AS PERMISSIVE FOR UPDATE TO "authenticated"
  USING (((( SELECT private.has_listing_permission(listing_schedule_rules.listing_id, 'calendar'::text) AS has_listing_permission) OR ( SELECT private.is_admin() AS is_admin))))
  WITH CHECK (((( SELECT private.has_listing_permission(listing_schedule_rules.listing_id, 'calendar'::text) AS has_listing_permission) OR ( SELECT private.is_admin() AS is_admin))));
CREATE POLICY "visit_baa_authenticated_delete" ON public."listing_schedule_rules" AS PERMISSIVE FOR DELETE TO "authenticated"
  USING (((( SELECT private.has_listing_permission(listing_schedule_rules.listing_id, 'calendar'::text) AS has_listing_permission) OR ( SELECT private.is_admin() AS is_admin))));
CREATE POLICY "visit_baa_anon_select" ON public."listing_schedule_rules" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((is_active AND ( SELECT private.is_public_listing(listing_schedule_rules.listing_id) AS is_public_listing))));

-- listing_service_pickup_locations: service_pickup_locations_content_select, service_pickup_locations_public_or_owner_read
DROP POLICY "service_pickup_locations_content_select" ON public."listing_service_pickup_locations";
DROP POLICY "service_pickup_locations_public_or_owner_read" ON public."listing_service_pickup_locations";
CREATE POLICY "visit_baa_authenticated_select" ON public."listing_service_pickup_locations" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))) OR ((( SELECT private.is_public_listing(listing_service_pickup_locations.listing_id) AS is_public_listing) OR ( SELECT private.owns_listing(listing_service_pickup_locations.listing_id) AS owns_listing) OR ( SELECT private.is_admin() AS is_admin))));
CREATE POLICY "visit_baa_anon_select" ON public."listing_service_pickup_locations" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((( SELECT private.is_public_listing(listing_service_pickup_locations.listing_id) AS is_public_listing) OR ( SELECT private.owns_listing(listing_service_pickup_locations.listing_id) AS owns_listing) OR ( SELECT private.is_admin() AS is_admin))));

-- listings: listings_select_business_access, listings_select_published_public
DROP POLICY "listings_select_business_access" ON public."listings";
DROP POLICY "listings_select_published_public" ON public."listings";
CREATE POLICY "visit_baa_authenticated_select" ON public."listings" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.is_admin(( SELECT auth.uid() AS uid)) OR private.has_business_permission(business_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.has_business_permission(business_id, 'reservations'::text, ( SELECT auth.uid() AS uid)) OR private.has_business_permission(business_id, 'finance'::text, ( SELECT auth.uid() AS uid)))) OR (((status = 'published'::listing_status) AND is_active AND ( SELECT private.is_public_business(listings.business_id) AS is_public_business))));
CREATE POLICY "visit_baa_anon_select" ON public."listings" AS PERMISSIVE FOR SELECT TO "anon"
  USING ((((status = 'published'::listing_status) AND is_active AND ( SELECT private.is_public_business(listings.business_id) AS is_public_business))));

-- package_transfer_options: package_transfers_content_select, package_transfers_public_read
DROP POLICY "package_transfers_content_select" ON public."package_transfer_options";
DROP POLICY "package_transfers_public_read" ON public."package_transfer_options";
CREATE POLICY "visit_baa_authenticated_select" ON public."package_transfer_options" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))) OR ((( SELECT private.is_public_listing(package_transfer_options.listing_id) AS is_public_listing) OR ( SELECT private.owns_listing(package_transfer_options.listing_id) AS owns_listing) OR ( SELECT private.is_admin() AS is_admin))));
CREATE POLICY "visit_baa_anon_select" ON public."package_transfer_options" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((( SELECT private.is_public_listing(package_transfer_options.listing_id) AS is_public_listing) OR ( SELECT private.owns_listing(package_transfer_options.listing_id) AS owns_listing) OR ( SELECT private.is_admin() AS is_admin))));

-- payment_references: payment_references_admin_all, payment_references_operator_select, payment_references_operator_update, payment_references_staff_select, payment_references_traveler_insert, payment_references_traveler_select
DROP POLICY "payment_references_admin_all" ON public."payment_references";
DROP POLICY "payment_references_operator_select" ON public."payment_references";
DROP POLICY "payment_references_operator_update" ON public."payment_references";
DROP POLICY "payment_references_staff_select" ON public."payment_references";
DROP POLICY "payment_references_traveler_insert" ON public."payment_references";
DROP POLICY "payment_references_traveler_select" ON public."payment_references";
CREATE POLICY "visit_baa_authenticated_select" ON public."payment_references" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)) OR ((operator_id = (select auth.uid()))) OR ((( SELECT private.is_admin() AS is_admin) OR (EXISTS ( SELECT 1
   FROM listings l
  WHERE ((l.id = payment_references.listing_id) AND (private.has_business_permission(l.business_id, 'reservations'::text) OR private.has_business_permission(l.business_id, 'finance'::text))))))) OR ((traveler_id = (select auth.uid()))));
CREATE POLICY "visit_baa_authenticated_insert" ON public."payment_references" AS PERMISSIVE FOR INSERT TO "authenticated"
  WITH CHECK ((( SELECT private.is_admin() AS is_admin)) OR ((traveler_id = (select auth.uid()))));
CREATE POLICY "visit_baa_authenticated_update" ON public."payment_references" AS PERMISSIVE FOR UPDATE TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)) OR ((operator_id = (select auth.uid()))))
  WITH CHECK ((( SELECT private.is_admin() AS is_admin)) OR ((operator_id = (select auth.uid()))));
CREATE POLICY "visit_baa_authenticated_delete" ON public."payment_references" AS PERMISSIVE FOR DELETE TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)));

-- promotions: promotions_content_manage, promotions_public_select
DROP POLICY "promotions_content_manage" ON public."promotions";
DROP POLICY "promotions_public_select" ON public."promotions";
CREATE POLICY "visit_baa_authenticated_select" ON public."promotions" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))) OR ((is_active AND ((CURRENT_DATE >= valid_from) AND (CURRENT_DATE <= valid_until)) AND ( SELECT private.is_public_listing(promotions.listing_id) AS is_public_listing))));
CREATE POLICY "visit_baa_authenticated_insert" ON public."promotions" AS PERMISSIVE FOR INSERT TO "authenticated"
  WITH CHECK (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))));
CREATE POLICY "visit_baa_authenticated_update" ON public."promotions" AS PERMISSIVE FOR UPDATE TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))))
  WITH CHECK (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))));
CREATE POLICY "visit_baa_authenticated_delete" ON public."promotions" AS PERMISSIVE FOR DELETE TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))));
CREATE POLICY "visit_baa_anon_select" ON public."promotions" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((is_active AND ((CURRENT_DATE >= valid_from) AND (CURRENT_DATE <= valid_until)) AND ( SELECT private.is_public_listing(promotions.listing_id) AS is_public_listing))));

-- review_responses: review_responses_public_select, review_responses_staff_select
DROP POLICY "review_responses_public_select" ON public."review_responses";
DROP POLICY "review_responses_staff_select" ON public."review_responses";
CREATE POLICY "visit_baa_anon_select" ON public."review_responses" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((EXISTS ( SELECT 1
   FROM reviews r
  WHERE ((r.id = review_responses.review_id) AND (r.status = 'published'::text) AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing))))));
CREATE POLICY "visit_baa_authenticated_select" ON public."review_responses" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((EXISTS ( SELECT 1
   FROM reviews r
  WHERE ((r.id = review_responses.review_id) AND (r.status = 'published'::text) AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing))))) OR ((EXISTS ( SELECT 1
   FROM reviews r
  WHERE ((r.id = review_responses.review_id) AND (private.has_listing_permission(r.listing_id, 'staff_admin'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid))))))));

-- reviews: reviews_participant_select, reviews_public_select
DROP POLICY "reviews_participant_select" ON public."reviews";
DROP POLICY "reviews_public_select" ON public."reviews";
CREATE POLICY "visit_baa_authenticated_select" ON public."reviews" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING ((((traveler_id = ( SELECT auth.uid() AS uid)) OR private.has_listing_permission(listing_id, 'staff_admin'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)) OR (status = 'published'::text))) OR (((status = 'published'::text) AND ( SELECT private.is_public_listing(reviews.listing_id) AS is_public_listing))));
CREATE POLICY "visit_baa_anon_select" ON public."reviews" AS PERMISSIVE FOR SELECT TO "anon"
  USING ((((status = 'published'::text) AND ( SELECT private.is_public_listing(reviews.listing_id) AS is_public_listing))));

-- room_availability: room_availability_calendar_select, room_availability_public_select
DROP POLICY "room_availability_calendar_select" ON public."room_availability";
DROP POLICY "room_availability_public_select" ON public."room_availability";
CREATE POLICY "visit_baa_authenticated_select" ON public."room_availability" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((( SELECT private.has_room_permission(room_availability.room_id, 'calendar'::text) AS has_room_permission) OR ( SELECT private.is_admin() AS is_admin))) OR (((available_date >= CURRENT_DATE) AND (NOT is_blocked) AND (EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_availability.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing)))))));
CREATE POLICY "visit_baa_anon_select" ON public."room_availability" AS PERMISSIVE FOR SELECT TO "anon"
  USING ((((available_date >= CURRENT_DATE) AND (NOT is_blocked) AND (EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_availability.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing)))))));

-- room_images: room_images_business_content_select, room_images_public_select
DROP POLICY "room_images_business_content_select" ON public."room_images";
DROP POLICY "room_images_public_select" ON public."room_images";
CREATE POLICY "visit_baa_authenticated_select" ON public."room_images" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_room_permission(room_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))) OR ((EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_images.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing))))));
CREATE POLICY "visit_baa_anon_select" ON public."room_images" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_images.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing))))));

-- room_rate_calendar: room_rate_calendar_calendar_select, room_rate_calendar_public_select
DROP POLICY "room_rate_calendar_calendar_select" ON public."room_rate_calendar";
DROP POLICY "room_rate_calendar_public_select" ON public."room_rate_calendar";
CREATE POLICY "visit_baa_authenticated_select" ON public."room_rate_calendar" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((( SELECT private.has_room_permission(room_rate_calendar.room_id, 'calendar'::text) AS has_room_permission) OR ( SELECT private.is_admin() AS is_admin))) OR ((EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_rate_calendar.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing))))));
CREATE POLICY "visit_baa_anon_select" ON public."room_rate_calendar" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_rate_calendar.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing))))));

-- room_rate_plans: room_rate_plans_business_content_select, room_rate_plans_public_select
DROP POLICY "room_rate_plans_business_content_select" ON public."room_rate_plans";
DROP POLICY "room_rate_plans_public_select" ON public."room_rate_plans";
CREATE POLICY "visit_baa_authenticated_select" ON public."room_rate_plans" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_room_permission(room_id, 'content'::text, (select auth.uid())) OR private.has_room_permission(room_id, 'calendar'::text, (select auth.uid())) OR private.is_admin((select auth.uid())))) OR ((is_active AND (EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_rate_plans.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing)))))));
CREATE POLICY "visit_baa_anon_select" ON public."room_rate_plans" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((is_active AND (EXISTS ( SELECT 1
   FROM accommodation_rooms r
  WHERE ((r.id = room_rate_plans.room_id) AND r.is_active AND ( SELECT private.is_public_listing(r.listing_id) AS is_public_listing)))))));

-- service_categories: service_categories_admin_all, service_categories_public_read
DROP POLICY "service_categories_admin_all" ON public."service_categories";
DROP POLICY "service_categories_public_read" ON public."service_categories";
CREATE POLICY "visit_baa_authenticated_select" ON public."service_categories" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)) OR ((is_active OR ( SELECT private.is_admin() AS is_admin))));
CREATE POLICY "visit_baa_authenticated_insert" ON public."service_categories" AS PERMISSIVE FOR INSERT TO "authenticated"
  WITH CHECK ((( SELECT private.is_admin() AS is_admin)));
CREATE POLICY "visit_baa_authenticated_update" ON public."service_categories" AS PERMISSIVE FOR UPDATE TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)))
  WITH CHECK ((( SELECT private.is_admin() AS is_admin)));
CREATE POLICY "visit_baa_authenticated_delete" ON public."service_categories" AS PERMISSIVE FOR DELETE TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)));
CREATE POLICY "visit_baa_anon_select" ON public."service_categories" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((is_active OR ( SELECT private.is_admin() AS is_admin))));

-- transfer_route_details: transfer_routes_content_select, transfer_routes_public_select
DROP POLICY "transfer_routes_content_select" ON public."transfer_route_details";
DROP POLICY "transfer_routes_public_select" ON public."transfer_route_details";
CREATE POLICY "visit_baa_authenticated_select" ON public."transfer_route_details" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING (((private.has_listing_permission(listing_id, 'content'::text, ( SELECT auth.uid() AS uid)) OR private.is_admin(( SELECT auth.uid() AS uid)))) OR ((is_active AND ( SELECT private.is_public_listing(transfer_route_details.listing_id) AS is_public_listing))));
CREATE POLICY "visit_baa_anon_select" ON public."transfer_route_details" AS PERMISSIVE FOR SELECT TO "anon"
  USING (((is_active AND ( SELECT private.is_public_listing(transfer_route_details.listing_id) AS is_public_listing))));

-- transport_locations: transport_locations_admin_all, transport_locations_operator_insert_dynamic, transport_locations_operator_update_own_dynamic, transport_locations_public_read
DROP POLICY "transport_locations_admin_all" ON public."transport_locations";
DROP POLICY "transport_locations_operator_insert_dynamic" ON public."transport_locations";
DROP POLICY "transport_locations_operator_update_own_dynamic" ON public."transport_locations";
DROP POLICY "transport_locations_public_read" ON public."transport_locations";
CREATE POLICY "visit_baa_authenticated_select" ON public."transport_locations" AS PERMISSIVE FOR SELECT TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)) OR (is_active));
CREATE POLICY "visit_baa_authenticated_insert" ON public."transport_locations" AS PERMISSIVE FOR INSERT TO "authenticated"
  WITH CHECK ((( SELECT private.is_admin() AS is_admin)) OR ((( SELECT private.is_operator() AS is_operator) AND (NOT is_permanent) AND (location_type = ANY (ARRAY['route_point'::text, 'meeting_point'::text, 'accommodation'::text])) AND (created_by = (select auth.uid())))));
CREATE POLICY "visit_baa_authenticated_update" ON public."transport_locations" AS PERMISSIVE FOR UPDATE TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)) OR ((( SELECT private.is_operator() AS is_operator) AND (NOT is_permanent) AND (created_by = (select auth.uid())))))
  WITH CHECK ((( SELECT private.is_admin() AS is_admin)) OR ((( SELECT private.is_operator() AS is_operator) AND (NOT is_permanent) AND (created_by = (select auth.uid())))));
CREATE POLICY "visit_baa_authenticated_delete" ON public."transport_locations" AS PERMISSIVE FOR DELETE TO "authenticated"
  USING ((( SELECT private.is_admin() AS is_admin)));
CREATE POLICY "visit_baa_anon_select" ON public."transport_locations" AS PERMISSIVE FOR SELECT TO "anon"
  USING ((is_active));

ALTER POLICY "enquiry_messages_participant_insert" ON public."enquiry_messages"
  WITH CHECK (((sender_id = (select auth.uid())) AND ( SELECT private.can_access_enquiry(enquiry_messages.enquiry_id) AS can_access_enquiry)));

ALTER POLICY "external_transport_operator_read" ON public."external_transport_bookings"
  USING (( SELECT private.has_business_permission(external_transport_bookings.business_id, 'reservations'::text, (select auth.uid())) AS has_business_permission));

ALTER POLICY "reviews_traveler_insert" ON public."reviews"
  WITH CHECK ((traveler_id = (select auth.uid())));

ALTER POLICY "saved_listings_own_all" ON public."saved_listings"
  USING (((user_id = (select auth.uid())) AND ( SELECT private.is_traveler() AS is_traveler)))
  WITH CHECK (((user_id = (select auth.uid())) AND ( SELECT private.is_traveler() AS is_traveler) AND ( SELECT private.is_public_listing(saved_listings.listing_id) AS is_public_listing)));

ALTER POLICY "traveler_profiles_own_or_admin" ON public."traveler_profiles"
  USING ((((user_id = (select auth.uid())) AND ( SELECT private.is_traveler() AS is_traveler)) OR ( SELECT private.is_admin() AS is_admin)))
  WITH CHECK ((((user_id = (select auth.uid())) AND ( SELECT private.is_traveler() AS is_traveler)) OR ( SELECT private.is_admin() AS is_admin)));

ALTER POLICY "trip_booking_batches_traveler_select" ON public."trip_booking_batches"
  USING (((traveler_id = (select auth.uid())) AND ( SELECT private.is_traveler() AS is_traveler)));

ALTER POLICY "trip_items_own_all" ON public."trip_items"
  USING ((( SELECT private.is_traveler() AS is_traveler) AND (EXISTS ( SELECT 1
   FROM trips t
  WHERE ((t.id = trip_items.trip_id) AND (t.user_id = (select auth.uid())))))))
  WITH CHECK ((( SELECT private.is_traveler() AS is_traveler) AND (EXISTS ( SELECT 1
   FROM trips t
  WHERE ((t.id = trip_items.trip_id) AND (t.user_id = (select auth.uid()))))) AND ( SELECT private.is_public_listing(trip_items.listing_id) AS is_public_listing)));

ALTER POLICY "trip_requirements_owner_all" ON public."trip_requirements"
  USING ((EXISTS ( SELECT 1
   FROM trips trip
  WHERE ((trip.id = trip_requirements.trip_id) AND (trip.user_id = (select auth.uid())) AND ( SELECT private.is_traveler() AS is_traveler)))))
  WITH CHECK ((EXISTS ( SELECT 1
   FROM trips trip
  WHERE ((trip.id = trip_requirements.trip_id) AND (trip.user_id = (select auth.uid())) AND ( SELECT private.is_traveler() AS is_traveler)))));

ALTER POLICY "trips_own_all" ON public."trips"
  USING (((user_id = (select auth.uid())) AND ( SELECT private.is_traveler() AS is_traveler)))
  WITH CHECK (((user_id = (select auth.uid())) AND ( SELECT private.is_traveler() AS is_traveler)));
