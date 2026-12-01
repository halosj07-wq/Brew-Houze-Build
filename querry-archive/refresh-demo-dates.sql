-- Refresh the demo data's dates for a presentation (ALL DEMO DATA ONLY: never run this on real
-- café records). Every date in the café's records moves forward by the same number of days, so the
-- latest day with orders becomes YESTERDAY. Dashboards, "last 7 days", finance and the forecast look
-- current again, and today starts empty for live demos. The sales pattern itself does not change.
--
-- Moved: orders, shifts, time logs, stock history, deliveries, expenses, treasury, promotions,
-- loyalty, insights, audit log and every other record date (found automatically, so tables added
-- later are included). A past date never moves past now; upcoming dates (a promotion's end) move
-- with the rest.
-- Not moved: birthdays; expiry times (so expired carts, ID checks and claims stay expired);
-- sign-in records (sessions, trusted devices, 2FA codes, reset links, login failures, the security
-- log) and store settings.
--
-- STEP 1: run only the PREVIEW part (select it, press Run) and check the dates.
-- STEP 2: run the whole file. Safe to run again: it only moves dates when the latest orders are
-- older than yesterday.

-- ── PREVIEW (read only) ──────────────────────────────────────────────────────────────────────
WITH last AS (
  SELECT MAX((created_at AT TIME ZONE 'UTC') AT TIME ZONE 'Asia/Manila')::date AS last_day FROM sales_orders
), today AS (SELECT (CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Manila')::date AS today)
SELECT last.last_day AS latest_orders_on, today.today, (today.today - 1) - last.last_day AS days_to_move,
  (SELECT COUNT(*) FROM sales_orders) AS orders,
  (SELECT COUNT(*) FROM shifts WHERE closed_at IS NULL) AS open_shifts
FROM last, today;
-- ── END OF PREVIEW ───────────────────────────────────────────────────────────────────────────

BEGIN;

DO $$
DECLARE
  last_day DATE;
  days INT;
  t RECORD;
  set_list TEXT;
  skip_tables CONSTANT TEXT[] := ARRAY['user_sessions', 'customer_sessions', 'trusted_devices', 'login_challenges',
    'password_reset_tokens', 'customer_password_resets', 'customer_login_failures', 'security_events', 'store_settings'];
  skip_columns CONSTANT TEXT[] := ARRAY['birthday', 'expires_at', 'trusted_until'];
BEGIN
  SELECT MAX((created_at AT TIME ZONE 'UTC') AT TIME ZONE 'Asia/Manila')::date INTO last_day FROM sales_orders;
  IF last_day IS NULL THEN RAISE EXCEPTION 'There are no orders to move. Nothing was changed.'; END IF;
  days := ((CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Manila')::date - 1) - last_day;
  IF days <= 0 THEN
    RAISE NOTICE 'The latest orders are already from yesterday or today. Nothing was changed.';
    RETURN;
  END IF;
  IF days > 400 THEN RAISE EXCEPTION 'That would move dates by % days, which looks wrong. Nothing was changed.', days; END IF;

  FOR t IN
    SELECT c.table_name,
      -- A past date moves forward but never past now (records edited after the last orders would
      -- otherwise land in the future); a date already in the future (an upcoming event) just moves.
      string_agg(format('%1$I = CASE WHEN %1$I IS NULL THEN NULL WHEN %1$I <= %2$s THEN LEAST(%1$I + %3$s, %2$s) ELSE %1$I + %3$s END',
        c.column_name,
        CASE c.data_type WHEN 'date' THEN '(CURRENT_TIMESTAMP AT TIME ZONE ''Asia/Manila'')::date'
          WHEN 'timestamp without time zone' THEN '(CURRENT_TIMESTAMP AT TIME ZONE ''UTC'')' ELSE 'CURRENT_TIMESTAMP' END,
        CASE WHEN c.data_type = 'date' THEN days::text ELSE format('INTERVAL %L', days || ' days') END), ', ') AS sets
    FROM information_schema.columns c
    JOIN information_schema.tables tb ON tb.table_schema = c.table_schema AND tb.table_name = c.table_name AND tb.table_type = 'BASE TABLE'
    WHERE c.table_schema = 'public'
      AND c.data_type IN ('date', 'timestamp without time zone', 'timestamp with time zone')
      AND NOT (c.table_name = ANY (skip_tables))
      AND NOT (c.column_name = ANY (skip_columns))
    GROUP BY c.table_name
  LOOP
    EXECUTE format('UPDATE public.%I SET %s', t.table_name, t.sets);
  END LOOP;

  RAISE NOTICE 'Moved every record date forward by % days (latest orders were on %).', days, last_day;
END $$;

COMMIT;

-- Result: latest_orders_on should now be yesterday
SELECT MAX((created_at AT TIME ZONE 'UTC') AT TIME ZONE 'Asia/Manila')::date AS latest_orders_on,
  (CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Manila')::date - 1 AS yesterday,
  COUNT(*) AS orders
FROM sales_orders;
