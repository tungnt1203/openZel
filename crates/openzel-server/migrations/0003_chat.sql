CREATE TABLE devices (
    id                   uuid PRIMARY KEY,
    user_id              uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    signature_public_key bytea NOT NULL,
    revoked_at           timestamptz
);
CREATE UNIQUE INDEX one_active_device ON devices (user_id) WHERE revoked_at IS NULL;

ALTER TABLE sessions ADD COLUMN device_id uuid REFERENCES devices (id) ON DELETE CASCADE;

CREATE TABLE key_packages (
    id          bigserial PRIMARY KEY,
    device_id   uuid NOT NULL REFERENCES devices (id) ON DELETE CASCADE,
    data        bytea NOT NULL,
    last_resort boolean NOT NULL DEFAULT false,
    claimed_at  timestamptz
);
CREATE INDEX key_packages_device ON key_packages (device_id) WHERE claimed_at IS NULL;

CREATE TABLE conversations (
    id                    uuid PRIMARY KEY,
    user_low              uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    user_high             uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    last_seq              bigint NOT NULL DEFAULT 0,
    epoch                 bigint NOT NULL,
    group_info            bytea NOT NULL,
    low_accepted          boolean NOT NULL,
    high_accepted         boolean NOT NULL,
    low_unaccepted_count  integer NOT NULL DEFAULT 0,
    high_unaccepted_count integer NOT NULL DEFAULT 0,
    UNIQUE (user_low, user_high),
    CHECK (user_low < user_high)
);
CREATE INDEX conversations_user_high ON conversations (user_high);

CREATE TABLE messages (
    conversation_id uuid NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
    seq             bigint NOT NULL,
    sender_id       uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    client_msg_id   uuid NOT NULL,
    kind            text NOT NULL CHECK (kind IN ('welcome', 'commit', 'application')),
    epoch           bigint NOT NULL,
    ciphertext      bytea NOT NULL,
    created_at      timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (conversation_id, seq),
    UNIQUE (sender_id, client_msg_id)
);
