CREATE TABLE files (
    id              uuid PRIMARY KEY,
    conversation_id uuid NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
    uploader_id     uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    size            bigint NOT NULL CHECK (size > 0),
    created_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX files_uploader ON files (uploader_id);
