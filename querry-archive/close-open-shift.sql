-- Close the open shift the way the Staff Portal's "Close shift" button does, for demo data.
-- Run it after refresh-demo-dates.sql, which moved the open shift to yesterday: the shift is then
-- closed at the end of that business day (13 hours after it opened, or now if that is earlier).
--
--   the shift     closed with the drawer counted exactly as expected (no over or short) and
--                 nothing kept in the drawer, closed by the admin who opened it
--   staff         everyone still clocked in is clocked out at the closing time
--   cashier app   signed out, so the next shift is opened by whoever signs in next
--   queue         leftover orders are cleared from the queue screens, as at a real closing
--
-- It stops and changes nothing if: no shift is open; the safe, PayMongo or GCash account is in
-- use (closing moves money into them, which only the app can record: use the Close shift button);
-- a delivery is unfinished; or a GCash payment is waiting to be checked.
--
-- STEP 1: run only the PREVIEW part. STEP 2: run the whole file.

-- ── PREVIEW (read only) ──────────────────────────────────────────────────────────────────────
SELECT s.shift_id, TO_CHAR(s.opened_at AT TIME ZONE 'Asia/Manila', 'Mon DD HH12:MI AM') AS opened,
  TO_CHAR(LEAST(s.opened_at + INTERVAL '13 hours', CURRENT_TIMESTAMP) AT TIME ZONE 'Asia/Manila', 'Mon DD HH12:MI AM') AS will_close_at,
  ss.expected_cash, (SELECT COUNT(*) FROM sales_orders so WHERE so.shift_id = s.shift_id) AS orders,
  (SELECT COUNT(*) FROM sales_orders WHERE queue_status IN ('waiting', 'served')) AS left_in_queue
FROM shifts s JOIN shift_summaries ss ON ss.shift_id = s.shift_id
WHERE s.closed_at IS NULL;
-- ── END OF PREVIEW ───────────────────────────────────────────────────────────────────────────

BEGIN;

DO $$
DECLARE
  target INT;
  close_at TIMESTAMPTZ;
  closer INT;
  expected NUMERIC;
  problem TEXT;
BEGIN
  SELECT shift_id, LEAST(opened_at + INTERVAL '13 hours', CURRENT_TIMESTAMP), opened_by INTO target, close_at, closer
  FROM shifts WHERE closed_at IS NULL ORDER BY shift_id DESC LIMIT 1 FOR UPDATE;
  IF target IS NULL THEN RAISE EXCEPTION 'No shift is open. Nothing was changed.'; END IF;

  SELECT string_agg(label, '; ') INTO problem FROM (
    SELECT 'the safe, PayMongo or GCash account is in use, so close it with the Close shift button in the Staff Portal' AS label
      WHERE EXISTS (SELECT 1 FROM treasury_accounts WHERE opened_at IS NOT NULL AND is_archived = FALSE)
    UNION ALL SELECT 'a delivery is unfinished (see the Deliveries page)'
      WHERE EXISTS (SELECT 1 FROM deliveries d JOIN sales_orders so ON so.order_id = d.order_id
        WHERE so.status = 'completed' AND (d.status IN ('preparing', 'ready', 'out', 'failed') OR (d.payment = 'cod' AND d.cod_collected IS NOT NULL AND d.cod_remitted_at IS NULL)))
    UNION ALL SELECT 'a GCash payment from the mobile menu is waiting to be checked'
      WHERE EXISTS (SELECT 1 FROM payment_checkouts WHERE provider = 'gcash_direct' AND status = 'awaiting_confirmation')
  ) found;
  IF problem IS NOT NULL THEN RAISE EXCEPTION 'Cannot close shift %: %. Nothing was changed.', target, problem; END IF;

  -- Whoever opened it closes it; an active admin if that account is gone.
  IF closer IS NULL OR NOT EXISTS (SELECT 1 FROM admin_users WHERE admin_id = closer) THEN
    SELECT admin_id INTO closer FROM admin_users WHERE LOWER(role) = 'admin' AND is_active ORDER BY admin_id LIMIT 1;
  END IF;
  SELECT expected_cash INTO expected FROM shift_summaries WHERE shift_id = target;

  UPDATE shifts SET closed_at = close_at, closed_by = closer, expected_cash = expected, counted_cash = expected, float_kept = 0
  WHERE shift_id = target;
  UPDATE employee_time_logs SET time_out = GREATEST(time_in, close_at) WHERE time_out IS NULL;
  UPDATE user_sessions SET ended_at = CURRENT_TIMESTAMP, end_reason = 'shift_closed' WHERE app = 'cashier' AND ended_at IS NULL;
  UPDATE order_stations os SET status = 'picked_up', picked_up_at = COALESCE(os.picked_up_at, close_at)
  FROM sales_orders so WHERE so.order_id = os.order_id AND so.queue_status IN ('waiting', 'served') AND os.status <> 'picked_up';
  UPDATE sales_orders SET queue_status = 'flushed', served_at = COALESCE(served_at, close_at) WHERE queue_status IN ('waiting', 'served');

  RAISE NOTICE 'Closed shift % at %, with ₱% counted (as expected).', target, close_at AT TIME ZONE 'Asia/Manila', expected;
END $$;

COMMIT;

-- Result: open_shifts should be 0 and left_in_queue 0
SELECT (SELECT COUNT(*) FROM shifts WHERE closed_at IS NULL) AS open_shifts,
  (SELECT COUNT(*) FROM sales_orders WHERE queue_status IN ('waiting', 'served')) AS left_in_queue,
  (SELECT COUNT(*) FROM employee_time_logs WHERE time_out IS NULL) AS still_clocked_in;
