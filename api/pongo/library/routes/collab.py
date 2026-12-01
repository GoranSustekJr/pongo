"""Shared playlists: a member shares one of their online playlists with friends, who
can then change it as much as they can; see library.collab."""
import json

from fastapi import APIRouter, Depends, HTTPException, Request

from library import collab, db, devices
from library.auth.tokens import Session, current_session
from library.routes import social
from library.routes.sync import MAX_ITEM_BYTES, MAX_KEY_LENGTH

router = APIRouter(prefix="/collab")


async def _friends(uid: str, codes) -> list[str]:
    """The uids of the people with friend [codes], each of whom must follow the user or
    be followed by them. Raises 404 or 403 otherwise."""
    if not isinstance(codes, list) or len(codes) > collab.MAX_MEMBERS:
        raise HTTPException(status_code=422, detail="bad_codes")
    uids = []
    for code in codes:
        other, _, _ = await social._person(str(code))
        if other == uid:
            continue
        if not await social._related(uid, other):
            raise HTTPException(status_code=403, detail="not_friends")
        if other not in uids:
            uids.append(other)
    return uids


def _key(data: dict) -> str:
    key = data.get("key")
    if not isinstance(key, str) or not 0 < len(key) <= MAX_KEY_LENGTH:
        raise HTTPException(status_code=422, detail="no_key")
    return key


@router.post("/share")
async def share(request: Request, session: Session = Depends(current_session)):
    """Shares the user's online playlist `key`, whose synced `data` the app sends, with
    the friends with `codes`, or adds them to it if it's shared already. Everyone in it
    can change it. Returns the playlist as it's now shared."""
    body = await social._body(request)
    key = _key(body)
    others = await _friends(session.uid, body.get("codes") or [])
    data = body.get("data")
    if not isinstance(data, dict) or len(json.dumps(data)) > MAX_ITEM_BYTES:
        raise HTTPException(status_code=422, detail="bad_data")
    await social._code(session.uid)
    for uid in others:
        await social._code(uid)

    async with db.pool.connection() as conn:
        members = await collab.member_uids(conn, [key])
        await collab.lock(conn, members | set(others) | {session.uid})
        members = await collab.member_uids(conn, [key])
        if members and session.uid not in members:
            raise HTTPException(status_code=404, detail="not_shared")
        if len(members | set(others) | {session.uid}) > collab.MAX_MEMBERS:
            raise HTTPException(status_code=422, detail="too_many")
        if not members:
            # Someone else's playlist with this key would be overwritten
            cursor = await conn.execute(
                "SELECT 1 FROM sync_item WHERE kind = 'online_playlist' AND key = %s AND uid = ANY(%s) LIMIT 1",
                (key, others),
            )
            if await cursor.fetchone() is not None:
                raise HTTPException(status_code=409, detail="key_taken")
            await conn.execute(
                "INSERT INTO collab_playlist (key, data, created_by) VALUES (%s, '{}'::jsonb, %s)",
                (key, session.uid),
            )
            await collab.add_members(conn, key, [session.uid, *others])
            written = await collab.publish(conn, key, collab.starting(data), 1)
        else:
            await collab.add_members(conn, key, others)
            rev, current = await collab._current(conn, key)
            written = await collab.publish(conn, key, current, rev + 1)
        cursor = await conn.execute("SELECT data FROM collab_playlist WHERE key = %s", (key,))
        shared = (await cursor.fetchone())[0]
    await devices.hub.nudge(written)
    return {"data": shared}


@router.post("/leave")
async def leave(request: Request, session: Session = Depends(current_session)):
    """Takes the user out of shared playlist `key`, or with `code`, that member: everyone
    in it may. The playlist leaves the library of whoever is taken out."""
    body = await social._body(request)
    key = _key(body)
    uid = session.uid
    if body.get("code"):
        uid, _, _ = await social._person(str(body["code"]))
    async with db.pool.connection() as conn:
        members = await collab.member_uids(conn, [key])
        if session.uid not in members:
            raise HTTPException(status_code=404, detail="not_shared")
        await collab.lock(conn, members)
        written = await collab.leave(conn, key, uid)
    await devices.hub.nudge(written)
    return {"ok": True}
