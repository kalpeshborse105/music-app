-- ====================================================================
-- PROPOSAL ONLY — DO NOT APPLY TO PRODUCTION WITHOUT OWNER APPROVAL
-- ====================================================================
-- Kalpkrut Beats — Production compatibility for durable section tracks
-- Migration: 20261110_catalog_durable_sync_production_compat.sql
--
-- Replaces the risky parts of 20261109_catalog_durable_sync.sql for live use.
-- Target production evidence:
--   * public.catalog_sections exists with ~91 rows (MUST be preserved)
--   * public.catalog_section_tracks does NOT exist yet
--   * catalog_sections.updated_at exists with DEFAULT NOW() (no trigger here)
--
-- Design rules:
--   * Never DROP / recreate catalog_sections
--   * Never DELETE or reinsert catalogue membership rows
--   * Additive columns only (IF NOT EXISTS)
--   * Preserve legacy last_error JSON metadata bags
--   * SECURITY DEFINER with fixed search_path
--   * EXECUTE granted ONLY to service_role (Flask). Never to authenticated/anon.
--   * Omit catalog_sync_jobs — current Flask API uses local
--     data/catalog_sync_jobs.json, not a Supabase table
-- ====================================================================

-- 0) Extension used by gen_random_uuid() (no-op if already present on Supabase)
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1) Additive metadata columns on existing catalog_sections (91 rows untouched)
ALTER TABLE public.catalog_sections
    ADD COLUMN IF NOT EXISTS content_hash TEXT,
    ADD COLUMN IF NOT EXISTS content_version BIGINT DEFAULT 1,
    ADD COLUMN IF NOT EXISTS track_count INT DEFAULT 0,
    ADD COLUMN IF NOT EXISTS custom_tracks JSONB DEFAULT '[]'::jsonb,
    ADD COLUMN IF NOT EXISTS excluded_track_ids JSONB DEFAULT '[]'::jsonb,
    ADD COLUMN IF NOT EXISTS display_mode TEXT DEFAULT 'playlists';

-- 2) Durable normalized track storage (empty on first apply)
CREATE TABLE IF NOT EXISTS public.catalog_section_tracks (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    section_id UUID NOT NULL REFERENCES public.catalog_sections(id) ON DELETE CASCADE,
    section_key TEXT NOT NULL,
    track_id TEXT NOT NULL,
    position INT NOT NULL DEFAULT 1,
    title TEXT NOT NULL,
    artist TEXT,
    album TEXT,
    artwork_url TEXT,
    duration_ms INT DEFAULT 0,
    language TEXT,
    year TEXT,
    source_metadata JSONB DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW(),
    CONSTRAINT uq_catalog_section_track UNIQUE (section_id, track_id)
);

CREATE INDEX IF NOT EXISTS idx_section_tracks_lookup
    ON public.catalog_section_tracks(section_id, position ASC);

CREATE INDEX IF NOT EXISTS idx_section_tracks_by_key
    ON public.catalog_section_tracks(section_key, position ASC);

CREATE INDEX IF NOT EXISTS idx_section_tracks_track_id
    ON public.catalog_section_tracks(track_id);

-- 3) RLS for catalog_section_tracks
ALTER TABLE public.catalog_section_tracks ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'catalog_section_tracks'
          AND policyname = 'Public can view active section tracks'
    ) THEN
        CREATE POLICY "Public can view active section tracks"
            ON public.catalog_section_tracks FOR SELECT
            USING (
                EXISTS (
                    SELECT 1 FROM public.catalog_sections s
                    WHERE s.id = catalog_section_tracks.section_id
                      AND s.is_enabled = TRUE
                      AND (s.campaign_start IS NULL OR s.campaign_start <= NOW())
                      AND (s.campaign_end IS NULL OR s.campaign_end >= NOW())
                )
            );
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'catalog_section_tracks'
          AND policyname = 'Admins can manage section tracks'
    ) THEN
        CREATE POLICY "Admins can manage section tracks"
            ON public.catalog_section_tracks FOR ALL
            USING (
                EXISTS (
                    SELECT 1 FROM public.profiles
                    WHERE profiles.id = auth.uid() AND profiles.role = 'admin'
                )
            )
            WITH CHECK (
                EXISTS (
                    SELECT 1 FROM public.profiles
                    WHERE profiles.id = auth.uid() AND profiles.role = 'admin'
                )
            );
    END IF;
END $$;

-- 4) Atomic per-section track snapshot replacement
--    * Single PL/pgSQL function = one transaction (any RAISE rolls back DELETE)
--    * Validate payload BEFORE delete (empty/duplicate IDs, section key match)
--    * Only deletes/inserts rows for p_section_id
--    * NEVER nulls last_error; never touches Admin display_* / artwork / group
--    * NEVER overwrites catalog_sections.created_at
--    * Safe duration parse: null/empty/malformed -> 0; valid duration_ms preserved
CREATE OR REPLACE FUNCTION public.replace_catalog_section_tracks(
    p_section_id UUID,
    p_section_key TEXT,
    p_content_hash TEXT,
    p_tracks JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_track JSONB;
    v_pos INT := 1;
    v_inserted INT := 0;
    v_new_version BIGINT;
    v_tracks JSONB;
    v_db_key TEXT;
    v_canonical_key TEXT;
    v_track_id TEXT;
    v_duration_ms INT;
    v_seen_ids TEXT[] := ARRAY[]::TEXT[];
    v_elem JSONB;
    v_raw TEXT;
BEGIN
    IF p_section_id IS NULL THEN
        RAISE EXCEPTION 'p_section_id is required';
    END IF;

    -- Parent must exist; bind to canonical catalogue key
    SELECT s.key INTO v_db_key
    FROM public.catalog_sections s
    WHERE s.id = p_section_id;

    IF v_db_key IS NULL THEN
        RAISE EXCEPTION 'catalog_sections row not found for id %', p_section_id;
    END IF;

    -- Reject mismatched key so a wrong p_section_key cannot corrupt associations
    IF p_section_key IS NOT NULL AND length(trim(p_section_key)) > 0 THEN
        IF lower(trim(p_section_key)) <> lower(trim(v_db_key)) THEN
            RAISE EXCEPTION
                'section key mismatch for id %: payload key "%" != catalogue key "%"',
                p_section_id, trim(p_section_key), v_db_key;
        END IF;
    END IF;

    v_canonical_key := v_db_key;

    v_tracks := COALESCE(p_tracks, '[]'::jsonb);
    IF jsonb_typeof(v_tracks) <> 'array' THEN
        RAISE EXCEPTION 'p_tracks must be a JSON array';
    END IF;

    -- Pre-validate identities before mutating any rows
    FOR v_elem IN SELECT * FROM jsonb_array_elements(v_tracks)
    LOOP
        IF jsonb_typeof(v_elem) <> 'object' THEN
            RAISE EXCEPTION 'each track in p_tracks must be a JSON object';
        END IF;

        v_track_id := NULLIF(trim(COALESCE(v_elem->>'id', v_elem->>'token', '')), '');
        IF v_track_id IS NULL THEN
            RAISE EXCEPTION
                'track at position % is missing a non-empty id/token',
                v_pos;
        END IF;

        IF v_track_id = ANY (v_seen_ids) THEN
            RAISE EXCEPTION
                'duplicate track_id "%" in snapshot for section %',
                v_track_id, p_section_id;
        END IF;

        v_seen_ids := array_append(v_seen_ids, v_track_id);
        v_pos := v_pos + 1;
    END LOOP;

    -- Scope: this section only (rolls back if later INSERT fails)
    DELETE FROM public.catalog_section_tracks
    WHERE section_id = p_section_id;

    v_pos := 1;
    FOR v_track IN SELECT * FROM jsonb_array_elements(v_tracks)
    LOOP
        v_track_id := NULLIF(trim(COALESCE(v_track->>'id', v_track->>'token', '')), '');

        -- Prefer duration_ms; else duration (seconds) * 1000; never raise on bad values
        v_duration_ms := 0;
        BEGIN
            v_raw := NULLIF(trim(COALESCE(v_track->>'duration_ms', '')), '');
            IF v_raw IS NOT NULL AND v_raw ~ '^-?[0-9]+(\.[0-9]+)?$' THEN
                v_duration_ms := GREATEST(trunc(v_raw::NUMERIC)::INT, 0);
            ELSE
                v_raw := NULLIF(trim(COALESCE(v_track->>'duration', '')), '');
                IF v_raw IS NOT NULL AND v_raw ~ '^-?[0-9]+(\.[0-9]+)?$' THEN
                    v_duration_ms := GREATEST(trunc(v_raw::NUMERIC)::INT, 0) * 1000;
                END IF;
            END IF;
        EXCEPTION
            WHEN others THEN
                v_duration_ms := 0;
        END;

        INSERT INTO public.catalog_section_tracks (
            section_id,
            section_key,
            track_id,
            position,
            title,
            artist,
            album,
            artwork_url,
            duration_ms,
            language,
            year,
            source_metadata,
            updated_at
        ) VALUES (
            p_section_id,
            v_canonical_key,
            v_track_id,
            v_pos,
            COALESCE(NULLIF(v_track->>'title', ''), 'Untitled'),
            v_track->>'artist',
            v_track->>'album',
            COALESCE(v_track->>'artwork_url', v_track->>'thumbnail', v_track->>'image'),
            v_duration_ms,
            COALESCE(NULLIF(v_track->>'language', ''), 'all'),
            v_track->>'year',
            v_track,
            NOW()
        );

        v_pos := v_pos + 1;
        v_inserted := v_inserted + 1;
    END LOOP;

    -- Update hash/version/refresh only — preserve last_error (legacy bags) and
    -- do not force provider_status / display_* / artwork / title / group / created_at.
    UPDATE public.catalog_sections
    SET
        content_hash = p_content_hash,
        content_version = COALESCE(content_version, 0) + 1,
        track_count = v_inserted,
        last_refresh = NOW(),
        updated_at = NOW()
        -- intentionally NOT setting: last_error, provider_status, display_*,
        -- custom_artwork_url, created_at
    WHERE id = p_section_id
    RETURNING content_version INTO v_new_version;

    RETURN jsonb_build_object(
        'success', TRUE,
        'section_id', p_section_id,
        'section_key', v_canonical_key,
        'tracks_saved', v_inserted,
        'content_hash', p_content_hash,
        'content_version', v_new_version
    );
END;
$$;

-- Ownership: postgres on Supabase (no-op if already)
ALTER FUNCTION public.replace_catalog_section_tracks(UUID, TEXT, TEXT, JSONB)
    OWNER TO postgres;

-- Privileged RPC: service_role only. Authenticated/anon must NOT execute this
-- DEFINER function (it deletes/replaces tracks and updates catalog_sections).
REVOKE ALL ON FUNCTION public.replace_catalog_section_tracks(UUID, TEXT, TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.replace_catalog_section_tracks(UUID, TEXT, TEXT, JSONB)
    FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION public.replace_catalog_section_tracks(UUID, TEXT, TEXT, JSONB)
    TO service_role;

-- service_role bypasses RLS; grant table privileges for clarity / tooling.
-- Clients read via RLS SELECT policies; they never call the replace RPC.
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.catalog_section_tracks TO service_role;
GRANT SELECT ON TABLE public.catalog_section_tracks TO anon, authenticated;

-- ====================================================================
-- NOT INCLUDED (intentionally):
--   * catalog_sync_jobs table — unused by current Flask (local JSON queue)
--   * updated_at BEFORE UPDATE trigger — see
--       20261110_catalog_sections_updated_at_trigger.sql (separate proposal)
-- ====================================================================
