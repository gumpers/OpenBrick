-- The whole of what the waitlist keeps. No IP address, no user agent, no name.
--
--   id               random, used in links so no email address appears in a URL
--   email            lowercased
--   created_at       when the address was first entered (Unix seconds)
--   confirmed_at     when the link in the email was pressed; NULL until then
--   confirm_sent_at  when the last confirmation email went out
--
-- Rows with confirmed_at NULL are deleted after 7 days by the cron trigger.

CREATE TABLE IF NOT EXISTS signups (
  id              TEXT PRIMARY KEY,
  email           TEXT NOT NULL UNIQUE,
  created_at      INTEGER NOT NULL,
  confirmed_at    INTEGER,
  confirm_sent_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS signups_created_at ON signups (created_at);
