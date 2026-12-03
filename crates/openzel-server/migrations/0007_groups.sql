-- Nhóm là hội thoại không có cặp người dùng; thành viên nằm ở `group_members`.
ALTER TABLE conversations ALTER COLUMN user_low DROP NOT NULL;
ALTER TABLE conversations ALTER COLUMN user_high DROP NOT NULL;
ALTER TABLE conversations ADD COLUMN name text;
-- Còn lá của người đã bị xoá trong nhóm MLS: chưa nhận tin mới.
ALTER TABLE conversations ADD COLUMN stale boolean NOT NULL DEFAULT false;
ALTER TABLE conversations ADD CONSTRAINT conversations_kind
    CHECK ((user_low IS NULL) = (name IS NOT NULL) AND (user_low IS NULL) = (user_high IS NULL));

CREATE TABLE group_members (
    conversation_id uuid NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
    user_id         uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    admin           boolean NOT NULL DEFAULT false,
    -- Người vào sau không đọc được tin từ mốc này trở về trước.
    joined_seq      bigint NOT NULL,
    joined_at       timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (conversation_id, user_id)
);
CREATE INDEX group_members_user ON group_members (user_id);
