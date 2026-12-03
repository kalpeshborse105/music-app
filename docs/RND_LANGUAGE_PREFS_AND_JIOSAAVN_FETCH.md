# R&D: Language preferences, JioSaavn fetch & auto-suggestion

**Status:** Research / planning only — **no production code changes** until explicit approval.  
**Date:** 2026-12-03  
**Repos:** `music-api` (canonical API on Render) + `music-app` (Flutter + Vercel web)  
**Constraint:** 40+ live users; catalogue, Home, radio, and admin must stay stable.

---

## 1. Goal (product)

Build a safer next phase so Kalpkrut Beats can:

1. Let users **choose one or more music languages**.
2. Show **suggestions / categories / shelves** biased to those languages.
3. Optionally show **songs mainly for chosen languages** (soft → hard filter later).
4. Keep (and improve) ingestion of **public JioSaavn / Saavn URLs** and **URL → metadata** (preview/resolve).
5. Reuse **ready categories** and **scripts** to seed/refresh language shelves — without breaking live logic.

**Out of scope for this doc:** implementing UI/API changes, AdMob, Hostinger, Play listing.

---

## 2. What already works (do not rebuild)

### 2.1 Admin / catalogue (durable)

| Capability | Where | Notes |
|------------|--------|--------|
| Paste JioSaavn / Saavn public URL → preview metadata | Admin UI + `/api/catalog/preview` | Song / album / playlist / featured / artist / mix / new-releases |
| Save shelf with `source_url`, `language`, `display_group` | `/api/catalog/sections` + Supabase | Admin “Language Preference” dropdown already exists |
| Allowlisted hosts | `music-api` `_ALLOWED_SAAVN_HOSTS` | `jiosaavn.com`, `www.`, `m.`, `saavn.com` variants |
| New Releases one track per album | `one_per_album_v1` | Keep as-is |
| Browse Languages shelves | `display_group` + seed scripts | Hindi/Marathi/… new-releases URLs |

### 2.2 API language plumbing (already)

- Query: `?lang=` / `?language=` (`hindi`, `hindi,punjabi`, groups like `south` / `india` / `all`).
- Used by: `/api/trending`, `/api/new-releases`, `/api/charts`, `/api/playlists`, `/api/home` (live modules), `/api/categories`, `/api/suggest`, `/api/autocomplete`, search.
- Jio calls set catalogue language cookies; display language English (readable titles).

### 2.3 App prefs (partial — unused by Home)

| Piece | Today |
|-------|--------|
| Local pref key `set_music_language` | Exists; **default `hindi`**; **no end-user picker UI** |
| Supabase `preferred_language` | Single string on profile; update API exists |
| Home | Explicitly **no** language chips; loads **all** admin shelves + unfiltered trending |
| Repository | Can pass `lang` to API and filter shelves client-side (`all` + match + Browse Languages exception) — **Home never passes lang** |

### 2.4 Scripts (offline / operator)

| Script (music-api) | Role |
|--------------------|------|
| `scripts/featured_playlists_manager.py` | Featured playlists per language vs Supabase |
| `scripts/seed_popular_catalog.py` | Seed popular Jio URLs |
| `scratch/seed_language_sections.py` | Seed `/new-releases/{lang}` into Browse Languages |
| Radio scrape scripts | Stations — not song language prefs |

**Rule:** Prefer **curated URL ingest + cache** over live scrape on every user request.

---

## 3. Gap vs desired product

| Desired | Current |
|---------|---------|
| User chooses languages | Pref field exists; **no multi-select UX**; Home ignores it |
| Suggestions for chosen langs | API `/api/suggest` + categories are lang-capable; app not wired |
| Only show chosen-lang songs | Not done (would thin Home if applied naively) |
| Public URL metadata | **Done** (admin + resolve) |
| Ready categories auto by language | Admin mood tiles + API categories — **not** driven by user prefs |
| Python / batch fetch languages | Scripts exist; not a user-facing pipeline |

---

## 4. Fetch options (R&D comparison)

### A. Public JioSaavn / Saavn URL (recommended primary)

- **How:** Admin or script pastes URL → `parse_catalog_url` → preview/resolve → store section + track cache.
- **Pros:** Same path as production today; allowlist; auditable; one shelf = one URL.
- **Cons:** Manual or batch-operated; depends on upstream HTML/API shape.
- **Use for:** Browse Languages, New Releases per lang, featured playlists, artists.

### B. In-app URL / token metadata

- **How:** User/admin pastes song or playlist link → `/api/catalog/resolve_track` or preview → play / save.
- **Pros:** Already live; deep-link friendly.
- **Cons:** Not a full “language catalogue” by itself.
- **Use for:** Share links, notify covers, one-off adds.

### C. Language-scoped Jio API calls (`?lang=`)

- **How:** `content.getAlbums`, `getFeaturedPlaylists`, `getLaunchData`, search, autocomplete with `languages=[…]`.
- **Pros:** Powers trending / new / suggest without a new URL each time.
- **Cons:** Rate limits, cache keys explode with multi-lang combos; empty regions possible.
- **Use for:** Soft personalization (trending, search, suggest) **after** prefs exist.

### D. Python / operator scripts (batch)

- **How:** Nightly or on-demand scripts discover featured/new-releases per lang → diff Supabase → optional bulk-add.
- **Pros:** No user request latency; reviewable diffs before write.
- **Cons:** Needs operator approval; must not auto-wipe live shelves.
- **Use for:** Growing “ready categories” and Browse Languages coverage.

### E. Hard client filter of all Home shelves

- **How:** Hide shelves whose `language` ∉ user prefs (except `all` / Browse Languages).
- **Pros:** Matches “only my languages” UX.
- **Cons:** **High risk** of empty Home if most shelves are Hindi/`all` or mistagged.
- **Use for:** Late phase + feature flag only.

**Recommendation:** A + B stay core; C for soft personalization; D for inventory growth; E last and flagged.

---

## 5. Proposed preference model (design only)

Today: single string (`hindi`).

**Target (when approved):**

```text
preferred_languages: string[]   // e.g. ["hindi","marathi","punjabi"]
fallback: ["hindi"]             // never empty for first paint
```

- Local: extend SettingsStore (keep old key readable during migration).
- Cloud: Supabase `preferred_language` → migrate to array or JSON; dual-read until stable.
- API query: join as `lang=hindi,marathi` (already supported by `parse_languages`).

Supported set (align with admin dropdown + API):  
`hindi, punjabi, marathi, gujarati, bhojpuri, haryanvi, tamil, telugu, bengali, english, …` + groups `all|india|south|north`.

---

## 6. Phased plan (approval gates)

Each phase ships only after **your review**. Kill switch: “ignore prefs → show all shelves” (current Home).

### Phase 0 — Inventory (read-only) ✅ allowed anytime

- Export live `catalog_sections`: counts by `language` / `display_group`.
- Confirm Render runs **music-api** (not stale `music-app/server.py`).
- List empty/thin langs if we filtered today.
- **No user-facing change.**

### Phase 1 — Prefs write-only (UI + storage)

- Multi-select language UI (onboarding and/or Profile/Settings).
- Save local + Supabase; **Home behaviour unchanged**.
- Metric: % users who change from default.
- **Approval required before merge.**

### Phase 2 — Soft personalization

- Pass prefs `lang` only to: trending, search, suggest/autocomplete.
- Catalogue shelves still **unfiltered**.
- Invalidate lang-scoped client caches on pref change.
- **Approval required.**

### Phase 3 — Catalogue filter v1 (soft shelves)

- Client (and optional API mirror): keep shelf if  
  `language in (all ∪ prefs)` **OR** `display_group` ∈ Browse Languages (existing exception).
- Empty-state copy + “Show all languages” escape hatch.
- **Approval required; feature flag default OFF.**

### Phase 4 — Ready categories & auto-suggestion product

- Map library/mood categories and featured URLs per language.
- Operator scripts propose new shelves (diff report) → **admin approve** before insert.
- Optional “For you” row from `/api/suggest` + prefs (not live scrape per open).
- **Approval required.**

### Phase 5 — Hard song-level filter (optional)

- New Releases / dedicated feeds with `?lang=` and `one_per_album_v1` preserved.
- Gate behind coverage metrics (min tracks per preferred combo).
- **Approval required; highest risk.**

---

## 7. Production safety rules

1. **No silent Home filter** until Phase 0 shows shelf coverage.
2. **Never** tie pref change to catalogue `refresh=1` (full re-resolve).
3. **Do not** auto-delete or overwrite admin shelves from scripts without dry-run + approval.
4. Keep Saavn **host allowlist**; no open proxy to arbitrary domains.
5. Preserve **Browse Languages** and `language=all` shelves when filtering.
6. Treat `music-api` as source of truth; avoid editing outdated `music-app/server.py` for this work.
7. Ship behind **feature flags**; one kill switch to current “show all” Home.
8. Dual-read single → multi language prefs until analytics look healthy.
9. Seed / cold start: keep Hindi seed; don’t remove until multi-lang seed exists.
10. Every PR: you review before merge/deploy (your rule).

---

## 8. Suggested first deliverables (still docs / dry-run)

When you approve Phase 0 only:

1. Live language distribution report (SQL or admin export).
2. Shortlist of Jio URLs per language for Browse Languages gaps.
3. Wireframe: language multi-select (onboarding + settings) — no code until Phase 1 approval.

---

## 9. Open questions for you

1. Single primary language or **multi-select** from day one?
2. Onboarding force-pick vs optional later in Profile?
3. Soft bias (trending/search) enough for v1, or must Home shelves filter?
4. Who approves script bulk-adds — you only, or any admin?
5. Should “all languages” remain an explicit user choice forever?

---

## 10. Decision log

| Date | Decision |
|------|----------|
| 2026-12-03 | R&D doc only; **no code** until Kalpkrut review/approval per phase. |
| 2026-12-03 | Keep live catalogue / URL ingest paths; extend prefs + soft personalization first. |

---

*Related:* admin catalogue, `one_per_album_v1`, Saavn host allowlist, `assets/catalog_seed_hindi.json`, music-api scripts under `scripts/` and `scratch/`.
