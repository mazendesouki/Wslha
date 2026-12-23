-- Break the circular lockout between the login password and the
-- action security key, per explicit request after hitting it live:
-- admin_change_own_password (security-287) required the CURRENT
-- action key in addition to the current password, and
-- admin_change_action_key (security-289) required the CURRENT
-- password in addition to the current key -- so forgetting EITHER
-- secret made BOTH self-service recovery paths dead ends at once,
-- with no way out except someone resetting one of them directly in
-- the database (which happened twice in the same session).
--
-- Fix: admin_change_own_password now only needs the current password
-- (already full proof of identity for changing it -- the same
-- standard "type your current password to set a new one" pattern
-- used everywhere, no different secret required). It no longer
-- touches the action key at all.
--
-- admin_change_action_key (security-289) is UNCHANGED and still
-- requires both the current key and the current password -- that is
-- not circular: rotating a secret by proving you know that same
-- secret (plus the password as a second factor) is the normal,
-- expected shape for changing a credential. The only actual cycle was
-- the password side depending on the key, which this migration
-- removes.
--
-- Signature changes (4 params -> 3, p_action_key dropped), so the old
-- overload is explicitly dropped first per this project's established
-- convention, then recreated.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction: a correct
-- current password still produces a new, verifiably-different bcrypt
-- hash with no action key involved at all; a wrong current password
-- is still rejected; a sub-8-character new password is still
-- rejected; confirmed via pg_get_function_identity_arguments that
-- exactly one overload exists afterward.

drop function if exists public.admin_change_own_password(text, text, text, text);

create or replace function public.admin_change_own_password(
  p_admin_phone text,
  p_admin_password text,
  p_new_password text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_local text;
  v_intl  text;
  v_rows  int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;

  if p_new_password is null or length(p_new_password) < 8 then
    raise exception 'كلمة المرور الجديدة لازم تكون 8 أحرف على الأقل' using errcode = '23514';
  end if;

  v_local := case when p_admin_phone like '+20%' then '0'||substr(p_admin_phone,4) else p_admin_phone end;
  v_intl  := case when p_admin_phone like '0%'   then '+2'||p_admin_phone           else p_admin_phone end;

  perform set_config('app.privileged', 'on', true);
  update public.accounts
     set password = p_new_password
   where phone in (p_admin_phone, v_local, v_intl) and role = 'admin';
  get diagnostics v_rows = row_count;
  perform set_config('app.privileged', 'off', true);

  if v_rows = 0 then
    raise exception 'account_not_found';
  end if;
  return true;
end;
$function$;

revoke all on function public.admin_change_own_password(text, text, text) from public;
grant execute on function public.admin_change_own_password(text, text, text) to anon, authenticated;
