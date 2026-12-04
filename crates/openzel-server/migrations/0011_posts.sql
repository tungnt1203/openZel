-- Nhật ký và khoảnh khắc KHÔNG mã hoá đầu cuối: server đọc được chữ và ảnh.
CREATE TABLE posts (
    id         uuid PRIMARY KEY,
    -- Thứ tự đăng, dùng để phân trang.
    seq        bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
    author_id  uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    body       text NOT NULL,
    -- NULL là bài Nhật ký; khoảnh khắc thì có hạn.
    expires_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX posts_author ON posts (author_id, seq);

CREATE TABLE post_images (
    post_id  uuid NOT NULL REFERENCES posts (id) ON DELETE CASCADE,
    position int NOT NULL,
    data     bytea NOT NULL,
    PRIMARY KEY (post_id, position)
);

CREATE TABLE post_likes (
    post_id uuid NOT NULL REFERENCES posts (id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    PRIMARY KEY (post_id, user_id)
);

CREATE TABLE post_comments (
    id         uuid PRIMARY KEY,
    post_id    uuid NOT NULL REFERENCES posts (id) ON DELETE CASCADE,
    author_id  uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    body       text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX post_comments_post ON post_comments (post_id, created_at);
