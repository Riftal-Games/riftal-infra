-- docs/specs/039-message-diet-wave-2.md, "The table". One row per account and
-- refusal reason it has been shown, read by effects/ on every instance the
-- account joins. Each showing adds one in a single statement, held at 255, so
-- two instances showing the same reason never lose a count. No row is deleted.
CREATE TABLE account_text_seen (
  account_id BIGINT UNSIGNED NOT NULL,
  text_key VARCHAR(64) NOT NULL,
  seen TINYINT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (account_id, text_key),
  CONSTRAINT account_text_seen_account_id_fk FOREIGN KEY (account_id) REFERENCES accounts (id)
);
