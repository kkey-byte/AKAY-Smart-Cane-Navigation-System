BEGIN;

ALTER TABLE akay_audit_events
  ALTER COLUMN record_id DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS actor_role text,
  ADD COLUMN IF NOT EXISTS navigator_id uuid,
  ADD COLUMN IF NOT EXISTS recipient_id uuid,
  ADD COLUMN IF NOT EXISTS share_with_caregivers boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS module text,
  ADD COLUMN IF NOT EXISTS description text,
  ADD COLUMN IF NOT EXISTS status text,
  ADD COLUMN IF NOT EXISTS event_key text;

CREATE UNIQUE INDEX IF NOT EXISTS akay_audit_event_key ON akay_audit_events(event_key);
CREATE INDEX IF NOT EXISTS akay_audit_actor_feed ON akay_audit_events(actor_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS akay_audit_navigator_feed ON akay_audit_events(navigator_id, created_at DESC, id DESC);

CREATE OR REPLACE FUNCTION akay_audit_module(event_action text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN event_action ~ '^(pairing_|consent_)' THEN 'connections'
    WHEN event_action ~ '^alert_' THEN 'safety'
    WHEN event_action ~ '^(device_|ownership_|assignment_|transfer_|physical_device_)' THEN 'devices'
    ELSE 'account'
  END;
$$;

CREATE OR REPLACE FUNCTION akay_audit_legacy_status(event_action text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE event_action
    WHEN 'pairing_requested' THEN 'pending'
    WHEN 'consent_accepted' THEN 'accepted'
    WHEN 'consent_rejected' THEN 'declined'
    WHEN 'consent_revoked' THEN 'revoked'
    WHEN 'pairing_code_accepted' THEN 'accepted'
    WHEN 'transfer_requested' THEN 'pending'
    WHEN 'transfer_accepted' THEN 'accepted'
    WHEN 'alert_acknowledge' THEN 'acknowledged'
    WHEN 'alert_resolve' THEN 'resolved'
    WHEN 'alert_false_alarm' THEN 'false_alarm'
    ELSE 'completed' END;
$$;

DROP TRIGGER IF EXISTS akay_audit_append_only ON akay_audit_events;
UPDATE akay_audit_events e
SET actor_role = COALESCE((SELECT u.role FROM __USERS_TABLE__ u WHERE u.user_id=e.actor_id), 'system'),
    module = akay_audit_module(e.action),
    description = initcap(replace(e.action, '_', ' ')),
    status = akay_audit_legacy_status(e.action),
    navigator_id = CASE akay_audit_module(e.action)
      WHEN 'connections' THEN (SELECT c.navigator_id FROM akay_connections c WHERE c.id=e.record_id)
      WHEN 'safety' THEN (SELECT a.navigator_id FROM akay_alerts a WHERE a.id=e.record_id)
    END
WHERE e.module IS NULL;

CREATE OR REPLACE FUNCTION akay_audit_fill_metadata()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.actor_role IS NULL THEN
    SELECT role INTO NEW.actor_role FROM __USERS_TABLE__ WHERE user_id=NEW.actor_id;
    NEW.actor_role := COALESCE(NEW.actor_role, 'system');
  END IF;
  NEW.module := COALESCE(NEW.module, akay_audit_module(NEW.action));
  NEW.description := COALESCE(NEW.description, initcap(replace(NEW.action, '_', ' ')));
  NEW.status := COALESCE(NEW.status, akay_audit_legacy_status(NEW.action));
  IF NEW.navigator_id IS NULL AND NEW.module='connections' THEN
    SELECT navigator_id INTO NEW.navigator_id FROM akay_connections WHERE id=NEW.record_id;
  ELSIF NEW.navigator_id IS NULL AND NEW.module='safety' THEN
    SELECT navigator_id INTO NEW.navigator_id FROM akay_alerts WHERE id=NEW.record_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS akay_audit_metadata ON akay_audit_events;
CREATE TRIGGER akay_audit_metadata BEFORE INSERT ON akay_audit_events
  FOR EACH ROW EXECUTE FUNCTION akay_audit_fill_metadata();

CREATE OR REPLACE FUNCTION akay_reject_audit_changes()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'Activity records are append-only' USING ERRCODE='42501';
END;
$$;

CREATE TRIGGER akay_audit_append_only BEFORE UPDATE OR DELETE OR TRUNCATE ON akay_audit_events
  FOR EACH STATEMENT EXECUTE FUNCTION akay_reject_audit_changes();

CREATE OR REPLACE FUNCTION akay_audit_registered_account()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.role IN ('caregiver', 'visually_impaired') AND NEW.firebase_uid IS NOT NULL THEN
    INSERT INTO akay_audit_events(actor_id, actor_role, action, record_id, module, description, status)
    VALUES (NEW.user_id, NEW.role, 'account_registered', NEW.user_id, 'account', 'Created an AKAY account.', 'completed');
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS akay_audit_account_registration ON __USERS_TABLE__;
CREATE TRIGGER akay_audit_account_registration AFTER INSERT ON __USERS_TABLE__
  FOR EACH ROW EXECUTE FUNCTION akay_audit_registered_account();

CREATE OR REPLACE FUNCTION akay_audit_navigation_status()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  event_status text := lower(NEW.status);
BEGIN
  IF NEW.user_id IS NULL OR NEW.status IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND NEW.status IS NOT DISTINCT FROM OLD.status THEN RETURN NEW; END IF;
  INSERT INTO akay_audit_events(actor_id, navigator_id, share_with_caregivers, action, record_id, module, description, status)
  VALUES (NEW.user_id, NEW.user_id, true, 'navigation_status_changed', NEW.sessionid, 'navigation',
    'Navigation session status changed to ' || event_status || '.', event_status);
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS akay_audit_navigation ON navigationsessions;
CREATE TRIGGER akay_audit_navigation AFTER INSERT OR UPDATE OF status ON navigationsessions
  FOR EACH ROW EXECUTE FUNCTION akay_audit_navigation_status();

CREATE OR REPLACE FUNCTION akay_audit_cane_alert()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.navigator_id IS NOT NULL AND NEW.kind IN ('sos','motion') THEN
    INSERT INTO akay_audit_events(actor_role, navigator_id, share_with_caregivers, action,
      record_id, module, description, status)
    VALUES ('system', NEW.navigator_id, true, 'cane_alert_created', NEW.id, 'safety',
      CASE NEW.kind WHEN 'sos' THEN 'The smart cane sent an SOS alert.'
        ELSE 'The smart cane reported a possible fall or impact.' END, 'open');
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS akay_audit_cane_incident ON akay_alerts;
CREATE TRIGGER akay_audit_cane_incident AFTER INSERT ON akay_alerts
  FOR EACH ROW EXECUTE FUNCTION akay_audit_cane_alert();

REVOKE ALL ON akay_audit_events FROM PUBLIC;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='akay_runtime') THEN
    REVOKE UPDATE, DELETE, TRUNCATE ON akay_audit_events FROM akay_runtime;
    GRANT SELECT, INSERT ON akay_audit_events TO akay_runtime;
  END IF;
END $$;

COMMIT;
