-- Self-service change of the separate "action security key"
-- (verify_action_key / app_settings.key = 'action_security_key') --
-- same gap as admin_change_own_password (security-287): this secret
-- had no way to be rotated except by someone editing app_settings
-- directly. It gates every sensitive self-service admin action
-- (admin_change_user_phone, admin_delete_account, grant_admin,
-- admin_change_own_password) and is deliberately kept SEPARATE from
-- the login password, so changing it needs its own RPC rather than
-- reusing admin_change_own_password.
--
-- Two-factor like every other sensitive action here: the CURRENT
-- action key (via verify_action_key) plus the admin's login password
-- (via _check_admin) -- so knowing only one of the two secrets isn't
-- enough to rotate the other.
--
-- app_settings has no privilege-guard trigger like accounts.password
-- does (confirmed via information_schema.triggers -- the only trigger
-- on this table only touches payment-wallet keys), so a plain UPDATE
-- is fine; no set_config('app.privileged', ...) bracketing needed
-- here.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction: a correct current
-- key + correct password produces a new, verifiably-different bcrypt
-- hash in app_settings, and the OLD key no longer verifies against it
-- afterward; a wrong current key is rejected and the row is left
-- untouched; a new key under 8 characters is rejected.

create or replace function public.admin_change_action_key(
  p_admin_phone text,
  p_admin_password text,
  p_current_action_key text,
  p_new_action_key text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not public.verify_action_key(p_current_action_key) then return false; end if;
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;

  if p_new_action_key is null or length(p_new_action_key) < 8 then
    raise exception 'مفتاح الأمان الجديد لازم يكون 8 أحرف على الأقل' using errcode = '23514';
  end if;

  update public.app_settings
     set value = extensions.crypt(p_new_action_key, extensions.gen_salt('bf')),
         updated_at = now()
   where key = 'action_security_key';
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'action_key_setting_missing';
  end if;
  return true;
end;
$function$;

revoke all on function public.admin_change_action_key(text, text, text, text) from public;
grant execute on function public.admin_change_action_key(text, text, text, text) to anon, authenticated;
