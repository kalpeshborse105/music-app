# Flutter ↔ API Compatibility Report

**Date:** 2026-11-10  
**Mode:** Read-only (no Flutter source changes)  
**Flutter HEAD:** `3e6c3a551c5ff3ff8fc459554f6d17413002c036`  
**API commit under review:** `579d30ceb2a73f5aea73f4e8e7895f4eade0ea37`  
**Untracked preserved:** `docs/BUG_REPORT_CATALOG_2026-11-10.md`  
**Release artifacts:** not modified

---

## 1. Files inspected

| Area | Path |
|------|------|
| Model / parse | `lib/domain/models/catalog_section.dart` |
| Disk merge policy | `lib/core/catalog/catalog_cache_policy.dart` |
| Repository | `lib/data/music_repository.dart` |
| API client | `lib/domain/providers/custom_api_provider.dart` |
| Home | `lib/ui/screens/home_screen.dart` |
| Track list empty UI | `lib/ui/screens/list_screen.dart` |
| Admin badges / refresh | `lib/ui/screens/admin_screen.dart` |
| Play guards | `lib/ui/services/track_actions.dart`, `lib/domain/playback/playback_controller.dart` |
| Queue | `lib/domain/playback/playback_queue.dart` |

---

## 2. Current behavior (summary)

### Parsing

- `provider_status` is stored as an unconstrained `String` (`CatalogSection.providerStatus`).
- Missing/null → default `'ok'`.
- Unknown values such as **`unresolved_mix` parse without throwing** (no enum switch).
- Empty `items` arrays parse to `items = []`.
- `item_count` may remain > 0 when items are empty if the API still sends a positive count (admin count edge case).

### Home Collections / Mix

- Mix/playlist cards stay visible when `items` are empty **if** `sourceUrl` is non-empty (hydrate path).
- Subtitle becomes generic `"Playlist"` when `count == 0`.
- Tap → `openSection` → optional `getCatalogSectionDetail` once → `TrackListScreen` with whatever tracks came back (often empty).
- Play button: if still empty after detail fetch, falls through to `openSection` (empty list UI), **does not** call play with zero tracks.

### Empty track list

- `TrackListScreen` / list body shows `MessageView` — “No tracks yet” — when `tracks.isEmpty`. No spinner loop.

### Admin

- Refresh calls `refreshCatalogSection` and shows snackbar with `providerStatus.toUpperCase()` (so `UNRESOLVED_MIX` would display in text).
- Badge logic only special-cases `isMock` and `providerStatus == 'stale'`; **anything else (including `unresolved_mix`) is labeled `LIVE`**.

### Player / queue

- `PlaybackController.playAll` returns immediately if `tracks.isEmpty`.
- `TrackActions.shufflePlay` returns if empty.
- Home does not start playback when resolved items stay empty.

### Disk cache

- Healthy disk cache can be served for ≤30 minutes before background revalidate.
- On network merge, `mergeCatalogSectionTracks` **reuses previous non-mock items** when fresh items are empty (unless source URL changed or cached was `offline_mock`).

### Errors / retry

- Catalog list fetch errors are caught and fall back to healthy disk cache / Supabase / seed.
- Detail hydrate errors are swallowed per shelf (`catch (_) {}`).
- No client-side infinite retry loop dedicated to Mix failure; silent Home refresh hydrates at most **8** thin shelves per pass.

---

## 3. Scenario verification

| Scenario | Safe? | Behavior |
|----------|-------|----------|
| `provider_status=unresolved_mix` | **Yes (no crash)** | Parsed as string; Admin may show **LIVE** badge incorrectly; snackbar can show `UNRESOLVED_MIX` after refresh |
| Empty `items` | **Yes** | Empty playlist card / “No tracks yet”; play guarded |
| Trusted stale Mix (`stale` + items) | **Yes** | Items still render; Admin can show **STALE** |
| Successful Mix (`ok` + items) | **Yes** | Unchanged |
| Normal playlist tracks | **Yes** | Unchanged |
| Mix fails repeatedly | **Yes (no infinite load)** | Cards stay; detail/open shows empty message; bg hydrate retries only on Home silent refresh / reopen paths, bounded |
| Navigate away and return Home | **Mostly yes** | May briefly show **disk-merged old tracks** for empty/`unresolved_mix` rows (see risk below) |

---

## 4. Crash / infinite-loading risks

| Risk | Severity | Notes |
|------|----------|-------|
| Crash on unknown `provider_status` | **None found** | Free-form string |
| Infinite loading spinner on Mix open | **None found** | Single detail await; empty → static message |
| Play with zero tracks | **None found** | Guards in Home / `playAll` |
| Disk merge re-shows pre-fix trending clones | **Medium (UX / correctness)** | `mergeCatalogSectionTracks` keeps cached items when API returns empty `unresolved_mix`, undoing server-side refusal of untrusted Mix content for users who already cached clones |
| Admin false **LIVE** for `unresolved_mix` | **Low (UX)** | Misleading ops signal only |
| False song count via `item_count` with empty items | **Low** | Home card count uses `items.length` only (good); Admin may still show API `itemCount` |

**No hard crash or infinite-loading blocker identified for deploying API `579d30c` against current Flutter `3e6c3a5`.**

---

## 5. Is `unresolved_mix` handled safely?

**Yes for stability:** parsing, navigation, empty UI, and playback guards tolerate it.

**Partially for product honesty:**

1. Client disk merge can **resurrect old Mix tracks** the API intentionally emptied.  
2. Admin badge treats `unresolved_mix` like healthy **LIVE**.

---

## 6. Is a Flutter update actually required?

| Question | Answer |
|----------|--------|
| Required to avoid crashes with API `579d30c`? | **No** |
| Required before API production deploy? | **No** (API can ship first) |
| Recommended follow-up for full Mix honesty? | **Yes (small, optional)** — see minimal fix below |
| Block Flutter release `1.0.32+33`? | **No** — already shipped baseline remains compatible |

---

## 7. Exact minimal fix recommendation (do **not** implement in this task)

If a follow-up Flutter patch is approved, keep it surgical:

1. **`lib/core/catalog/catalog_cache_policy.dart` — `mergeCatalogSectionTracks`**  
   Do **not** restore cached items when `fresh.providerStatus` is one of:  
   `unresolved_mix`, `unavailable`, `error` (and keep existing `offline_mock` behavior).  
   Rationale: honor API empty Mix after trust refusal; stop disk clones.

2. **`lib/ui/screens/admin_screen.dart` — status badge**  
   Map `unresolved_mix` (and optionally `unavailable`) to a distinct badge (e.g. `UNRESOLVED` / amber), not `LIVE`.

3. **Optional Home subtitle** when Mix/`providerStatus == unresolved_mix` && `items.isEmpty`:  
   e.g. “Unavailable” instead of bare “Playlist” (cosmetic only).

No API contract change required. No player architecture change. No new packages.

---

## 8. Conclusion

- Flutter `3e6c3a5` is **API-compatible** with Mix trust / `unresolved_mix` for crash and loading safety.  
- **Flutter update is not mandatory** for the API commit.  
- Main residual issue is **client disk merge** potentially replaying old Mix tracks until cache ages out or is invalidated — address with the minimal policy tweak above when ready.  
- No code was modified in this audit beyond adding this report file.
