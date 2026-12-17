# WSLHA Architecture Audit — Tight Coupling, Circular Dependencies & Spaghetti Code

**Date:** 2026-12-17
**Scope:** Full repository — `flutter_app/lib/` (179 Dart files), `src/` (111 Astro/TS web files), `db/*.sql` + root `*.sql` (268+ migrations), `server/` (tiny push-notification microservice, out of scope — no app logic).
**Method:** Deterministic static-analysis pass (import-graph construction, fan-in/fan-out metrics, cycle detection via Tarjan's SCC, file-size census, SQL migration churn count) cross-checked by 5 independent read-only investigation passes into the code itself (god-screen decomposition, cross-file/cross-platform duplication, core-layer DIP violations, web coupling, DB trigger/function coupling). **No files were modified, deleted, or rewritten in producing this report.**

---

## 1. Executive Summary

WSLHA is architecturally sound in one specific sense — there are **zero literal circular file imports** anywhere in the Dart or TypeScript import graphs (confirmed by exhaustive Tarjan strongly-connected-components analysis over 772 Dart edges and 152 web edges). The codebase does not have a classic "A imports B imports A" compile error waiting to happen.

But that clean result is misleading. The real problems are one level up:

1. **Module-level circular coupling.** `features/rides` and `features/driver` depend on each other; `features/rides` and `features/airport` depend on each other. This happens because several cross-cutting services (`fare_calculator.dart`, `directions_service.dart`, `places_service.dart`, `quality_tier.dart`, `address_field.dart`, `ride_repository.dart`) are physically parked inside the `rides/` feature folder even though `driver/` and `airport/` depend on them just as heavily — they're shared infrastructure wearing a feature's clothes.
2. **A handful of god files carry outsized blast radius.** `driver_home_screen.dart` is 3,310 lines and imports 39 other files. `rides_screen.dart`'s `build()` method alone is 525 lines. `src/lib/session.ts` is imported by 46 of ~111 web files (41% of the entire web app) and mixes five unrelated concerns in one module.
3. **The same business rules are independently reimplemented 2–4 times** — most seriously, ride-fare pricing exists as separate, drift-prone copies in Postgres, two Dart files, and two TypeScript files, with a **documented past production incident** where a customer was quoted one price and charged another because the copies disagreed.
4. **Nothing sits between repositories and the Supabase SDK.** `sb` (the raw `SupabaseClient`) is imported directly by 38 files; there is no interface, so every repository is hard-wired to the vendor SDK with no seam for testing or swapping.
5. **At the database layer, the single most-churned function in the project's history (`guard_ride_fare`, rewritten 16 times) is an undeclared shared contract**: four unrelated modules (price negotiation, loyalty points, coupon redemption, commission settlement) blindly trust its output column (`rides.fare`) with no shared validation layer, and several `AFTER` triggers silently move money or change pricing/dispatch eligibility with zero visibility from any Flutter or web code path.

None of this is exotic — it's the ordinary erosion pattern of a fast-moving single-maintainer app with 268+ sequential migrations and three client surfaces (customer/driver/merchant Flutter + web). The good news is that the fixes are incremental and don't require a rewrite (see §6).

---

## 2. Dependency Map

### 2.1 Headline numbers

| Graph | Files | Internal import edges | File-level cycles found |
|---|---|---|---|
| Flutter (`flutter_app/lib/`) | 179 | 772 | **0** |
| Web (`src/`) | 111 | 152 | **0** |
| DB (`db/*.sql` + root) | 268+ migrations | N/A (SQL, not import-based) | — |

### 2.2 Module-level dependency graph (Flutter)

Aggregating file-level imports up to feature-directory granularity surfaces what file-level analysis hides:

```
                    ┌──────────┐
      (69 edges)    │   core   │  ← everything depends on core (expected)
   ┌───────────────▶│          │◀────────────────────────────┐
   │                └────┬─────┘                              │
   │                     │ 2 edges (VIOLATION — core          │
   │                     │ should never depend on a feature)  │
   │                     ▼                                     │
   │          features/safety, features/orders                │
   │                                                            │
┌──┴───────────┐  7 edges   ┌───────────────┐  8 edges   ┌────┴──────────┐
│features/driver│──────────▶│ features/rides │◀───────────│features/airport│
│               │◀──────────│                │────────────▶│               │
└───────────────┘  (reverse)└───────────────┘  2 edges    └───────────────┘
     via driver_home_screen.dart importing         via fare_calculator.dart /
     rides/fare_calculator.dart, directions_        ride_tracking_screen.dart
     service.dart, places_service.dart,             importing airport/airport_fare.dart
     ride_chat_screen.dart, ride_repository.dart;
     REVERSE: ride_tracking_screen.dart imports
     driver/driver_repository.dart
```

**Confirmed layering violations (core → feature, the wrong direction):**

| Core file | Imports feature | Why |
|---|---|---|
| `core/sos_service.dart` | `features/safety/emergency_contacts_repository.dart` | Needs the emergency-contact list to build the SOS SMS recipient set |
| `core/invoice_text.dart` | `features/orders/orders_repository.dart` (for `statusAr`) | Needs the status→Arabic-label map, which happens to live in a repository file |

**Confirmed module-level circular (mutual) dependencies** — not a single-file cycle, but a two-way directory dependency that means `rides/`, `driver/`, and `airport/` cannot be built, tested, or reasoned about independently of each other:

- `features/driver` ←→ `features/rides` (driver_home_screen.dart depends on 5 rides/ files; ride_tracking_screen.dart depends back on driver_repository.dart)
- `features/airport` ←→ `features/rides` (airport_screen.dart depends on 7 rides/ files; fare_calculator.dart and ride_tracking_screen.dart depend back on airport_fare.dart)

**Root cause:** `fare_calculator.dart`, `directions_service.dart`, `places_service.dart`, `quality_tier.dart`, `address_field.dart`, and `ride_repository.dart` are genuinely shared cross-cutting services, not rides-specific code — they're just filed under `features/rides/` by convention. That single misplacement is what manufactures the appearance of circular coupling between three otherwise-independent feature modules.

### 2.3 Top fan-out (files that depend on too many others) — Task 1

**Flutter:**

| File | Imports | Lines |
|---|---:|---:|
| `features/driver/driver_home_screen.dart` | 39 | 3,310 |
| `features/rides/ride_tracking_screen.dart` | 29 | 1,972 |
| `features/rides/rides_screen.dart` | 23 | 1,374 |
| `features/airport/airport_screen.dart` | 22 | 1,522 |
| `features/driver/driver_profile_screen.dart` | 20 | 1,708 |
| `core/i18n.dart` | 20 | 207 |
| `lib/app.dart` | 18 | 266 |
| `features/merchant/merchant_home_screen.dart` | 17 | 721 |
| `features/orders/orders_screen.dart` | 16 | 774 |
| `features/account/invoices_screen.dart` | 15 | — |

**Web:** fan-out is far lower everywhere (max 7, `login.astro`) — the web app's coupling problem is fan-**in**, not fan-out (see below).

### 2.4 Top fan-in (shared files — Task 3: breaks multiple modules when modified)

**Flutter:**

| File | Imported by | Role |
|---|---:|---|
| `core/theme.dart` | 84 | Design system — expected, but any visual-contract change ripples app-wide |
| `core/i18n.dart` | 69 | Translation map (split into 20 `i18n_batch_*.dart` files to stay manageable) |
| `shared/widgets/branded_header.dart` | 52 | Shared header widget |
| `core/supabase_client.dart` | 38 | **The bare `sb` singleton — see §4** |
| `core/session.dart` | 36 | **Static global session singleton — see §4** |
| `core/flavor.dart` | 15 | Build-flavor (customer/driver/merchant) switch |
| `core/date_format_ar.dart` | 14 | Arabic date formatting |
| `core/phone_utils.dart` | 14 | Phone validation/normalization — **duplicated in TS, see §5** |
| `core/feature_flags.dart` | 13 | |
| `core/api_session.dart` | 13 | **Mixes HTTP + auth + cookie-jar + persistence — see §4** |
| `features/driver/driver_repository.dart` | 13 | Business repository — high blast radius by design, but see god-file findings |
| `core/pricing_settings.dart` | 12 | **40+ unrelated fields in one class — see §4** |
| `core/error_messages.dart` | 12 | |
| `features/orders/orders_repository.dart` | 11 | |

**Web:**

| File | Imported by | Role |
|---|---:|---|
| `src/lib/session.ts` | 46 / 111 (41%) | **God module — JWT, refresh rotation, security alerts, cookies, see §4** |
| `src/components/layout.astro` | 30 | Shared shell — embeds live business logic, see §4 |
| `src/components/PageHero.astro` | 19 | |
| `src/utils/clientSession.ts` | 10 | |
| `src/utils/phone.ts` | 8 | **Duplicated against Dart's `phone_utils.dart`, see §5** |

### 2.5 Supabase RPC surface (Task 5 — Flutter/web ↔ Supabase)

176 raw `sb.rpc(...)` call sites exist across the Flutter app alone (established separately during this session's bug-fix work), with zero abstraction layer between any repository and the Supabase client. The DB migration history shows which functions are most central by how many times they've been rewritten — a direct proxy for "how much the app depends on this working correctly":

| Function | Times rewritten | Domain |
|---|---:|---|
| `guard_ride_fare` | 16 | **Ride pricing — the single most load-bearing function in the app** |
| `accept_dispatch_offer` | 13 | Dispatch/matching |
| `get_my_pending_offers` / `get_my_pending_offer` | 8 / 8 | Driver offer visibility |
| `log_vehicle_service` / `admin_list_cash_reminders` | 7 / 7 | Maintenance / cash reconciliation |
| `update_vehicle_service_log` / `submit_ride_price_offer` / `request_marketplace_delivery` | 6 each | |
| `settle_ride_commission` / `settle_order_commission` / `dispatch_find_and_offer` | 5 each | Commission / dispatch |

---

## 3. Circular Dependencies & Dependency Chains — Task 2

- **File-level:** none (0 cycles in both Dart and web graphs — verified exhaustively, not sampled).
- **Module-level (the real finding):** `driver ↔ rides` and `airport ↔ rides`, both caused by shared services misplaced inside the `rides/` feature folder (§2.2).
- **Layering-direction violations:** `core → features/safety` and `core → features/orders` (§2.2) — these aren't cycles, but they invert the dependency rule every layered architecture relies on (foundation code must never know about feature code).
- **Implicit chain at the database layer:** `driver_applications` (vehicle year edit) → trigger `sync_driver_modern_tag` → `driver_quality_tags` → read by both `accept_dispatch_offer` (dispatch eligibility) **and** `guard_ride_fare` (price multiplier). A driver editing their registered vehicle year can silently change both whether they're offered a ride **and** what the customer is charged for it — a dependency chain that exists entirely inside Postgres, invisible to every Flutter and web code path (full detail in §5.3).

---

## 4. Shared Files That Can Break Multiple Modules — Task 3

| File | Fan-in / blast radius | What's wrong |
|---|---|---|
| `core/supabase_client.dart` | 38 files | Bare `SupabaseClient get sb => ...` with **no interface**. Every repository depends on the concrete vendor type; a breaking SDK change or the need to unit-test ripples into 38 files at once instead of one adapter. |
| `core/session.dart` | 36 files | Static global singleton (`SessionStore.save/load/clear`) with no interface; `clear()` reaches directly into a *second* concrete singleton, `ApiSession.logout()` — two globals wired together inside core. |
| `core/api_session.dart` | 13 files directly, but gates all authenticated HTTP | One static class doing HTTP transport + token-refresh policy + manual Set-Cookie parsing + SharedPreferences persistence — four responsibilities, all static/global, nothing injectable for tests. |
| `core/pricing_settings.dart` | 12 files | One class, 40+ public static fields spanning five unrelated domains (fare rates, cancellation fees, driver goals, commissions, tier multipliers) plus its own Supabase fetch logic — any consumer of one field is coupled to all 40. |
| `src/lib/session.ts` | 46/111 web files (41%) | God module: JWT sign/verify + generic service-role REST client + refresh-token rotation state machine + security-alert/push dispatch + cookie handling, all in 301 lines. |
| `src/components/layout.astro` | 30 web files | The shared page shell contains a live Supabase fetch (admin-editable WhatsApp footer number) and a push-token registration RPC call inside what should be pure markup — a bug in either affects every page's shell. |
| **`guard_ride_fare` (SQL)** | 4+ independent modules trust its output | Rewritten 16 times; its `rides.fare` output is blindly trusted by price-negotiation, loyalty-points, coupon-redemption, and commission-settlement code with **no shared validation layer and no apparent regression test**, despite being the highest-churn function in the project. |
| 40 of 46 `src/pages/api/**/*.ts` route handlers | — | Identical 8–10 line Bearer-token auth-check block copy-pasted verbatim in 40 files; 42 of 46 hardcode the Supabase anon-key literal instead of importing it once. A credential rotation or an auth-logic fix is a 40-file find-and-replace, not a one-line change. |

---

## 5. Duplicated Business Logic — Task 4

This is the single most consequential category found, because one instance **already caused a real bug** and another has a **documented production incident**.

### 5.1 Ride-fare pricing — reimplemented 4–5 times, already drifted once

| Copy | Location | Notes |
|---|---|---|
| Authoritative | `guard_ride_fare()`, latest in `db/security-252-multistop-extra-stop-fee.sql:22-113` | Writes `rides.fare`; the only real source of truth |
| Dart #1 | `fare_calculator.dart:176-179` (`_yearMultiplier`) | Same age-multiplier formula, **no rounding** |
| Dart #2 | `airport_fare.dart:67-71` (`yearMultiplier`) | Same formula, **rounds to 3 decimals** — fare_calculator.dart even imports this file already (line 3) but still reimplements its own private copy instead of calling the public one that already exists |
| TS (live) | `src/data/airports.ts:183-239` | Tiered formula used by `index.astro` as a client-side preview |
| TS (dead) | `src/data/rides.ts:45-68` | A **different, older flat formula**, confirmed unused anywhere — dead code left in the repo |

`fare_calculator.dart`'s own code comments (lines 20-33) explicitly document a **real past incident**: an earlier version of this formula drifted from the server, and "the customer would see one quote, then the server-side guard trigger would silently recompute and overwrite it with a different fare." The fix at the time was porting the formula *again* rather than removing the duplication — so the structural risk that caused the original incident is still present today, just with a newer set of copies.

The airport fare-zone surcharge table (رأس البر +15%, أطراف المحافظة +10%, etc.) has the same shape: hardcoded identically in `fare_calculator.dart:80-93` **and** `src/data/airports.ts:213-226`, while the actual charge is computed server-side from a live, admin-editable `fare_zones` Postgres table (`security-252…sql:93-97`). If anyone ever edits that table through an admin tool — which is the entire reason it's a table and not a constant — both clients silently show the wrong preview with nothing to catch it.

### 5.2 Egyptian phone validation — duplicated across languages, "kept in sync" only by a comment

`core/phone_utils.dart` (Dart, lines 4-22) and `src/utils/phone.ts` (TS, lines 4-18) independently encode the identical rule (strip separators, normalize `+20`/`0020`/`20`-prefixed input to local `01XXXXXXXXX`, validate `^01[0125][0-9]{8}$`). Both files carry a comment admitting this is a manual, unenforced discipline ("keep both in sync if the format rules ever change") — there is no shared source, no cross-language test, nothing that fails a build if one side changes without the other.

### 5.3 Copy-paste duplication within the Flutter app — proven to cause real bugs

- **`orders_repository.dart`: `fetchHistory()` (customer) vs `fetchDriverHistory()` (driver)** — structurally identical `Future.wait([sb.rpc('get_my_orders'...), sb.rpc('get_my_rides'...)])` shapes. During this session's unrelated timeout-hang bug fix, the `.timeout(...)` fix landed on the driver copy (whose own comment says "same bug as this method's customer-side sibling fetchHistory() above") but **was not applied to the customer copy** until a manual follow-up — live proof that this duplication causes exactly the maintenance drift risk it looks like it would.
- **Row-to-`HistoryItem` mapping is implemented three separate times** in the same file (`_parseHistoryJson`, the customer helpers, the driver helpers) — same title-string literals, same status-label fallback, hand-copied three times.
- **`wallet_repository.dart`**: `getEarningsByCategory`/`getSpendingByCategory` and `getEarningsCalendar`/`getSpendingCalendar` are literal copy-paste pairs differing only in an RPC name string and a parameter key (`p_driver_phone` vs `p_customer_phone`). The same "call RPC, check `is! List`, cast" three-line tail repeats unextracted across at least 8 methods.
- **`ratings_repository.dart`** duplicates a 2-line Map-parsing block in two methods instead of reusing its own existing `_summarize` helper.
- **`wallet_screen.dart`** hand-rolls phone-variant generation (`{phone, '0'+phone.substring(3), ...}`) instead of calling the shared `phone_utils.dart` helpers it should — and as a result silently misses the `0020...`/bare-`20...` input shapes the shared helper already covers.

### 5.4 Duplicated eligibility/business rules inside Postgres

- `get_my_pending_offer` vs `get_my_pending_offers` (`db/security-97-order-vehicle-category-matching.sql:192-237` vs `244-283`) — the identical driver-eligibility rule (vehicle-category exclusion list, `is_negotiable`/airport exclusion, `driver_eligible_for_order`) hand-written twice in two different code shapes (imperative `IF` vs one `WHERE` predicate), each independently churned 8 times.
- `accept_dispatch_offer` vs `accept_missed_request` (`db/security-251-dynamic-quality-tiers.sql:167` vs `270`) — a ~80-line eligibility-check block (hardcoded delivery-vehicle exclusion list, tier matching) copy-pasted almost verbatim between the two RPCs.

### 5.5 API route boilerplate (web)

40 of 46 `src/pages/api/**/*.ts` handlers duplicate the identical Bearer-token extraction + `verifyAccessToken` block; 42 of 46 re-declare the Supabase anon-key literal locally instead of importing it once — despite `src/lib/session.ts` already existing as the natural home for a shared `requireAuth()` helper.

---

## 6. Recommended Modular Architecture (SOLID) — Task 6

The fixes below are deliberately incremental — none require a rewrite, and each can land as an independent PR without the others.

### 6.1 Dependency Inversion — introduce a data-source abstraction layer

Today: `repository → sb (concrete SupabaseClient)`. Every one of the 176 `sb.rpc(...)` call sites and every repository is compile-time bound to the vendor SDK.

**Target:**
```
repository → AppDataSource (interface, owned by core)  →  SupabaseDataSource (impl)
                                                        →  FakeDataSource (tests)
```
Concretely: define narrow interfaces per bounded context (`WalletDataSource`, `OrdersDataSource`, `RidesDataSource`, …) or one general `RpcGateway { Future<dynamic> rpc(String fn, {params}); }`, implemented once by a `SupabaseRpcGateway` wrapping `Supabase.instance.client`. Inject the concrete implementation at app startup. This alone fixes the `core/supabase_client.dart` and `core/session.dart` findings and makes every repository unit-testable without booting Supabase.

### 6.2 Single Responsibility — split the five worst god files

| File | Target decomposition |
|---|---|
| `driver_home_screen.dart` (3,310 lines) | `DriverHomeController` (owns repos/timers/streams, exposes intents) + move ~25 inline widget classes to `features/driver/widgets/*.dart` + extract `DriverJobLifecycleService` for accept/reject/cancel/no-show/advance |
| `ride_tracking_screen.dart` (1,972 lines, 467-line `build()`) | `RideTrackingController` (single repo instances, no per-rebuild instantiation) + split `build()` into status-keyed view widgets (`_SearchingView`, `_EnRouteView`, `_ArrivedView`, `_CompletedView`), each its own file |
| `rides_screen.dart` (1,374 lines, 525-line `build()` — the largest single method in the audit) | Split into section widgets (`_StopsSection`, `_VehiclePickerSection`, `_QualityTierSection`, `_FareSummarySection`) + consolidate the four independent `_maybeRefresh*` methods into one `RideQuoteController` |
| `airport_screen.dart` (1,522 lines, 397-line `_stepContent()`) | One widget per wizard step, selected by a thin `switch` in `build()`; extract `AirportBookingController` for the submit/validate/write sequence |
| `driver_profile_screen.dart` (1,708 lines) | Split into `ProfileEditController`, `WalletNumbersController`, `MaintenanceSummaryController`, `EarningsController`; move the raw `sb.rpc('get_my_driver_reviews', ...)` call into `RatingsRepository` so the class has no layering inconsistency left |
| `src/lib/session.ts` (301 lines, 46 importers) | `tokens.ts` (sign/verify), `sessionStore.ts` (create/rotate/revoke), `securityAlerts.ts` (alert + push dispatch), `cookies.ts`, thin `supabaseServiceClient.ts` |

### 6.3 DRY — one pricing implementation, not four

Extract a single pure `compute_ride_fare(...)` SQL function that `guard_ride_fare()` calls internally. Expose it (or a thin wrapper) as a read-only `preview_ride_fare` RPC that **both** the Flutter app and the web app call for client-side previews, instead of maintaining independent Dart/TS ports. Delete the confirmed-dead `src/data/rides.ts` flat formula once verified unused. Add a fixed-input/expected-output regression fixture that runs against every migration touching fare computation — it has changed 16 times with no apparent automated coverage.

### 6.4 Module boundaries — relocate the misplaced shared services

Move `fare_calculator.dart`, `directions_service.dart`, `places_service.dart`, `quality_tier.dart`, `address_field.dart` out of `features/rides/` into `core/services/` or a new `shared/rides_infra/` layer. This single move resolves both the `driver ↔ rides` and `airport ↔ rides` module-level circular dependencies, because the actual code causing them is cross-cutting infrastructure, not rides-specific logic.

### 6.5 Open/Closed — explicit eligibility and ledger services

- Factor the duplicated driver-eligibility check out of `accept_dispatch_offer`/`accept_missed_request`/`get_my_pending_offer(s)` into one `driver_eligible_for_dispatch_target(...)` function all four call.
- Replace the two independent wallet-crediting triggers (`security-105`, `security-120`) with one shared `_credit_coupon_discount(...)` function, and replace the blanket `exception when others then null` in the completion-trigger with logged failures — right now a credit can silently fail with zero error trail.
- Turn `_award_loyalty_points`, the wallet-crediting triggers, and `sync_driver_modern_tag` from inline trigger logic into explicit, named, independently-testable RPCs that the triggers merely call — the behavior stays automatic, but it becomes visible and testable instead of being invisible Postgres-only magic.

### 6.6 Web-specific: one auth middleware, one config source

Add `requireAuth(request)` to the post-split `session.ts` and have all 46 API routes call it in one line instead of each re-implementing the Bearer-token check. Make `src/utils/supabaseClient.ts` (currently imported by only 2 of ~65+ files that need it) the single export point for the Supabase URL/anon-key, and migrate the 23+ files currently hardcoding the literal.

---

## 7. High-Risk Files, Ranked by Severity — Task 7

Ranked by combining: business criticality (money/pricing/safety-critical paths rank highest), blast radius (fan-in × churn), and concreteness of evidence (a proven past bug/incident outranks a theoretical risk).

| # | File / Function | Why it's critical | Severity |
|---|---|---|:---:|
| 1 | `guard_ride_fare` (latest: `db/security-252-multistop-extra-stop-fee.sql`) | 16× rewritten — the most-churned function in the project. Its output (`rides.fare`) is blindly trusted by 4+ unrelated modules (negotiation floor, loyalty points, coupon discount, commission) with no shared validation layer or apparent test coverage. | **Critical** |
| 2 | `flutter_app/lib/features/driver/driver_home_screen.dart` | 3,310 lines, 39 imports — the largest file in the app, 7 mixed concerns, 5 repositories called directly from the widget with no DI. | **Critical** |
| 3 | `flutter_app/lib/core/supabase_client.dart` | 38-file fan-in bare singleton with zero abstraction — the structural root cause behind most other DIP findings in this report. | **Critical** |
| 4 | `accept_dispatch_offer` (latest: `db/security-251-dynamic-quality-tiers.sql`) | 13× rewritten, mixes ride/order domains in one function, eligibility logic duplicated into `accept_missed_request`. | **Critical** |
| 5 | `src/lib/session.ts` | 46/111 web files depend on it (41% of the app); 5 unrelated concerns (JWT, refresh rotation, security alerts, cookies, REST client) in one module. | **Critical** |
| 6 | Ride-fare pricing logic (5 files: `fare_calculator.dart`, `airport_fare.dart`, `src/data/airports.ts`, `src/data/rides.ts`, `guard_ride_fare`) | Independently reimplemented 4–5 times across 2 languages + SQL, with a **documented past production incident** of price drift. | **Critical** |
| 7 | `flutter_app/lib/features/rides/ride_tracking_screen.dart` | 1,972 lines; 467-line `build()` (longest single method anywhere); repositories re-instantiated per rebuild. | High |
| 8 | `flutter_app/lib/core/session.dart` | 36-file fan-in static singleton, hard-wired to a second singleton (`ApiSession`) inside `clear()`. | High |
| 9 | 40 of 46 `src/pages/api/**/*.ts` route handlers | Identical auth-check block + anon-key literal copy-pasted dozens of times — any auth fix or key rotation is a 40-file manual edit. | High |
| 10 | `flutter_app/lib/features/rides/rides_screen.dart` | 1,374 lines; 525-line `build()` (the single largest method found in this entire audit); duplicates fare-breakdown logic with `airport_screen.dart`. | High |
| 11 | `flutter_app/lib/features/airport/airport_screen.dart` | 1,522 lines; 397-line `_stepContent()`; duplicates fare-breakdown logic with `rides_screen.dart`. | High |
| 12 | `core/sos_service.dart` → `features/safety/emergency_contacts_repository.dart` | Confirmed core→feature layering inversion in the **safety-critical SOS flow**. | High |
| 13 | `orders_repository.dart` customer/driver history duplication | Not theoretical — a real timeout-hang bug fix already landed on only one of the two copies, proving the drift risk in real time. | High |
| 14 | Wallet-crediting triggers (`security-105` + `security-120`) | Two independent `AFTER` triggers both silently move money via `add_wallet_balance`; one wraps itself in a blanket `exception when others then null`, so a credit can fail with zero error trail. | High |
| 15 | `sync_driver_modern_tag` (`db/security-264-...sql`) | Invisible cross-domain trigger chain: editing a driver's vehicle year silently changes both dispatch eligibility *and* ride pricing via `driver_quality_tags`, entirely inside Postgres. | High |
| 16 | `flutter_app/lib/features/driver/driver_profile_screen.dart` | 1,708 lines; raw `sb.rpc(...)` call bypasses its own `RatingsRepository` abstraction — inconsistent layering within one class. | Medium |
| 17 | `flutter_app/lib/core/api_session.dart` | Mixes HTTP transport + token-refresh policy + cookie-jar emulation + persistence in one static class with global mutable state. | Medium |
| 18 | `flutter_app/lib/core/pricing_settings.dart` | One class, 40+ unrelated static fields spanning 5 business domains, plus its own fetch logic. | Medium |
| 19 | `src/components/layout.astro` | Shared 30-file shell embeds a live Supabase fetch and a push-token registration RPC inside what should be pure markup. | Medium |
| 20 | `src/utils/supabaseClient.ts` (under-used) / 23+ files hardcoding the literal instead | The one proper SDK client exists but is imported by only 2 files; the config is copy-pasted dozens of times elsewhere. | Medium |
| 21 | `get_my_pending_offer` vs `get_my_pending_offers` | Same eligibility rule, two independently-churned (8×/8×) implementations in different code shapes. | Medium |
| 22 | `core/invoice_text.dart` → `features/orders/orders_repository.dart` | Lower-impact layering inversion (reaches a feature file only for a constant map); also independently maintains a second status-keyed color map at risk of drift. | Low–Medium |
| 23 | `wallet_repository.dart` driver/customer method pairs | 8+ copy-pasted "call RPC, check `isList`, cast" method bodies, unextracted. | Medium |
| 24 | `core/phone_utils.dart` ↔ `src/utils/phone.ts` | Identical validation rule duplicated across Dart/TS, "kept in sync" only by a code comment. | Medium |
| 25 | `ratings_repository.dart` / `wallet_screen.dart` minor duplications | Smaller copy-paste instances; low individual severity but same risk class. | Low |

---

## 8. What Was Checked and Found Clean

Worth stating explicitly, since a report like this can otherwise read as universally damning:

- **No file-level circular imports exist anywhere** in the Dart or TypeScript graphs — this was exhaustively verified, not sampled.
- `features/stores/` and `features/marketplace/` were swept and found to need **zero fixes** in an earlier pass of this same investigation (every data-access path already routes through an already-correct repository).
- The ride-price-negotiation design (`security-132-ride-price-offer-floor.sql`) **deliberately avoids** re-implementing the fare formula — it reuses the stored `rides.fare` column specifically to not duplicate the pricing math. That's the right call in isolation; it's also exactly how finding #1 in §7 (the "undeclared shared contract") comes to exist, which is why that finding's recommendation is to make the contract explicit rather than to change this design.

---

## Appendix: Raw Metrics Reference

- 179 Dart files analyzed, 772 internal import edges, 0 cycles.
- 111 web (Astro/TS) files analyzed, 152 internal import edges, 0 cycles.
- 268+ SQL migration files; `guard_ride_fare` (16×) and `accept_dispatch_offer` (13×) are the two most-rewritten functions in the project's history.
- 176 raw `sb.rpc(...)` call sites in the Flutter app with no data-source abstraction.
- 5 independent read-only investigation passes performed for this report, covering: oversized Flutter screens, cross-file/cross-platform duplicated logic, core-layer DIP violations, web-app coupling, and DB trigger/function coupling — 33 total findings, cross-referenced against the mechanical dependency-graph metrics above.
