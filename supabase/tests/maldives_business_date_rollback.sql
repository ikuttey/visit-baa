-- Local/staging Supabase only. Fixed instants, no data writes.
begin;
set local timezone='UTC';
do $qa$
begin
  if private.maldives_today('2026-12-31 19:30:00+00'::timestamptz) <> date '2027-01-01' then raise exception '00:30 Maldives incorrect'; end if;
  if private.maldives_today('2026-12-31 23:59:00+00'::timestamptz) <> date '2027-01-01' then raise exception '04:59 Maldives incorrect'; end if;
  if private.maldives_today('2027-01-01 00:00:00+00'::timestamptz) <> date '2027-01-01' then raise exception '05:00 Maldives incorrect'; end if;
  if private.maldives_today('2026-12-31 18:59:59+00'::timestamptz) <> date '2026-12-31' then raise exception 'Before Maldives midnight incorrect'; end if;
  if private.maldives_today('2026-12-31 19:00:00+00'::timestamptz) <> date '2027-01-01' then raise exception 'Maldives midnight incorrect'; end if;
end;$qa$;
set local timezone='America/Los_Angeles';
do $qa$
begin
  if private.maldives_today('2026-12-31 19:30:00+00'::timestamptz) <> date '2027-01-01' then raise exception 'Session timezone changed Maldives date'; end if;
end;$qa$;
rollback;
