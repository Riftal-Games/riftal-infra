-- docs/specs/034-first-join-walkthrough.md, "The table". One row per account
-- the walkthrough has met, read on every instance it joins. A step write is
-- GREATEST in one statement, so an instance behind another never moves it
-- back. No row is deleted.
CREATE TABLE account_onboarding (
  account_id BIGINT UNSIGNED NOT NULL PRIMARY KEY,
  step TINYINT UNSIGNED NOT NULL DEFAULT 0,
  arrival_seen TINYINT UNSIGNED NOT NULL DEFAULT 0,
  updated_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  CONSTRAINT account_onboarding_step_range CHECK (step <= 12),
  CONSTRAINT account_onboarding_arrival_seen_flag CHECK (arrival_seen <= 1),
  CONSTRAINT account_onboarding_account_id_fk FOREIGN KEY (account_id) REFERENCES accounts (id)
);
