import { makeHandler } from './handler.ts';
import { liveStore } from './store.ts';

const store = liveStore(Deno.env.get('SUPABASE_URL') ?? '', Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '');
Deno.serve(makeHandler(store));
