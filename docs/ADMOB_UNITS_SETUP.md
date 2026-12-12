# Kalpkrut Beats — AdMob units & console settings

Single reference for App ID, every ad unit, where it belongs in the app, and
recommended AdMob dashboard settings. Keep production IDs in sync with
`lib/data/services/admob_service.dart`.

---

## App

| Field | Value |
|--------|--------|
| App name | Kalpkrut Beats (Android) |
| **App ID** | `ca-app-pub-4362362303618297~5047649758` |
| Package | `com.kalpkrut.beats` |
| SDK | Google Mobile Ads (Flutter `google_mobile_ads`) |
| Consent | UMP before any ad request |
| Audio policy | `setAppMuted(true)` + `setAppVolume(0.0)` so **video ads never hijack music** |
| Dev / CI | Use Google **test** unit IDs (`ADMOB_TEST=true` or non-release builds) |

---

## Console health check (publish-ready)

| Column / page | Expected | Notes |
|---------------|----------|--------|
| Each ad unit **Mediation groups** | **1 active** | All 5 units — done |
| Each ad unit **Campaigns** | **0 enabled** | Correct — leave alone (house ads only) |
| Mediation groups list earnings/impressions | Dashes until traffic | Normal for new groups; default AdMob may still show old tiny stats |

No further AdMob settings required for Play upload once mediation is **1 active** on all units.

### Fix mediation “0 active” (do this in AdMob console)

1. AdMob → **Mediation** → open the group that already covers Banner_2 / beats_banner_home (or **Create mediation group**).
2. Format: match the unit (**Banner** / **Interstitial** / **Native**).
3. **Add ad units** → select:
   - `beats_interstitial_transition`
   - `beats_native_home`
   - `native_playlist_list`
4. Ensure **AdMob Network** is enabled as a source (status Active).
5. Save. Within ~1 hour the Ad units table should show **1 active** (not 0).

Separate mediation groups per format are fine (Banner group, Interstitial group, Native group) — each unit just needs **≥1 active**.

---

## What to use for a music app (priority)

| Priority | Format | Use? | Why |
|----------|--------|------|-----|
| **1** | **Banner** (2 units) | **Yes** | Steady revenue while listening |
| **2** | **Native advanced** (2 units) | **Yes** | Home + playlist in-feed eCPM |
| **3** | **Interstitial** | **Yes, carefully** | Tab breaks when **not** playing |
| **Later** | **Rewarded** | Optional | Opt-in unlock only |
| **Avoid** | **App open** | **No** | Bad for open UX + audio focus |

---

## Production ad units (live)

### 1) Beats Banner_2 — shell sticky

| | |
|--|--|
| **Ad unit ID** | `ca-app-pub-4362362303618297/3259355517` |
| Format | Banner |
| Placement | Shell above mini-player |
| Mediation | Must stay **1 active** |

### 2) beats_banner_home — player

| | |
|--|--|
| **Ad unit ID** | `ca-app-pub-4362362303618297/5870078159` |
| Format | Banner |
| Placement | Full player below cover |
| Mediation | **1 active** |

### 3) beats_interstitial_transition

| | |
|--|--|
| **Ad unit ID** | `ca-app-pub-4362362303618297/3651556033` |
| Format | Interstitial |
| Placement | Natural tab transitions when not playing |
| Cap | Unit 1/15 min; app cooldown ~8 min |
| Mediation | Fix to **1 active** if still 0 |

### 4) beats_native_home *(new email unit)*

| | |
|--|--|
| **Ad unit ID** | `ca-app-pub-4362362303618297/6245800878` |
| Format | Native advanced |
| Placement | Home mid-feed (`AdMobNativeCard` / `AdNativePlacement.home`) |
| Mediation | Add to Native mediation group → **1 active** |

### 5) native_playlist_list

| | |
|--|--|
| **Ad unit ID** | `ca-app-pub-4362362303618297/2185874587` |
| Format | Native advanced |
| Placement | Track / playlist lists mid (`AdNativePlacement.playlist`) |
| Mediation | Same Native group → **1 active** |

---

## Google test IDs (development only)

| Format | Test ID |
|--------|---------|
| Banner | `ca-app-pub-3940256099942544/9214589741` |
| Interstitial | `ca-app-pub-3940256099942544/1033173712` |
| Native advanced | `ca-app-pub-3940256099942544/2247696110` |

Never ship Play builds with test IDs.

---

## High-earning plan (safe for music)

1. Fix **interstitial + both natives** mediation → **1 active** each.  
2. Keep shell banner always available in foreground.  
3. Native Home + playlist in-feed (wired in app).  
4. Mute all ads in SDK.  
5. Never cover play controls; never force clicks.  
6. After 7–14 days: raise eCPM floors carefully if fill is healthy.

---

## App code map

| Placement | Unit | Status |
|-----------|------|--------|
| App shell sticky | Banner_2 `…3259355517` | In use |
| Full player below cover | beats_banner_home `…5870078159` | In use |
| Home mid native | beats_native_home `…6245800878` | In use (`AdMobNativeCard`) |
| Playlist list native | native_playlist_list `…2185874587` | In use (`AdMobNativeCard`) |
| Tab transition | Interstitial `…3651556033` | In use — needs mediation active |

File of record: `lib/data/services/admob_service.dart`.
