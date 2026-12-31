-- Disposable local CI database only. Never execute against a hosted project.
-- Dedicated synthetic businesses support rollback-only workflow regression tests.
begin;
do $$
declare i integer; u uuid; b_id uuid;
begin
  update private.notification_delivery_config set enabled=false,edge_function_url=null;
  perform set_config('request.jwt.claim.sub','cabb0000-0000-4000-8000-000000000001',true);
  perform set_config('request.jwt.claims','{"sub":"cabb0000-0000-4000-8000-000000000001","role":"authenticated"}',true);
  for i in 1..4 loop
    u:=gen_random_uuid();
    insert into auth.users(id,email,raw_user_meta_data)
    values(u,'local-ci-operator-'||i||'@example.invalid',
      jsonb_build_object('account_type','operator','full_name','Local CI Operator '||i,
        'phone','+960 7770000','business_name','Visit Baa QA Local CI '||i,
        'registration_number','LOCAL-CI-REG-'||i,'operator_category','guesthouse_hotel',
        'island','Dharavandhoo','business_address','Local test fixture only',
        'description','Synthetic accommodation business for offline database testing only.',
        'accuracy_confirmed',true,'terms_accepted',true));
    select id into b_id from public.businesses where owner_id=u;
    if b_id is null then raise exception 'Local QA business creation failed';end if;
    perform public.admin_review_business(b_id,'verified','Local CI test fixture only');
  end loop;
end $$;
commit;
