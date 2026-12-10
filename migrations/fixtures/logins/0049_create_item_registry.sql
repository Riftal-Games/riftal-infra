-- docs/specs/036-custom-item-registrar-and-items.md, "The table". One row per
-- items.yml registry_version, with its id list so a mismatch names the first
-- differing id. The first instance to boot a version inserts it with INSERT
-- IGNORE and reads it back, so two booting at once keep one row. A row is
-- never updated or deleted.
CREATE TABLE item_registry (
  registry_version INT UNSIGNED NOT NULL PRIMARY KEY,
  ids_sha256 CHAR(64) NOT NULL,
  ids TEXT NOT NULL,
  written_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3)
);
