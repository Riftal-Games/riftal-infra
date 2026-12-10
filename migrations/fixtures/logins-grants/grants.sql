-- Fixture only, standing in for the parts of riftal-game's
-- lib/resources/sql/grants.sql that name these three plugins. The self-test
-- compares each login's privileges to this file's, so it cannot tell whether
-- riftal-game's file grants the same.
CREATE ROLE IF NOT EXISTS riftal_role_items;
CREATE ROLE IF NOT EXISTS riftal_role_rares;
CREATE ROLE IF NOT EXISTS riftal_role_welcome;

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

-- Spec 034. UPDATE (step) alone, so no row moves to another account.
GRANT SELECT, INSERT, UPDATE (step) ON account_onboarding TO riftal_role_welcome;
