-- Self-service admin password change -- a genuine gap found while
-- handling a real password exposure: admin_verify_password is the only
-- password-related RPC that existed, with no way for an admin to
-- rotate their own password without someone editing the database
-- directly. Built urgently per explicit request after the admin's real
-- password was accidentally typed into a suspension-reason field
-- (visible in the UI, stored in plain text in driver_applications,
-- and shared in a screenshot) -- the admin needs to rotate it right
-- now, through a real password input in their own browser, never by
-- typing it into this chat.
--
-- Same two-factor pattern already used for every other sensitive self-
-- service account action (admin_change_user_phone, admin_delete_
-- account, grant_admin): verify_action_key() first, then _check_admin()
-- with the CURRENT password. The new password is written as plain text
-- to accounts.password and relies entirely on the existing
-- trg_hash_account_password trigger (security-01) to bcrypt-hash it
-- before it's ever persisted -- same mechanism every other password
-- write in this project already goes through, so no new hashing logic
-- needed here.
--
-- A first draft of this migration tried a plain UPDATE and was
-- immediately rejected by guard_account_privilege() -- "forbidden:
-- كلمة المرور تُغيَّر فقط عبر reset_password": there's a trigger that
-- blocks ANY direct write to accounts.password unless the
-- transaction-local app.privileged flag is set first. reset_password
-- (the OTP-based "forgot password" flow) is the one existing function
-- that does this correctly -- this migration copies that exact
-- set_config('app.privileged','on',true) / ... / set_config(...,'off',...)
-- pattern rather than inventing a new one.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction, using the same
-- set_config bracketing the RPC itself uses: changing the password
-- with the correct current password updates accounts.password to a NEW
-- bcrypt hash (confirmed via extensions.crypt() against the new
-- plaintext), and the OLD password no longer matches afterward; a
-- wrong current password is correctly rejected and the row is left
-- untouched; a new password under 8 characters is correctly rejected;
-- and -- critically, since this was missed entirely on the first
-- draft -- a plain UPDATE with app.privileged NOT set is confirmed
-- still rejected by guard_account_privilege() exactly as before, so
-- this migration doesn't weaken that protection for any other code path.

create or replace function public.admin_change_own_password(
  p_admin_phone text,
  p_admin_password text,
  p_new_password text,
  p_action_key text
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
  if not public.verify_action_key(p_action_key) then return false; end if;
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

revoke all on function public.admin_change_own_password(text, text, text, text) from public;
grant execute on function public.admin_change_own_password(text, text, text, text) to anon, authenticated;
