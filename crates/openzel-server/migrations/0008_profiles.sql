-- Hồ sơ không mã hoá đầu cuối: server đọc được.
ALTER TABLE users ADD COLUMN bio text NOT NULL DEFAULT '';
ALTER TABLE users ADD COLUMN gender text CHECK (gender IN ('male', 'female', 'other'));
ALTER TABLE users ADD COLUMN birthday date;
-- Đổi mỗi lần đổi ảnh, để app biết lúc nào cần tải lại.
ALTER TABLE users ADD COLUMN avatar_version uuid;
CREATE TABLE avatars (
    user_id uuid PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    data    bytea NOT NULL
);
