-- Preserve owner/admin authorization; normalize the Auth varchar return to declared text.
CREATE OR REPLACE FUNCTION public.owner_list_business_staff(p_business_id uuid)
 RETURNS TABLE(user_id uuid, full_name text, email text, role text, is_active boolean, created_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not exists(select 1 from public.businesses b where b.id=p_business_id and (b.owner_id=auth.uid() or private.is_admin(auth.uid()))) then
    raise exception 'Only the business owner can manage staff';
  end if;
  return query
  select bs.user_id,coalesce(p.full_name::text,''),coalesce(u.email::text,''),bs.role,bs.is_active,bs.created_at
  from public.business_staff bs
  join auth.users u on u.id=bs.user_id
  left join public.profiles p on p.id=bs.user_id
  where bs.business_id=p_business_id
  order by bs.created_at;
end;
$function$;
