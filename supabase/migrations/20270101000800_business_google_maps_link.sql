-- Optional public business location links; no third-party geocoding or URL fetching.
alter table public.businesses add column google_maps_url text;
alter table public.businesses add constraint businesses_google_maps_url_valid check (
 google_maps_url is null or (char_length(google_maps_url)<=2048
 and google_maps_url !~ '[[:cntrl:]\\]'
 and google_maps_url ~ '^https://((www\.google\.com|google\.com)/maps(/|\?|#|$)|maps\.google\.com(/|\?|#|$)|maps\.app\.goo\.gl/[A-Za-z0-9]+(/?)([?#]|$)|goo\.gl/maps/[A-Za-z0-9]+(/?)([?#]|$))')
);
-- Table RLS still controls ownership and public visibility.
grant select (google_maps_url) on public.businesses to anon;
grant insert (google_maps_url), update (google_maps_url) on public.businesses to authenticated;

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
    COALESCE(s.service_category_names, '{}'::text[]) AS service_category_names,
    b.google_maps_url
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

