# وصّلها (WSLHA)

A ride-hailing, delivery, and local-marketplace super-app for Damietta, Egypt — one account and one wallet across rides, airport transfers, food/goods delivery, and a second-hand marketplace, for customers, drivers, and merchants alike.

**Live site:** https://wslha.co

## What's in this repo

- **`src/`** — the Astro web app: the public marketing/booking site, the customer/driver/merchant web dashboards, and the admin control panel (`src/pages/admin.astro`), plus `/api/*` server routes for session-token-verified actions.
- **`flutter_app/`** — the native customer, driver, and merchant mobile apps (Flutter), distributed as direct APK downloads (see `public/downloads/`).
- **`db/`** — every schema change as a standalone, numbered SQL migration (`security-N-*.sql`), applied directly to the Supabase Postgres project. There's no ORM — `db/` is the schema's source of truth.
- **`design/`** — Tailwind-based design source for the marketing pages.

## Tech stack

- **Web:** [Astro](https://astro.build) + [Preact](https://preactjs.com), deployed on [Vercel](https://vercel.com)
- **Mobile:** [Flutter](https://flutter.dev)
- **Backend:** [Supabase](https://supabase.com) (Postgres, a custom phone + password + email-OTP auth flow, Storage, Realtime)

## Local development

```bash
npm install
npm run dev       # astro dev — the web app at localhost:4321
npm run build     # production build
```

You'll need a `.env` with `PUBLIC_SB_URL` / `PUBLIC_SB_KEY` pointing at a Supabase project with the `db/` migrations applied, in order.

For the mobile apps, see `MOBILE_APP.md`.

## More docs

- `MOBILE_APP.md` — building and running the Flutter apps
- `ADMIN_DASHBOARD.md` — using the admin control panel
- `DEPLOYMENT.md` / `COMPLETE_SETUP.md` — deployment & environment setup (predates the move to Vercel — some steps reference Firebase, which is no longer the web deploy target)
- `EMAIL_SETUP.md`, `PAYMOB_SETUP.md` — integration-specific setup
