-- Synthetic membership only; all changes are rolled back. No emails or customer records.
begin;
do $qa$
declare b_id uuid; owner_id_v uuid; staff_id uuid; outsider_id uuid; r text; perm text; allowed boolean; denied boolean;
begin
 select b.id,b.owner_id into b_id,owner_id_v from public.businesses b
 where b.business_name like 'Visit Baa QA%' and b.status='verified' and b.is_active order by b.id limit 1;
 select b.owner_id into staff_id from public.businesses b
 where b.business_name like 'Visit Baa QA%' and b.status='verified' and b.owner_id<>owner_id_v
 and not exists(select 1 from public.business_staff s where s.business_id=b_id and s.user_id=b.owner_id)
 and not exists(select 1 from public.user_roles ur where ur.user_id=b.owner_id and ur.role='admin')
 order by b.id limit 1;
 select b.owner_id into outsider_id from public.businesses b where b.business_name like 'Visit Baa QA%' and b.owner_id not in(owner_id_v,staff_id)
 and not exists(select 1 from public.business_staff s where s.business_id=b_id and s.user_id=b.owner_id and s.is_active)
 and not exists(select 1 from public.user_roles ur where ur.user_id=b.owner_id and ur.role='admin') order by b.id limit 1;
 if b_id is null or staff_id is null or outsider_id is null then raise exception 'Dedicated QA fixture unavailable';end if;
 insert into public.business_staff(business_id,user_id,role) values(b_id,staff_id,'manager');
 foreach r in array array['manager','reservations','content','finance'] loop
   update public.business_staff set role=r where business_id=b_id and user_id=staff_id;
   foreach perm in array array['reservations','messages','calendar','analytics','finance','content','arrival','staff_admin'] loop
     allowed:=r='manager' or (r='reservations' and perm in ('reservations','messages','calendar','analytics'))
       or (r='content' and perm in ('content','arrival')) or (r='finance' and perm in ('finance','analytics'));
     if private.has_business_permission(b_id,perm,staff_id) is distinct from allowed then raise exception 'Permission mismatch: % %',r,perm;end if;
     if private.has_business_permission(b_id,perm,outsider_id) then raise exception 'Outsider granted %',perm;end if;
     if not private.has_business_permission(b_id,perm,owner_id_v) then raise exception 'Owner denied %',perm;end if;
   end loop;
   perform set_config('request.jwt.claim.sub',staff_id::text,true);
   perform set_config('request.jwt.claims',json_build_object('sub',staff_id,'role','authenticated')::text,true);
   execute 'set local role authenticated';
   if not exists(select 1 from public.operator_accessible_businesses() where id=b_id and access_role=r)
      then raise exception 'Membership not visible to %',r;end if;
   denied:=false;
   begin
     perform public.owner_list_business_staff(b_id);
   exception when others then
     if sqlerrm like '%Only the business owner%' then denied:=true; else raise;end if;
   end;
   if not denied then raise exception '% can access owner-only staff list',r;end if;
   execute 'reset role';
 end loop;
 perform set_config('request.jwt.claim.sub',owner_id_v::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',owner_id_v,'role','authenticated')::text,true);
 execute 'set local role authenticated';
 if not exists(select 1 from public.owner_list_business_staff(b_id) where user_id=staff_id and role='finance')
 then raise exception 'Owner cannot see the synthetic staff member';end if;
 perform public.owner_update_business_staff(b_id,staff_id,'finance',false);
 perform set_config('request.jwt.claim.sub',staff_id::text,true);
 perform set_config('request.jwt.claims',json_build_object('sub',staff_id,'role','authenticated')::text,true);
 if exists(select 1 from public.operator_accessible_businesses() where id=b_id)
 then raise exception 'Revoked member still accesses business';end if;
 execute 'reset role';
 if private.has_business_permission(b_id,'finance',staff_id) then raise exception 'Revoked member retains finance permission';end if;
end;
$qa$;
rollback;
