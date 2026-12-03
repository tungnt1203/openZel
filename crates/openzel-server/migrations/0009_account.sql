ALTER TABLE users ADD COLUMN cover_version uuid;
CREATE TABLE covers (
    user_id uuid PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    data    bytea NOT NULL
);
-- Lúc ngắt kết nối gần nhất, và có cho bạn bè thấy trạng thái không.
ALTER TABLE users ADD COLUMN last_seen timestamptz;
ALTER TABLE users ADD COLUMN show_online boolean NOT NULL DEFAULT true;
