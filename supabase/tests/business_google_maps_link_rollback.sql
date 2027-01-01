-- Local-only rollback test: enforce link validation and verified visibility.
begin;
do $$
declare b_id uuid;
begin
 select id into strict b_id from public.businesses where business_name='Visit Baa QA Local CI 1';
 update public.businesses set google_maps_url='https://maps.app.goo.gl/Test123?g_st=ic' where id=b_id;
 if exists(select 1 from public.public_businesses where id=b_id) then raise exception 'QA business unexpectedly public';end if;
 update private.qa_business_visibility set is_hidden=false where business_id=b_id;
 if not exists(select 1 from public.public_businesses where id=b_id and google_maps_url='https://maps.app.goo.gl/Test123?g_st=ic') then raise exception 'Public verified map link is missing';end if;
 begin
  update public.businesses set google_maps_url='https://google.com.evil.invalid/maps?q=5,73' where id=b_id;
  raise exception 'Unsafe link accepted';
 exception when check_violation then null;
 end;
 update public.businesses set google_maps_url=null where id=b_id;
end $$;
rollback;
