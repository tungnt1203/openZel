DROP INDEX one_active_device;
ALTER TABLE devices ADD COLUMN name text NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN created_at timestamptz NOT NULL DEFAULT now();
CREATE UNIQUE INDEX active_device_key ON devices (user_id, signature_public_key) WHERE revoked_at IS NULL;
-- Tin cũ không biết thiết bị gửi.
ALTER TABLE messages ADD COLUMN sender_device_id uuid REFERENCES devices (id);
