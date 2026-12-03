-- ====================================================================
-- PROPOSAL ONLY — DO NOT APPLY TO PRODUCTION WITHOUT OWNER APPROVAL
-- ====================================================================
-- Kalpkrut Beats — catalog_sections.updated_at auto-bump on UPDATE
--
-- Evidence: export of 91 rows had created_at == updated_at for every row
-- while last_refresh and last_error.updated_at (JSON bag) advanced. Schema
-- only has DEFAULT NOW() on insert; there is no BEFORE UPDATE trigger.
--
-- API fix (server.py) now also sends the updated_at column on upsert.
-- This trigger is defense-in-depth so any future UPDATE path still bumps
-- the column even if the client omits it.
-- ====================================================================

CREATE OR REPLACE FUNCTION public.set_catalog_sections_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_catalog_sections_updated_at ON public.catalog_sections;

CREATE TRIGGER trg_catalog_sections_updated_at
    BEFORE UPDATE ON public.catalog_sections
    FOR EACH ROW
    EXECUTE FUNCTION public.set_catalog_sections_updated_at();

-- Optional one-time backfill (owner-approved only):
-- UPDATE public.catalog_sections
-- SET updated_at = COALESCE(last_refresh, created_at, NOW())
-- WHERE updated_at IS NOT DISTINCT FROM created_at;
