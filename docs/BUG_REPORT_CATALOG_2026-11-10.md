# Bug Report — Catalog hide + Collections same tracks

**Date:** 2026-11-10  
**Mode:** Read-only investigation (no product code changed)  
**Live API probed:** `https://music-api-tq5i.onrender.com`

---

## Working baseline — DO NOT RESET / REVERT

Freeze these commits. Current main is good; only the bugs below need a later surgical fix.

### music-app (`d:\music-app`)

| Commit | Note |
|--------|------|
| `3e6c3a5` | **HEAD** — SEO + release 1.0.32+33 |
| `0cbf5d8` | admin `_JsonMap` save crash fix |
| `588490c` | delete UI / false 0-track counts |
| `83564a8` | player spinner / timer sync |
| `b82dba4` | cover sync, wait-then-play, confirm-delete |

Full HEAD SHA: `3e6c3a551c5ff3ff8fc459554f6d17413002c036`

### music-api (`d:\music-api`)

| Commit | Note |
|--------|------|
| `ae28546` | **HEAD** — delete tombstones |
| `b122e10` | album-as-song / stream album-id fallback |
| `e9776ca` | delete deadlock / timeout |

Full HEAD SHA: `ae28546a0e70060078678795557e2a4adf083591`

**Release artifacts already built against this line:**  
`releases/kalpkrut-beats-1.0.32+33.apk` / `.aab`

---

## Live evidence (2026-11-10 probe)

### Bug A — Devotional & Bhakti shelves disappear after time

**Screenshot (earlier, working):** Devotional row included *Let's Play - Prahlad Shi…* plus Ashadhi / Ganesh / Jagannath / Gita / Krishna / Vitthal / Maa Durga.

**Live API now:**
- Public catalog: **91** sections; Admin (+disabled): **91**
- Devotional enabled shelves still present: Ashadhi, Ganesh, Joy Jagannath, Gita, Krishna, Vitthal, Maa Durga
- **Prahlad / "Let's Play" shelf: MISSING** (0 matches by title)
- Enabled-but-missing-from-public count: **0** → this is **not** a campaign/disable frontend filter; the row is gone from catalog membership

So: admin add showed correctly on several devices, then later the shelf vanished for all users because the **API catalog no longer contains that key**.

### Bug B — Collections / Mix playlists all show the same songs

**Live Mix shelves (group=Collections):** Late Night, My Favorites, Daily Mix 1–4, Early Morning, Hindi Drivetime — each `status=ok`, `item_count=24`, distinct `source_id` / Jio URLs.

**List-level track fingerprint:** all **8 mixes shared the same fingerprint**  
`fp=6b3c8d5fdc` — first songs: *Soulmate*, *Kabhi Shaam Dhale*, *Ram Siya Ram* (same IDs).

URLs/tokens are distinct and look like real Jio mix links; the **content** is not the mix — it is a shared fallback feed.

---

## Root causes

### A1 — Supabase reconcile drops “local-only” shelves (primary)

`music-api/server.py` → `_reconcile_catalog_with_supabase`:

- Outside the admin authority window (`_CATALOG_LOCAL_AUTHORITY_UNTIL`, ~30 min after save), **Supabase is membership truth**.
- Any key present on Fly/local disk but **not** returned from Supabase is logged and removed:  
  `drop local-only ghost section '…' (not on Supabase)`.
- After that drop, Home/admin/all frontends stop seeing the shelf.

Why a just-added Devotional can miss Supabase after looking fine:

1. **Multi-instance / stale prune** — `sync_catalog_to_supabase` upserts then, when authority expired, **prunes** any Supabase key not in the payload. A second Render instance (or cold worker) with an older in-memory/disk list can prune a newer shelf that another instance just created.
2. **Authority window ends** — create uses `upsert_single` then `save_catalog_sections(..., sync_db=False)` with 30 min protection. After that, reconcile/prune runs; if the row never landed or was pruned, the shelf is deleted from local too.
3. **Not** Flutter Home grouping — Home only filters `isEnabled` / banner campaign; it does not invent group membership. When API loses the row, every client loses it after cache refresh.

### A2 — Frontend cache makes the vanish feel “sudden”

`music-app` `MusicRepository.getCatalogSections` keeps a disk cache. Devices keep showing the old Devotional set until silent/force refresh, then all flip to the smaller API set. Looks like “hide/revert”, but the durable loss is on the API/Supabase side.

### B1 — Mix resolve silent fallback to `live_trending` (primary)

`resolve_catalog_items` for `source_type in ("mix", "jiosaavn_mix")`:

1. Try Jio `webapi.get` type=mix  
2. Try type=playlist  
3. Try `entity_details("playlist", …)`  
4. **Last resort:** `live_trending(...)` and return with **`provider_status="ok"`**

Problems:

- Personalized / Daily Mix tokens often **do not resolve** from a server without a Jio user session → steps 1–3 empty.
- Fallback returns **real Hindi trending** (e.g. Soulmate…), marked **ok**, so admin/Home think the mix is healthy.
- `live_trending` is **hourly-cached** under one key (`trending:hindi…`). Every failed mix therefore caches the **same** song list into `_CATALOG_ITEMS_CACHE` for that section.

That matches the probe: different mix URLs, identical track IDs.

### B2 — No honesty signal when mix failed

Because status stays `"ok"`, admin Refresh / Home never show stale/error; Collections look “linked correctly” while content is trending clones.

---

## What is NOT the bug

- JioSaavn URLs being “fake” — probe URLs are real mix/featured forms; Devotional playlists (non-mix) still resolve correctly (e.g. Krishna 39 tracks).
- Home UI randomly hiding a whole group when rows still exist — remaining Devotional shelves still list on public API.
- Need to revert player/delete/SEO commits — those are unrelated and should stay frozen.

---

## Recommended fixes (implement later — do not apply in this pass)

### Fix A — Make admin creates permanently durable

1. **Never prune from a stale instance**
   - Prune only keys explicitly deleted (tombstone list), **or**
   - Prune only when payload length ≥ remote count and payload is a verified “full snapshot” from the same instance that just reconciled from Supabase, **or**
   - Disable prune on multi-instance until sticky single-writer is guaranteed.
2. **After create:** keep verifying `GET` by key from Supabase (already partially there); on verify miss, retry upsert and **do not** end authority until verify OK.
3. **On reconcile:** optional soft mode — do not drop local-only rows newer than N minutes / with `updated_at` inside authority grace; alert instead of silent drop.
4. **Ops:** one Render instance for catalog write path until prune is safe, or shared Redis lock around sync+prune.
5. **Admin UX:** after Save, force `getCatalogSections(forceRefresh: true)` and show persistence verify failure if key missing on public list within ~5s.

### Fix B — Stop cloning trending into every Mix

1. **Remove or gate** the `live_trending` last resort for mixes. Prefer:
   - return empty + `provider_status="error"` / `"unresolved_mix"`, keep previous good cache if any; **or**
   - fallback only to a **dedicated** public playlist URL configured per mix (admin field), never global trending.
2. If fallback must exist, mark `provider_status="fallback_trending"` and surface that in Admin so it is obvious.
3. Prefer converting Collection shelves to **featured/playlist** tokens that resolve anonymously (same as Devotional), or store `custom_tracks` snapshots from a successful user-side preview.
4. After fix: purge `_CATALOG_ITEMS_CACHE` entries for all `source_type=mix` keys and force refresh so clients stop seeing Soulmate clones.

### Fix order (suggested)

1. Mix fallback honesty + stop trending clone (user-visible Collections bug).  
2. Prune/reconcile durability (stops Devotional / any new shelf from vanishing).  
3. Re-add missing Prahlad (or whatever was lost) once persistence is safe.  
4. Then rebuild APK/AAB only if Flutter changes are required (B may be API-only).

---

## Quick retest checklist (after future fix)

- [ ] Admin add one Devotional shelf → visible on phone A/B → wait **>35 min** + API restart → still on public `/api/catalog/sections`
- [ ] Supabase `catalog_sections` still contains that `key` after 35 min
- [ ] Open Late Night Mix vs Daily Mix 1 vs Early Morning — first 5 track IDs must **differ** (or empty/error, never identical trending)
- [ ] Mix that cannot resolve shows error/stale in Admin, not silent “ok / 24 tracks”

---

## Probe artifact

Temporary script used for this report: `d:\music-api\_tmp_bug_probe.py` (not production code). Safe to delete after review.
