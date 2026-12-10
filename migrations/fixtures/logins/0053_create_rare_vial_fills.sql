-- docs/specs/035-rare-materials-and-supply-ledger.md, "Soul Vial fill". One
-- row per fill, written before the killer's vial is swapped. day is the cap
-- day as rare_caps keys it. The limits are per account across shards; only
-- the shard's daily cap is a rare_caps counter.
CREATE TABLE rare_vial_fills (
  fill_id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  killer BIGINT UNSIGNED NOT NULL,
  victim BIGINT UNSIGNED NOT NULL,
  filled_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  day DATE NOT NULL,
  KEY rare_vial_fills_killer_idx (killer, day),
  KEY rare_vial_fills_victim_idx (victim, day),
  KEY rare_vial_fills_pair_idx (killer, victim, filled_at),
  CONSTRAINT rare_vial_fills_killer_fk FOREIGN KEY (killer) REFERENCES accounts (id),
  CONSTRAINT rare_vial_fills_victim_fk FOREIGN KEY (victim) REFERENCES accounts (id),
  CONSTRAINT rare_vial_fills_pair_chk CHECK (killer <> victim)
);

-- Writes one fill for the kill and answers `filled`, or writes nothing and
-- answers the first limit it meets: `shard` at the shard's cap for the day,
-- `pair` when the two accounts have a fill either way round within
-- p_pair_hours, `killer` or `victim` at that account's count for the day.
-- Both account rows are locked first, so two instances filling for one
-- account queue and the second counts the first's fill; then the shard's.
DELIMITER $$
CREATE PROCEDURE rare_vial_fill(
  IN p_shard VARCHAR(32),
  IN p_material VARCHAR(64) CHARACTER SET ascii,
  IN p_killer BIGINT UNSIGNED,
  IN p_victim BIGINT UNSIGNED,
  IN p_pair_hours INT,
  IN p_killer_day INT,
  IN p_victim_day INT,
  IN p_shard_cap INT,
  IN p_rollover_minute SMALLINT,
  OUT p_outcome VARCHAR(16)
)
BEGIN
  DECLARE v_day DATE;
  DECLARE v_accounts INT;
  DECLARE v_shard_used BIGINT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  IF p_shard IS NULL OR p_material IS NULL OR p_killer IS NULL OR p_victim IS NULL OR p_killer = p_victim
    OR NOT IFNULL(p_pair_hours >= 0 AND p_killer_day >= 0 AND p_victim_day >= 0 AND p_shard_cap >= 0
      AND p_rollover_minute BETWEEN 0 AND 1439, FALSE) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'rare_vial_fill needs a shard, a material, two different accounts, limits of 0 or more and a rollover minute below 1440';
  END IF;
  SET v_day = DATE(UTC_TIMESTAMP() - INTERVAL p_rollover_minute MINUTE);

  START TRANSACTION;
  SELECT COUNT(*) INTO v_accounts FROM accounts WHERE id IN (p_killer, p_victim) FOR UPDATE;
  INSERT INTO rare_caps (shard, scope, material, day) VALUES (p_shard, 'shard', p_material, v_day)
  ON DUPLICATE KEY UPDATE used = used;
  SELECT used INTO v_shard_used FROM rare_caps
  WHERE shard = p_shard AND scope = 'shard' AND material = p_material AND day = v_day FOR UPDATE;
  IF v_shard_used >= p_shard_cap THEN
    ROLLBACK;
    SET p_outcome = 'shard';
  ELSEIF EXISTS (SELECT 1 FROM rare_vial_fills
    WHERE ((killer = p_killer AND victim = p_victim) OR (killer = p_victim AND victim = p_killer))
      AND filled_at > CURRENT_TIMESTAMP(3) - INTERVAL p_pair_hours HOUR) THEN
    ROLLBACK;
    SET p_outcome = 'pair';
  ELSEIF (SELECT COUNT(*) FROM rare_vial_fills WHERE killer = p_killer AND day = v_day) >= p_killer_day THEN
    ROLLBACK;
    SET p_outcome = 'killer';
  ELSEIF (SELECT COUNT(*) FROM rare_vial_fills WHERE victim = p_victim AND day = v_day) >= p_victim_day THEN
    ROLLBACK;
    SET p_outcome = 'victim';
  ELSE
    INSERT INTO rare_vial_fills (killer, victim, day) VALUES (p_killer, p_victim, v_day);
    UPDATE rare_caps SET used = used + 1
    WHERE shard = p_shard AND scope = 'shard' AND material = p_material AND day = v_day;
    COMMIT;
    SET p_outcome = 'filled';
  END IF;
END$$
DELIMITER ;
