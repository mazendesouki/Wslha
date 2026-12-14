// Shared Supabase client WITH session management (Auth migration).
// Use this for anything that needs the signed-in user's session/JWT.
// The old anon-only `fetch(SB_URL, { headers: SB_H })` calls still work
// during the migration; they will be replaced phase by phase.
import { createClient } from '@supabase/supabase-js';

export const SB_URL = 'https://vtikgyiopkjnrwlqnmfx.supabase.co';
export const SB_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';

export const supabase = createClient(SB_URL, SB_KEY, {
  auth: {
    persistSession: true,
    autoRefreshToken: true,
    detectSessionInUrl: false,
    storageKey: 'wslha_auth',
  },
});
