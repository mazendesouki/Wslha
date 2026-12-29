-- Fix: Supabase's security advisor flagged every marketplace function as
-- "SECURITY DEFINER callable by anon/authenticated via RPC". The
-- admin_marketplace_* ones are expected/by-design (phone+password-gated
-- via _check_admin, same pattern as every other admin_* RPC in this
-- codebase). But two internal helpers were never meant to be called
-- directly as RPCs — _marketplace_get_or_create_cart (a private cart
-- helper) and _marketplace_settle_on_order_delivered (a trigger
-- function) — and marketplace_settle_seller_order (fund release) must
-- never be client-triggerable directly either, only reached via
-- marketplace_seller_update_fulfillment or the delivery trigger.
-- Revoking EXECUTE from anon/authenticated/public doesn't break the
-- internal perform/call chains between SECURITY DEFINER functions —
-- those run with the owning role's privileges, not the original
-- caller's, so only the function owner needs EXECUTE rights. Verified
-- live after applying: anon gets permission denied calling
-- marketplace_settle_seller_order directly, while the normal
-- checkout → delivery → settlement flow still works end to end.
revoke execute on function public._marketplace_get_or_create_cart(text) from anon, authenticated, public;
revoke execute on function public._marketplace_settle_on_order_delivered() from anon, authenticated, public;
revoke execute on function public.marketplace_settle_seller_order(uuid) from anon, authenticated, public;
