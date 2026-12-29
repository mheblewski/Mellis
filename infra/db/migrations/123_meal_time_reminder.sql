-- meal-time.v1 (owner 2026-11-25, docs/product/meal-countdown-review.md): with "Za 15 min" on the Bolus tab the caregiver
-- may ask for a push when the meal is due ("Pora na posiłek"), stored as {"kind": "MEAL_TIME"} in remote_commands.reminders.
-- The validator also takes the second dose "Gdy przestanie spadać" (rest-later.v1, {"kind": "SECOND_DOSE", "trigger":
-- "GLUCOSE_STOPPED_FALLING"}), which the app has sent since 2026-11-10 but 073 never accepted. Replaces the function in
-- place (the CHECK of 073 calls it); at most one of each kind. Nothing here changes the loop or a dose.
CREATE OR REPLACE FUNCTION glucomind_valid_bolus_reminders(value jsonb) RETURNS boolean AS $$
DECLARE
  item jsonb;
  wbt integer := 0;
  second_dose integer := 0;
  meal_time integer := 0;
  minutes numeric;
BEGIN
  IF value IS NULL THEN
    RETURN true;
  END IF;
  IF jsonb_typeof(value) <> 'array' OR jsonb_array_length(value) NOT BETWEEN 1 AND 3 THEN
    RETURN false;
  END IF;
  FOR item IN SELECT * FROM jsonb_array_elements(value) LOOP
    IF jsonb_typeof(item) <> 'object' THEN
      RETURN false;
    END IF;
    IF item = '{"kind": "WBT"}'::jsonb THEN
      wbt := wbt + 1;
    ELSIF item = '{"kind": "MEAL_TIME"}'::jsonb THEN
      meal_time := meal_time + 1;
    ELSIF item = '{"kind": "SECOND_DOSE", "trigger": "GLUCOSE_RISING"}'::jsonb
      OR item = '{"kind": "SECOND_DOSE", "trigger": "GLUCOSE_STOPPED_FALLING"}'::jsonb THEN
      second_dose := second_dose + 1;
    ELSIF item->>'kind' = 'SECOND_DOSE' AND item->>'trigger' = 'AFTER_MINUTES' AND jsonb_typeof(item->'minutes') = 'number'
      AND (item - 'kind' - 'trigger' - 'minutes') = '{}'::jsonb THEN
      minutes := (item->>'minutes')::numeric;
      IF minutes <> trunc(minutes) OR minutes NOT BETWEEN 5 AND 240 THEN
        RETURN false;
      END IF;
      second_dose := second_dose + 1;
    ELSE
      RETURN false;
    END IF;
  END LOOP;
  RETURN wbt <= 1 AND second_dose <= 1 AND meal_time <= 1;
END
$$ LANGUAGE plpgsql IMMUTABLE;

-- The worker looks for due meal-time pushes among the recent commands that asked for one.
CREATE INDEX IF NOT EXISTS remote_commands_meal_time_idx ON remote_commands (authorized_at)
  WHERE reminders @> '[{"kind": "MEAL_TIME"}]'::jsonb;
