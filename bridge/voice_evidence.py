# -*- coding: utf-8 -*-
"""只读取已有消息接口，确认本账号在目标会话新产生的语音。"""
import time


def message_key(row):
    local = row.get('local_id')
    return (str(row.get('shard') or ''), str(local)) if local is not None else None


def snapshot(db, username):
    try:
        return {message_key(row) for row in (db.get_messages(username, limit=30) or [])
                if message_key(row) is not None}
    except Exception:
        return None


def confirm(db, username, me, baseline, since, *, delays=(0, .3, 1, 2), sleep=time.sleep):
    if baseline is None or not me:
        return False
    for delay in delays:
        if delay:
            sleep(delay)
        try:
            rows = db.get_messages(username, limit=30) or []
        except Exception:
            continue
        for row in rows:
            key = message_key(row)
            if key is None or key in baseline or row.get('sender_username') != me:
                continue
            if str(row.get('type') or '') not in ('语音', '声音'):
                continue
            try:
                stamp = float(row.get('create_time') or 0)
                if since - 1 <= stamp <= time.time() + 2:
                    return True
            except (TypeError, ValueError):
                continue
    return False
