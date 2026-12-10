-- The tables rare-census.sh reads, with the columns and types riftal-game's
-- migrations 0020, 0025, 0043 and 0048 give them, less the keys into accounts.
-- That repo is private and this CI does not check it out, so the self-test
-- applies this copy to a throwaway database.
CREATE TABLE rare_seeds (
  seed_id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  shard VARCHAR(32) NOT NULL
);

CREATE TABLE rare_ledger (
  serial VARCHAR(64) CHARACTER SET ascii NOT NULL PRIMARY KEY,
  material VARCHAR(64) CHARACTER SET ascii NOT NULL,
  seed_id BIGINT UNSIGNED NULL,
  minted_by BIGINT UNSIGNED NOT NULL,
  minted_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  state ENUM('live', 'stored', 'burned') NOT NULL DEFAULT 'live',
  stored_in VARCHAR(32) NULL,
  stored_ref VARCHAR(64) NULL,
  last_request_id CHAR(36) CHARACTER SET ascii NULL,
  changed_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  CONSTRAINT rare_ledger_seed_id_fk FOREIGN KEY (seed_id) REFERENCES rare_seeds (seed_id)
);

CREATE TABLE cell_stash_slots (
  account_id BIGINT UNSIGNED NOT NULL,
  slot SMALLINT UNSIGNED NOT NULL,
  item MEDIUMBLOB NULL,
  PRIMARY KEY (account_id, slot)
);

CREATE TABLE gang_vault_slots (
  gang_id BIGINT UNSIGNED NOT NULL,
  slot SMALLINT UNSIGNED NOT NULL,
  item MEDIUMBLOB NULL,
  PRIMARY KEY (gang_id, slot)
);

CREATE TABLE listings (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  item_bytes BLOB NOT NULL,
  state ENUM('listed', 'sold', 'cancelled') NOT NULL DEFAULT 'listed',
  collected_by_request_id CHAR(36) CHARACTER SET ascii NULL
);
