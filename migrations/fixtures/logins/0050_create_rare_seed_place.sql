-- docs/specs/035-rare-materials-and-supply-ledger.md, "Seeding" and the boot
-- reconcile. The rares login holds no write on rare_seeds, so seed rows change
-- only here.

-- Writes one `seeded` row per [x, y, z] of p_positions for a generation
-- rare_seed_claim granted, all or none, and answers how many in p_placed. A
-- generation below the mine's newest row is refused: a later reset has
-- claimed past it and its blocks are gone.
DELIMITER $$
CREATE PROCEDURE rare_seed_place(
  IN p_shard VARCHAR(32),
  IN p_mine_key VARCHAR(64),
  IN p_generation INT UNSIGNED,
  IN p_material VARCHAR(64) CHARACTER SET ascii,
  IN p_positions JSON,
  OUT p_placed INT
)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  IF p_shard IS NULL OR p_mine_key IS NULL OR p_generation IS NULL OR p_material IS NULL
    OR NOT IFNULL(JSON_TYPE(p_positions) = 'ARRAY', FALSE) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'rare_seed_place needs a shard, mine, generation, material and an array of positions';
  END IF;

  START TRANSACTION;
  IF EXISTS (SELECT 1 FROM rare_seeds
    WHERE shard = p_shard AND mine_key = p_mine_key AND generation > p_generation) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'rare_seed_place refuses a generation below the mine''s newest';
  END IF;
  INSERT INTO rare_seeds (shard, mine_key, generation, x, y, z, material)
  SELECT p_shard, p_mine_key, p_generation, p.x, p.y, p.z, p_material
  FROM JSON_TABLE(p_positions, '$[*]' COLUMNS (
    x INT PATH '$[0]' ERROR ON EMPTY ERROR ON ERROR,
    y INT PATH '$[1]' ERROR ON EMPTY ERROR ON ERROR,
    z INT PATH '$[2]' ERROR ON EMPTY ERROR ON ERROR
  )) AS p;
  SET p_placed = ROW_COUNT();
  COMMIT;
END$$
DELIMITER ;

-- A `seeded` row whose block a restart found gone becomes `lost`. Any other
-- state stays, so a break claimed meanwhile stays `mined`.
DELIMITER $$
CREATE PROCEDURE rare_seed_lose(IN p_seed_id BIGINT UNSIGNED)
BEGIN
  UPDATE rare_seeds SET state = 'lost' WHERE seed_id = p_seed_id AND state = 'seeded';
END$$
DELIMITER ;
