CREATE TABLE friendships (
    user_low     uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    user_high    uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    requested_by uuid NOT NULL,
    status       text NOT NULL CHECK (status IN ('pending', 'accepted')),
    PRIMARY KEY (user_low, user_high),
    CHECK (user_low < user_high),
    CHECK (requested_by IN (user_low, user_high))
);
CREATE INDEX friendships_user_high ON friendships (user_high);

CREATE TABLE blocks (
    blocker_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    blocked_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (blocker_id, blocked_id),
    CHECK (blocker_id <> blocked_id)
);
