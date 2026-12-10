-- Fixture only, standing in for the parts of riftal-game's
-- lib/resources/sql/grants.sql that name these three plugins, and effects' one
-- line on account_text_seen. The self-test
-- compares each login's privileges to this file's, so it cannot tell whether
-- riftal-game's file grants the same.
CREATE ROLE IF NOT EXISTS riftal_role_items;
CREATE ROLE IF NOT EXISTS riftal_role_rares;
CREATE ROLE IF NOT EXISTS riftal_role_welcome;
CREATE ROLE IF NOT EXISTS riftal_role_effects;

-- Spec 036: one row per registry version, never updated or deleted.
GRANT SELECT, INSERT ON item_registry TO riftal_role_items;

-- Spec 035: every write goes through the DEFINER procedures.
GRANT SELECT ON rare_seeds TO riftal_role_rares;
GRANT SELECT ON rare_caps TO riftal_role_rares;
GRANT SELECT ON rare_ledger TO riftal_role_rares;
GRANT EXECUTE ON PROCEDURE rare_seed_claim TO riftal_role_rares;
GRANT EXECUTE ON PROCEDURE rare_break_claim TO riftal_role_rares;
GRANT EXECUTE ON PROCEDURE rare_serial_move TO riftal_role_rares;
GRANT EXECUTE ON PROCEDURE rare_seed_place TO riftal_role_rares;
GRANT EXECUTE ON PROCEDURE rare_seed_lose TO riftal_role_rares;
-- No privilege on rare_vial_fills: the DEFINER procedure holds every limit.
GRANT EXECUTE ON PROCEDURE rare_vial_fill TO riftal_role_rares;

-- Spec 039. No UPDATE (text_key), so no statement moves one count onto another.
GRANT SELECT, INSERT, UPDATE (seen) ON account_text_seen TO riftal_role_effects;

-- Spec 034. UPDATE (step) alone, so no row moves to another account.
GRANT SELECT, INSERT, UPDATE (step) ON account_onboarding TO riftal_role_welcome;
