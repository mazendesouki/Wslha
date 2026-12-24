-- merchant_get_collections: a dedicated, UNFILTERED read for the merchant's
-- own collection-management UI in merchant-dashboard.astro. Deliberately
-- NOT reusing get_store_merchandising (security-292) here: that one only
-- includes available products (correct for the public storefront, which
-- shouldn't show an unavailable item), but a merchant managing a
-- collection needs to see EVERY product currently assigned to it,
-- available or not -- otherwise a temporarily-unavailable product would
-- silently vanish from the merchant's view, and the next
-- merchant_set_collection_items save (which replaces full membership)
-- would permanently drop it from the collection without the merchant
-- ever having chosen to remove it.
--
-- Returns product ids only (not full product rows) -- the dashboard
-- already holds the full product list client-side and just needs to know
-- which ids belong to which collection, in what order.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction: a wrong owner_phone
-- gets an empty array back; an unavailable product assigned to a
-- collection still appears in its product_ids.

create or replace function public.merchant_get_collections(
  p_merchant_phone text,
  p_store_id text
) returns jsonb
language sql
stable
set search_path to 'public', 'extensions'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', c.id,
    'name', c.name,
    'sort_order', c.sort_order,
    'product_ids', coalesce((
      select jsonb_agg(sci.product_id order by sci.sort_order)
        from public.store_collection_items sci
       where sci.collection_id = c.id
    ), '[]'::jsonb)
  ) order by c.sort_order), '[]'::jsonb)
  from public.store_collections c
  where c.store_id = p_store_id
    and exists (
      select 1 from public.stores s
       where s.id = p_store_id
         and s.owner_phone in (p_merchant_phone,
                               case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                               case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
    );
$function$;

revoke all on function public.merchant_get_collections(text, text) from public;
grant execute on function public.merchant_get_collections(text, text) to anon, authenticated;
