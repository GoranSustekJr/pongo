"""Shared playlists: online playlists that friends edit together.

Every member keeps the playlist in their own synced library, under the same key, so
it shows, plays, downloads and edits like any of their playlists. When a member's
device sends a change, the server merges it into the playlist as it is now, against
the version the device last had (`collab.rev` in the data), so songs others added in
the meantime stay; then it writes the result to the libraries of all members, whose
devices get it on their next sync.
"""
import hashlib
import json
from datetime import datetime, timedelta, timezone

MAX_MEMBERS = 20
# Versions kept to merge against; a device that's further behind loses its removals
KEEP_VERSIONS = 200
TRACK_FIELDS = ("stid", "title", "artists", "image", "album")
MISSING = object()


# MARK: - Merging


def _cover_hash(cover) -> str | None:
    return None if cover is None else hashlib.md5(str(cover).encode()).hexdigest()


def tracks(data: dict | None) -> list[dict]:
    """The playlist's tracks, each once, with only the fields a playlist keeps."""
    seen = set()
    result = []
    for track in (data or {}).get("tracks") or []:
        if not isinstance(track, dict):
            continue
        stid = track.get("stid")
        stid = str(stid) if isinstance(stid, (str, int)) and not isinstance(stid, bool) else ""
        if not stid or stid in seen:
            continue
        seen.add(stid)
        clean = {field: track.get(field) for field in TRACK_FIELDS}
        clean["stid"] = stid
        clean["hidden"] = track.get("hidden") is True or track.get("hidden") == 1
        if isinstance(track.get("added_by"), str) and track["added_by"]:
            clean["added_by"] = track["added_by"]
        result.append(clean)
    return result


def version(data: dict) -> dict:
    """What a merge needs of a version: its title, cover and the order and hiding of its tracks."""
    return {
        "title": data.get("title"),
        "cover": _cover_hash(data.get("cover")) if "cover" in data else None,
        "tracks": [[t["stid"], t["hidden"]] for t in tracks(data)],
    }


def merge(base: dict | None, current: dict, incoming: dict, editor: str) -> dict:
    """[incoming], a member's version, merged into [current], the playlist as it is,
    given [base], the version() the member started from. The member's additions,
    removals, hiding, title and cover win; others' changes since [base] stay.
    Songs that are new get [editor] as who added them."""
    if base is None:
        base = version(current)
    base_tracks = dict((stid, hidden) for stid, hidden in base["tracks"])
    current_tracks = tracks(current)
    current_by = {t["stid"]: t for t in current_tracks}
    new = tracks(incoming)
    new_by = {t["stid"]: t for t in new}

    if [[t["stid"], t["hidden"]] for t in current_tracks] == base["tracks"]:
        # Nobody else changed the songs: the member's order is kept
        merged = new
    else:
        removed = set(base_tracks) - set(new_by)
        merged = [dict(t) for t in current_tracks if t["stid"] not in removed]
        present = {t["stid"] for t in merged}
        for index, track in enumerate(new):
            if track["stid"] in base_tracks or track["stid"] in present:
                continue
            # After the song it followed for the member, or first
            position = 0
            for before in reversed(new[:index]):
                at = next((i for i, t in enumerate(merged) if t["stid"] == before["stid"]), None)
                if at is not None:
                    position = at + 1
                    break
            merged.insert(position, track)
            present.add(track["stid"])
        for track in merged:
            stid = track["stid"]
            if stid in base_tracks and stid in new_by and new_by[stid]["hidden"] != base_tracks[stid]:
                track["hidden"] = new_by[stid]["hidden"]

    result_tracks = []
    for track in merged:
        track = dict(track)
        known = current_by.get(track["stid"])
        if known is not None:
            for field in TRACK_FIELDS:
                track[field] = track.get(field) if track.get(field) is not None else known.get(field)
            added_by = known.get("added_by")
        else:
            added_by = editor
        track.pop("added_by", None)
        if added_by:
            track["added_by"] = added_by
        result_tracks.append(track)

    title = incoming.get("title") if incoming.get("title") != base["title"] else current.get("title")
    if not isinstance(title, str) or not title.strip():
        title = current.get("title") or incoming.get("title") or ""
    result = {"title": title, "tracks": result_tracks}
    cover = current.get("cover", MISSING)
    if "cover" in incoming and _cover_hash(incoming["cover"]) != base["cover"]:
        cover = incoming["cover"]
    if cover is not MISSING:
        result["cover"] = cover
    return result


def content(data: dict) -> dict:
    """The data without who's in it and its revision, to tell whether a merge changed anything."""
    return {k: v for k, v in data.items() if k != "collab"}


def starting(data: dict) -> dict:
    """A playlist's data as it becomes shared: its songs, title and cover."""
    result = {"title": data.get("title") if isinstance(data.get("title"), str) else "", "tracks": tracks(data)}
    if "cover" in data:
        result["cover"] = data["cover"]
    return result


# MARK: - Storing


async def lock(conn, uids) -> None:
    """Waits for the syncs of [uids] to finish and keeps others out until the
    transaction ends, so their libraries change in order. Always in the same order,
    so two shared playlists' changes can't wait on each other forever."""
    for uid in sorted(set(uids)):
        await conn.execute("SELECT pg_advisory_xact_lock(hashtext(%s))", (uid,))


async def shared_keys(conn, uid: str, keys: list[str]) -> set[str]:
    """Those of [keys] that are shared playlists [uid] is in."""
    if not keys:
        return set()
    cursor = await conn.execute(
        "SELECT key FROM collab_member WHERE uid = %s AND key = ANY(%s)", (uid, keys)
    )
    return {row[0] for row in await cursor.fetchall()}


async def member_uids(conn, keys) -> set[str]:
    if not keys:
        return set()
    cursor = await conn.execute("SELECT uid FROM collab_member WHERE key = ANY(%s)", (list(keys),))
    return {row[0] for row in await cursor.fetchall()}


async def _members(conn, key: str) -> list[tuple[str, dict]]:
    """Each member's uid and how others see them, in the order they joined."""
    cursor = await conn.execute(
        """
        SELECT u.uid, u.name, u.picture, u.friend_code FROM collab_member m JOIN users u USING (uid)
        WHERE m.key = %s ORDER BY m.joined, u.uid
        """,
        (key,),
    )
    return [
        (uid, {"code": code or "", "name": name or "", "picture": picture})
        for uid, name, picture, code in await cursor.fetchall()
    ]


async def _write(conn, uid: str, key: str, data: dict | None, floor: datetime | None = None) -> None:
    """Stores [data] as [uid]'s playlist [key], newer than what their devices have."""
    changed_at = max(datetime.now(timezone.utc), floor or datetime.min.replace(tzinfo=timezone.utc))
    await conn.execute(
        """
        INSERT INTO sync_item (uid, kind, key, data, changed_at)
        VALUES (%s, 'online_playlist', %s, %s::jsonb, %s)
        ON CONFLICT (uid, kind, key) DO UPDATE
        SET data = EXCLUDED.data, seq = nextval('sync_seq'),
            changed_at = GREATEST(EXCLUDED.changed_at, sync_item.changed_at + interval '1 millisecond')
        """,
        (uid, key, None if data is None else json.dumps(data), changed_at),
    )


async def publish(conn, key: str, data: dict, rev: int, only: set[str] | None = None,
                  floor: datetime | None = None) -> set[str]:
    """Stores revision [rev] of shared playlist [key] and writes it to the libraries of
    its members, or of those in [only]. Returns whose libraries changed."""
    members = await _members(conn, key)
    shared = {**content(data), "collab": {"rev": rev, "members": [person for _, person in members]}}
    await conn.execute(
        """
        INSERT INTO collab_playlist (key, rev, data) VALUES (%s, %s, %s::jsonb)
        ON CONFLICT (key) DO UPDATE SET rev = EXCLUDED.rev, data = EXCLUDED.data
        """,
        (key, rev, json.dumps(shared)),
    )
    await conn.execute(
        "INSERT INTO collab_version (key, rev, data) VALUES (%s, %s, %s::jsonb) ON CONFLICT DO NOTHING",
        (key, rev, json.dumps(version(shared))),
    )
    await conn.execute("DELETE FROM collab_version WHERE key = %s AND rev <= %s", (key, rev - KEEP_VERSIONS))
    written = set()
    for uid, _ in members:
        if only is None or uid in only:
            await _write(conn, uid, key, shared, floor)
            written.add(uid)
    return written


async def _current(conn, key: str) -> tuple[int, dict] | None:
    cursor = await conn.execute("SELECT rev, data FROM collab_playlist WHERE key = %s FOR UPDATE", (key,))
    return await cursor.fetchone()


async def receive(conn, uid: str, editor: str, key: str, data: dict | None, changed_at: datetime) -> set[str]:
    """Merges a member's change to shared playlist [key] from a sync, or with [data]
    `None`, takes them out of it. Returns whose libraries changed."""
    if data is None:
        return await leave(conn, key, uid)
    stored = await _current(conn, key)
    if stored is None:
        return set()
    rev, current = stored
    base = None
    base_rev = (data.get("collab") or {}).get("rev") if isinstance(data.get("collab"), dict) else None
    if isinstance(base_rev, int) and not isinstance(base_rev, bool):
        cursor = await conn.execute("SELECT data FROM collab_version WHERE key = %s AND rev = %s", (key, base_rev))
        row = await cursor.fetchone()
        base = row[0] if row else None
    merged = merge(base, current, data, editor)
    floor = changed_at + timedelta(milliseconds=1)
    if merged == content(current):
        # Nothing new: the member's devices just get the playlist as it is
        return await publish(conn, key, current, rev, only={uid}, floor=floor)
    return await publish(conn, key, merged, rev + 1, floor=floor)


async def leave(conn, key: str, uid: str) -> set[str]:
    """Takes [uid] out of shared playlist [key], and it out of their library."""
    cursor = await conn.execute("DELETE FROM collab_member WHERE key = %s AND uid = %s RETURNING uid", (key, uid))
    if await cursor.fetchone() is None:
        return set()
    await _write(conn, uid, key, None)
    stored = await _current(conn, key)
    if stored is None:
        return {uid}
    if not await member_uids(conn, [key]):
        await conn.execute("DELETE FROM collab_playlist WHERE key = %s", (key,))
        return {uid}
    rev, data = stored
    return {uid} | await publish(conn, key, data, rev + 1)


async def add_members(conn, key: str, uids: list[str]) -> None:
    for uid in uids:
        await conn.execute(
            "INSERT INTO collab_member (key, uid) VALUES (%s, %s) ON CONFLICT DO NOTHING", (key, uid)
        )


async def member_count(conn, key: str) -> int:
    cursor = await conn.execute("SELECT count(*) FROM collab_member WHERE key = %s", (key,))
    return (await cursor.fetchone())[0]
