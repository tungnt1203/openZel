-- Thông báo lượt thích và bình luận. Thứ tự hai lệnh làm lượt thích cũ được coi là đã xem.
ALTER TABLE post_likes ADD COLUMN created_at timestamptz NOT NULL DEFAULT clock_timestamp();
ALTER TABLE users ADD COLUMN posts_seen_at timestamptz NOT NULL DEFAULT clock_timestamp();
