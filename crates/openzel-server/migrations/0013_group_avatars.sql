-- Ảnh đại diện nhóm. Như tên nhóm, không mã hoá đầu cuối.
ALTER TABLE conversations ADD COLUMN avatar_version uuid;
CREATE TABLE group_avatars (
    conversation_id uuid PRIMARY KEY REFERENCES conversations (id) ON DELETE CASCADE,
    data bytea NOT NULL
);
