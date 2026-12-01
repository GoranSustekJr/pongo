-- Shared playlists: online playlists friends edit together. Each member keeps the
-- playlist in their own library (sync_item, kind online_playlist, same key); the
-- server merges their changes here and writes the result to every member's library.

CREATE TABLE IF NOT EXISTS collab_playlist (
    key         text PRIMARY KEY,
    rev         bigint NOT NULL DEFAULT 1,
    data        jsonb NOT NULL,
    created_by  text REFERENCES users(uid) ON DELETE SET NULL,
    created     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS collab_member (
    key     text NOT NULL REFERENCES collab_playlist(key) ON DELETE CASCADE,
    uid     text NOT NULL REFERENCES users(uid) ON DELETE CASCADE,
    joined  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (key, uid)
);
CREATE INDEX IF NOT EXISTS collab_member_uid_idx ON collab_member (uid);

-- Earlier versions, without covers, that edits made on a device are merged against
CREATE TABLE IF NOT EXISTS collab_version (
    key   text NOT NULL REFERENCES collab_playlist(key) ON DELETE CASCADE,
    rev   bigint NOT NULL,
    data  jsonb NOT NULL,
    PRIMARY KEY (key, rev)
);
