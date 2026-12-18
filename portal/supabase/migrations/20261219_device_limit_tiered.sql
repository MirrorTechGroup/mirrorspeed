-- ============================================================
-- 2026-12-19: Device limit trigger → tiered (free 4 / paid 8)
-- 007 写死 >= 3，API (mobile/device) 早已改为免费 4 / 付费 8，
-- 第 3 台活跃设备 INSERT 被触发器打回：
--   "Device limit reached: maximum 3 devices per account"
-- 付费判定与 mobile/device 同口径：存在 status='active' 的订阅即付费。
-- ============================================================

CREATE OR REPLACE FUNCTION check_device_limit()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
  v_paid  boolean;
  v_limit int;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM public.subscriptions
    WHERE user_id = NEW.user_id AND status = 'active'
  ) INTO v_paid;
  v_limit := CASE WHEN v_paid THEN 8 ELSE 4 END;
  IF (
    SELECT COUNT(*) FROM public.vpn_devices
    WHERE user_id = NEW.user_id AND is_active = true
  ) >= v_limit THEN
    RAISE EXCEPTION 'Device limit reached: maximum % devices per account', v_limit;
  END IF;
  RETURN NEW;
END;
$$;
