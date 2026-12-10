-- docs/specs/035-rare-materials-and-supply-ledger.md, "The tables". Every
-- counter, seed and serial is a row here, keyed by pit shard, so no cap or
-- supply count lives in an instance's memory. material is the riftal: item id
-- the block yields.

-- One row per seeded block. A row is born `seeded`; only rare_break_claim
-- makes it `mined`, and rare_seed_claim expires a generation the mine has
-- reset past.
CREATE TABLE rare_seeds (
  seed_id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  shard VARCHAR(32) NOT NULL,
  mine_key VARCHAR(64) NOT NULL,
  generation INT UNSIGNED NOT NULL,
  x INT NOT NULL,
  y INT NOT NULL,
  z INT NOT NULL,
  material VARCHAR(64) CHARACTER SET ascii NOT NULL,
  state ENUM('seeded', 'mined', 'expired', 'lost') NOT NULL DEFAULT 'seeded',
  mined_by BIGINT UNSIGNED NULL,
  seeded_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  mined_at TIMESTAMP(3) NULL,
  UNIQUE KEY rare_seeds_position_uk (shard, mine_key, generation, x, y, z),
  KEY rare_seeds_state_idx (shard, mine_key, state, generation),
  CONSTRAINT rare_seeds_mined_by_fk FOREIGN KEY (mined_by) REFERENCES accounts (id),
  CONSTRAINT rare_seeds_mined_chk CHECK ((state = 'mined') = (mined_by IS NOT NULL AND mined_at IS NOT NULL))
);

-- Daily counters. scope is the literal 'shard', a mine key, or an account id
-- in decimal. day is the cap day the caller's rollover minute names, read on
-- the database's own UTC clock so every instance agrees on it.
CREATE TABLE rare_caps (
  shard VARCHAR(32) NOT NULL,
  scope VARCHAR(64) NOT NULL,
  material VARCHAR(64) CHARACTER SET ascii NOT NULL,
  day DATE NOT NULL,
  used INT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (shard, scope, material, day)
);

-- One row per Epic or Legendary item, keyed by the serial in its NBT (lib's
-- RiftItems). seed_id is NULL for an item no seed yielded. last_request_id is
-- the storage move that last changed the row, so its repeat changes nothing.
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
  CONSTRAINT rare_ledger_seed_id_fk FOREIGN KEY (seed_id) REFERENCES rare_seeds (seed_id),
  CONSTRAINT rare_ledger_minted_by_fk FOREIGN KEY (minted_by) REFERENCES accounts (id),
  CONSTRAINT rare_ledger_stored_chk CHECK ((state = 'stored') = (stored_in IS NOT NULL)
    AND (state = 'stored' OR stored_ref IS NULL))
);

-- Raises the shard and layer counters by as many seeds as both caps leave,
-- up to p_wanted, and answers that number in p_granted. A NULL p_layer_cap is
-- no layer cap. The claim comes before any block is written, so a crash
-- between the two under-seeds. The lock order is the shard counter, then the
-- layer counter, so two layers claiming at once queue on the shard's row.
DELIMITER $$
CREATE PROCEDURE rare_seed_claim(
  IN p_shard VARCHAR(32),
  IN p_mine_key VARCHAR(64),
  IN p_generation INT UNSIGNED,
  IN p_material VARCHAR(64) CHARACTER SET ascii,
  IN p_wanted INT,
  IN p_layer_cap INT,
  IN p_shard_cap INT,
  IN p_rollover_minute SMALLINT,
  OUT p_granted INT
)
BEGIN
  DECLARE v_day DATE;
  DECLARE v_shard_used BIGINT;
  DECLARE v_layer_used BIGINT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  IF p_shard IS NULL OR p_mine_key IS NULL OR p_generation IS NULL OR p_material IS NULL
    OR NOT IFNULL(p_wanted >= 0 AND p_shard_cap >= 0 AND p_rollover_minute BETWEEN 0 AND 1439, FALSE)
    OR p_layer_cap < 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'rare_seed_claim needs a shard, mine, generation, material, a wanted count, caps of 0 or more and a rollover minute below 1440';
  END IF;
  SET v_day = DATE(UTC_TIMESTAMP() - INTERVAL p_rollover_minute MINUTE);

  START TRANSACTION;
  UPDATE rare_seeds SET state = 'expired'
  WHERE shard = p_shard AND mine_key = p_mine_key AND state = 'seeded' AND generation < p_generation;
  INSERT INTO rare_caps (shard, scope, material, day)
  VALUES (p_shard, 'shard', p_material, v_day), (p_shard, p_mine_key, p_material, v_day)
  ON DUPLICATE KEY UPDATE used = used;
  SELECT used INTO v_shard_used FROM rare_caps
  WHERE shard = p_shard AND scope = 'shard' AND material = p_material AND day = v_day FOR UPDATE;
  SELECT used INTO v_layer_used FROM rare_caps
  WHERE shard = p_shard AND scope = p_mine_key AND material = p_material AND day = v_day FOR UPDATE;
  SET p_granted = GREATEST(0, LEAST(p_wanted, p_shard_cap - v_shard_used, IFNULL(p_layer_cap - v_layer_used, p_wanted)));
  UPDATE rare_caps SET used = used + p_granted
  WHERE shard = p_shard AND scope IN ('shard', p_mine_key) AND material = p_material AND day = v_day;
  COMMIT;
END$$
DELIMITER ;

-- Mines one seed for one account: `won` when the seed was `seeded` and the
-- account is under p_account_cap today, `capped` when it is not, `gone` when
-- the seed is missing or no longer `seeded`. p_serial is the serial the caller
-- minted for a serialised material, NULL for any other; a won claim writes its
-- ledger row as `live`. The seed row is locked first, so a second claim on the
-- same seed waits for the first and then reads it mined.
DELIMITER $$
CREATE PROCEDURE rare_break_claim(
  IN p_seed_id BIGINT UNSIGNED,
  IN p_account_id BIGINT UNSIGNED,
  IN p_account_cap INT,
  IN p_serial VARCHAR(64) CHARACTER SET ascii,
  IN p_rollover_minute SMALLINT,
  OUT p_outcome VARCHAR(16)
)
BEGIN
  DECLARE v_day DATE;
  DECLARE v_state VARCHAR(8);
  DECLARE v_shard VARCHAR(32);
  DECLARE v_material VARCHAR(64) CHARACTER SET ascii;
  DECLARE v_scope VARCHAR(64);
  DECLARE v_used BIGINT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  IF p_seed_id IS NULL OR p_account_id IS NULL
    OR NOT IFNULL(p_account_cap >= 0 AND p_rollover_minute BETWEEN 0 AND 1439, FALSE) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'rare_break_claim needs a seed, an account, a cap of 0 or more and a rollover minute below 1440';
  END IF;
  SET v_day = DATE(UTC_TIMESTAMP() - INTERVAL p_rollover_minute MINUTE);
  SET v_scope = CAST(p_account_id AS CHAR);

  START TRANSACTION;
  SELECT state, shard, material INTO v_state, v_shard, v_material
  FROM rare_seeds WHERE seed_id = p_seed_id FOR UPDATE;
  IF NOT IFNULL(v_state = 'seeded', FALSE) THEN
    ROLLBACK;
    SET p_outcome = 'gone';
  ELSE
    INSERT INTO rare_caps (shard, scope, material, day) VALUES (v_shard, v_scope, v_material, v_day)
    ON DUPLICATE KEY UPDATE used = used;
    SELECT used INTO v_used FROM rare_caps
    WHERE shard = v_shard AND scope = v_scope AND material = v_material AND day = v_day FOR UPDATE;
    IF v_used >= p_account_cap THEN
      ROLLBACK;
      SET p_outcome = 'capped';
    ELSE
      UPDATE rare_caps SET used = used + 1
      WHERE shard = v_shard AND scope = v_scope AND material = v_material AND day = v_day;
      UPDATE rare_seeds SET state = 'mined', mined_by = p_account_id, mined_at = CURRENT_TIMESTAMP(3)
      WHERE seed_id = p_seed_id;
      IF p_serial IS NOT NULL THEN
        INSERT INTO rare_ledger (serial, material, seed_id, minted_by)
        VALUES (p_serial, v_material, p_seed_id, p_account_id);
      END IF;
      COMMIT;
      SET p_outcome = 'won';
    END IF;
  END IF;
END$$
DELIMITER ;

-- One storage move of a serialised item, beside the storage's own move and
-- under its request id: `moved` when the row was in p_from_state and now
-- reads p_to_state, `wrong_state` when it was not, `unknown_serial` when no
-- row has the serial. A repeat of the request that last moved the row, with
-- the same target, is `moved` and changes nothing, so an answer lost on the
-- way back is settled by sending the same call again. Nothing leaves
-- `burned`.
DELIMITER $$
CREATE PROCEDURE rare_serial_move(
  IN p_serial VARCHAR(64) CHARACTER SET ascii,
  IN p_from_state VARCHAR(8),
  IN p_to_state VARCHAR(8),
  IN p_stored_in VARCHAR(32),
  IN p_stored_ref VARCHAR(64),
  IN p_request_id CHAR(36) CHARACTER SET ascii,
  OUT p_outcome VARCHAR(16)
)
BEGIN
  DECLARE v_found BOOLEAN DEFAULT FALSE;
  DECLARE v_state VARCHAR(8);
  DECLARE v_in VARCHAR(32);
  DECLARE v_ref VARCHAR(64);
  DECLARE v_last CHAR(36) CHARACTER SET ascii;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  IF p_serial IS NULL OR p_request_id IS NULL
    OR NOT IFNULL(p_from_state IN ('live', 'stored') AND p_to_state IN ('live', 'stored', 'burned')
      AND p_from_state <> p_to_state, FALSE)
    OR (p_to_state = 'stored') <> (p_stored_in IS NOT NULL)
    OR (p_to_state <> 'stored' AND p_stored_ref IS NOT NULL) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'rare_serial_move needs a serial, a request id, two different states with live or stored first, and a place only for stored';
  END IF;

  START TRANSACTION;
  SELECT state, stored_in, stored_ref, last_request_id, TRUE INTO v_state, v_in, v_ref, v_last, v_found
  FROM rare_ledger WHERE serial = p_serial FOR UPDATE;
  IF NOT v_found THEN
    ROLLBACK;
    SET p_outcome = 'unknown_serial';
  ELSEIF v_last <=> p_request_id THEN
    ROLLBACK;
    SET p_outcome = IF(v_state = p_to_state AND v_in <=> p_stored_in AND v_ref <=> p_stored_ref, 'moved', 'wrong_state');
  ELSEIF v_state <> p_from_state THEN
    ROLLBACK;
    SET p_outcome = 'wrong_state';
  ELSE
    UPDATE rare_ledger SET state = p_to_state, stored_in = p_stored_in, stored_ref = p_stored_ref,
      last_request_id = p_request_id, changed_at = CURRENT_TIMESTAMP(3)
    WHERE serial = p_serial;
    COMMIT;
    SET p_outcome = 'moved';
  END IF;
END$$
DELIMITER ;
