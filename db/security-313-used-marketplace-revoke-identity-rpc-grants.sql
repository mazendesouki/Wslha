-- Phase 5 code review finding: the /api/used-goods/* routes verify the
-- caller's phone via access token, but every customer-identity-bearing
-- RPC they call was still directly executable by anon/authenticated
-- with an arbitrary p_customer_phone/p_buyer_phone/p_reporter_phone —
-- the app-layer check was a no-op since the DB layer never enforced it.
-- Revoking EXECUTE here makes the API routes (which now call via the
-- service-role key, see lib/session.ts svc()) the only path in; same
-- fix shape as security-311.
revoke execute on function public.marketplace_toggle_favorite(text, uuid) from anon, authenticated, public;
revoke execute on function public.marketplace_toggle_follow(text, text) from anon, authenticated, public;
revoke execute on function public.marketplace_make_offer(uuid, text, numeric, text) from anon, authenticated, public;
revoke execute on function public.marketplace_ask_question(uuid, text, text) from anon, authenticated, public;
revoke execute on function public.marketplace_report_product(text, uuid, text) from anon, authenticated, public;
revoke execute on function public.marketplace_add_to_cart(text, uuid, integer, text) from anon, authenticated, public;
revoke execute on function public.marketplace_remove_cart_item(text, uuid) from anon, authenticated, public;
revoke execute on function public.marketplace_get_cart(text) from anon, authenticated, public;
revoke execute on function public.marketplace_my_favorite_ids(text) from anon, authenticated, public;
revoke execute on function public.marketplace_my_following_phones(text) from anon, authenticated, public;
revoke execute on function public.marketplace_checkout(text, text, text, text, double precision, double precision, text) from anon, authenticated, public;
