// Entry point of the `pos` Edge Function (deployed with verify_jwt = false; handler.ts checks
// the app key itself). See handler.ts for the routes and docs/backend-api.md for the contract.
import { liveFetchDeps } from './fetch_page.ts';
import { makeHandler } from './handler.ts';
import { liveStore } from './store.ts';

const store = liveStore(Deno.env.get('SUPABASE_URL') ?? '', Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '');
Deno.serve(makeHandler({ store, fetchDeps: liveFetchDeps }));
