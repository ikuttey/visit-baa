-- CI ONLY. Copy this file into the disposable runner's migrations directory
-- immediately BEFORE 20260821190516. Never apply it to any hosted project.
-- The historical backfill requires an existing administrator even on an empty
-- database. Direct local Auth insert does not send an email or set a password.
insert into auth.users(id,email,raw_user_meta_data)
values('cabb0000-0000-4000-8000-000000000001','local-ci-admin@example.invalid',
       '{"account_type":"traveler","full_name":"Local CI Administrator","phone":"+960 7770000"}');
insert into public.user_roles(user_id,role)
values('cabb0000-0000-4000-8000-000000000001','admin') on conflict do nothing;
