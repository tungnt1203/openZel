-- `admin` là trưởng nhóm; `deputy` là phó nhóm.
ALTER TABLE group_members ADD COLUMN deputy boolean NOT NULL DEFAULT false;
-- Chỉ trưởng và phó nhóm được gửi tin.
ALTER TABLE conversations ADD COLUMN admins_only boolean NOT NULL DEFAULT false;
-- NULL là link vào nhóm đang tắt.
ALTER TABLE conversations ADD COLUMN link_code uuid UNIQUE;
ALTER TABLE conversations ADD COLUMN approval boolean NOT NULL DEFAULT true;

CREATE TABLE join_requests (
    conversation_id uuid NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
    user_id         uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    created_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (conversation_id, user_id)
);
