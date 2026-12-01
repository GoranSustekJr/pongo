from library import collab


def _t(stid, hidden=False, **extra):
    return {"stid": stid, "title": f"Song {stid}", "artists": "[]", "image": None, "album": None,
            "hidden": hidden, **extra}


def _playlist(*stids, title="Road trip", **extra):
    return {"title": title, "tracks": [_t(s) if isinstance(s, str) else s for s in stids], **extra}


def _ids(data):
    return [t["stid"] for t in data["tracks"]]


def test_when_nobody_else_changed_it_the_members_version_wins_with_its_order():
    current = _playlist("1", "2", "3")
    base = collab.version(current)
    merged = collab.merge(base, current, _playlist("3", "1", "4"), "ANA")
    assert _ids(merged) == ["3", "1", "4"]
    assert next(t for t in merged["tracks"] if t["stid"] == "4")["added_by"] == "ANA"


def test_songs_others_added_meanwhile_stay():
    base_data = _playlist("1", "2", "3")
    base = collab.version(base_data)
    current = _playlist("1", "2", "3", _t("9", added_by="IVO"))
    # Ana removed 2 and added 4 after 1, starting from the old version
    merged = collab.merge(base, current, _playlist("1", "4", "3"), "ANA")
    assert _ids(merged) == ["1", "4", "3", "9"]
    by = {t["stid"]: t.get("added_by") for t in merged["tracks"]}
    assert by["9"] == "IVO" and by["4"] == "ANA" and by["1"] is None


def test_a_song_others_removed_meanwhile_stays_removed():
    base = collab.version(_playlist("1", "2", "3"))
    current = _playlist("1", "3")
    merged = collab.merge(base, current, _playlist("1", "2", "3", "5"), "ANA")
    assert _ids(merged) == ["1", "3", "5"]


def test_hiding_title_and_cover_follow_whoever_changed_them():
    base_data = _playlist("1", "2", cover="old")
    base = collab.version(base_data)
    current = _playlist("1", "2", "7", title="Renamed by Ivo", cover="old")
    incoming = _playlist(_t("1", hidden=True), "2", cover="new")
    merged = collab.merge(base, current, incoming, "ANA")
    assert merged["title"] == "Renamed by Ivo"
    assert merged["cover"] == "new"
    assert [t["hidden"] for t in merged["tracks"]] == [True, False, False]


def test_a_device_without_the_cover_keeps_the_shared_one():
    current = _playlist("1", cover="big")
    merged = collab.merge(collab.version(current), current, _playlist("1"), "ANA")
    assert merged["cover"] == "big"


def test_without_a_known_base_the_members_version_wins():
    current = _playlist("1", "2")
    assert _ids(collab.merge(None, current, _playlist("2"), "ANA")) == ["2"]


def test_tracks_are_cleaned_and_kept_once():
    data = {"tracks": [_t("1", x=5), _t("1"), {"stid": ""}, "junk", {"stid": 42, "hidden": 1}]}
    cleaned = collab.tracks(data)
    assert [t["stid"] for t in cleaned] == ["1", "42"]
    assert "x" not in cleaned[0] and cleaned[1]["hidden"] is True


def test_an_unchanged_edit_is_recognized():
    current = {**_playlist("1", "2"), "collab": {"rev": 3, "members": []}}
    shared = collab.content(current)
    merged = collab.merge(collab.version(current), shared, _playlist("1", "2"), "ANA")
    assert merged == collab.content(current)


def test_starting_keeps_only_the_playlist():
    data = collab.starting({"title": "A", "tracks": [_t("1")], "cover": None, "evil": 1})
    assert data == {"title": "A", "tracks": [_t("1")], "cover": None}


def test_devices_are_told_their_library_changed_except_the_one_that_changed_it():
    import asyncio

    from library import devices

    async def run():
        hub = devices.Hub()
        got = {}

        def sender(name):
            async def send(message):
                got.setdefault(name, []).append(message["type"])
            return send

        await hub.connect("ana", "a1", "Phone", sender("a1"))
        await hub.connect("ana", "a2", "Mac", sender("a2"))
        await hub.connect("ivo", "i1", "Phone", sender("i1"))
        got.clear()
        await hub.nudge({"ana"}, except_device="a1")
        await hub.nudge({"ivo"})
        return got

    assert asyncio.run(run()) == {"a2": ["library"], "i1": ["library"]}
