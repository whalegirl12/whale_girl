"""Structured group mentions independent of mutable display names."""

from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from typing import Iterable, Mapping

AT_DELIM = "\u2005"
ATUSERLIST_RE = re.compile(r"<atuserlist[^>]*>(.*?)</atuserlist>", re.I | re.S)
TAG_RE = re.compile(r"<[^>]+>")
SPLIT_RE = re.compile(r"[,;\s]+")
GROUP_SENDER_RE = re.compile(r"^([A-Za-z][A-Za-z0-9_\-]{2,}):\s*")
# 微信正文里的 @ 显示名以 U+2005 或空白/标点结束；不能贪婪吃到整行，
# 否则「@鲸鲸 你好」会被当成一个叫「鲸鲸 你好」的人，内核永远对不上。
DISPLAY_MENTION_RE = re.compile(
    r"@\s*([^\n@" + AT_DELIM + r"]+?)(?=" + AT_DELIM + r"|$|[\s，,：:！!~～…?？。\-—])"
)
IGNORED_MENTIONS = frozenset({"all", "所有人", "全体成员"})


@dataclass(frozen=True)
class GroupMention:
    sender: str
    body: str
    at_usernames: tuple[str, ...]
    display_mentions: tuple[str, ...]


def _normalize(value: str) -> str:
    text = unicodedata.normalize("NFKC", str(value or ""))
    return " ".join(text.translate(dict.fromkeys(map(ord, "\u200b\u200c\u200d\ufeff"), None)).split()).casefold()


def at_usernames(source: object) -> tuple[str, ...]:
    if source is None:
        return ()
    if isinstance(source, (bytes, bytearray)):
        raw = bytes(source)
        text = ""
        for encoding in ("utf-8", "utf-16-le", "gb18030"):
            try:
                text = raw.decode(encoding)
                break
            except UnicodeDecodeError:
                continue
    else:
        text = str(source)
    match = ATUSERLIST_RE.search(text)
    if not match:
        return ()
    body = re.sub(r"<!\[CDATA\[(.*?)\]\]>", r"\1", match.group(1), flags=re.S)
    body = TAG_RE.sub("", body)
    return tuple(part for part in SPLIT_RE.split(body) if part)


def display_mentions(text: str) -> tuple[str, ...]:
    value = str(text or "")
    values = []
    for match in DISPLAY_MENTION_RE.finditer(value):
        name = match.group(1).strip(" \t\r\n,:;!?")
        if name and _normalize(name) not in IGNORED_MENTIONS:
            values.append(name)
    return tuple(dict.fromkeys(values))


def parse_group_message(content: object, source: object = None) -> GroupMention:
    text = str(content or "")
    sender = ""
    match = GROUP_SENDER_RE.match(text)
    if match and (match.group(1).startswith("wxid_") or "@" in match.group(1)):
        sender = match.group(1)
        text = text[match.end():]
    return GroupMention(
        sender=sender,
        body=text,
        at_usernames=at_usernames(source),
        display_mentions=display_mentions(text),
    )


def mentions_identity(
    message: GroupMention,
    *,
    self_usernames: Iterable[str] = (),
    self_names: Iterable[str] = (),
) -> bool:
    usernames = {str(item) for item in self_usernames if str(item)}
    # 有结构化 atuserlist 时以它为准：改名/重名都不能推翻 wxid 事实。
    if usernames and message.at_usernames:
        return bool(usernames.intersection(message.at_usernames))
    names = {_normalize(item) for item in self_names if _normalize(item)}
    return any(_normalize(item) in names for item in message.display_mentions)


def _clean_name(value: object) -> str:
    text = str(value or "").translate(
        dict.fromkeys(map(ord, "\u200b\u200c\u200d\ufeff"), None)
    )
    return " ".join(text.replace("\u00a0", " ").split())


def resolve_self_names(
    config: object = None,
    *,
    extra_names: Iterable[object] = (),
    exclude: Iterable[object] = (),
) -> tuple[str, ...]:
    """整理「可能是在叫她」的显示名：配置人设名/别名 + 额外昵称。

    内核的 herNames 还会合并自己的 persona；Linux 桥把 config.json 里
    的 persona.name/aliases（人设页改名会同步到 config.json）一并送上，
    让群聊 ``@显示名`` 能直接命中 ``at_me``；账号昵称/群名片目前没有
    可靠的数据库来源，不从 SQLite 猜，也不把 wxid/账号目录名当显示名。
    """
    persona = config.get("persona") if isinstance(config, Mapping) else None
    if not isinstance(persona, Mapping):
        persona = {}
    raw: list[object] = [persona.get("name")]
    aliases = persona.get("aliases")
    if isinstance(aliases, (list, tuple)):
        raw.extend(aliases)
    elif isinstance(aliases, str):
        raw.append(aliases)
    raw.extend(extra_names)
    blocked = {_normalize(item) for item in exclude if _normalize(item)}
    blocked.update(IGNORED_MENTIONS)
    names: list[str] = []
    seen = set()
    for item in raw:
        name = _clean_name(item)
        key = _normalize(name)
        if not key or key in seen or key in blocked or key.startswith("wxid_"):
            continue
        if "@" in name or "\n" in name:
            continue
        seen.add(key)
        names.append(name)
    return tuple(names)


def derive_mention_fields(
    text: object,
    *,
    is_group: bool = True,
    self_usernames: Iterable[str] = (),
    self_names: Iterable[str] = (),
    group_title: str = "",
    source: object = None,
    limit: int = 8,
) -> dict:
    """从一条已归一成显示文本的消息推导内核入站寻址字段。

    与 Windows 桥接 / gateway.normalizeInbound 的约定保持一致：
      - ``at_me``：群聊里正文 @ 到自己显示名，或结构化 atuserlist 命中自己；
        裸名字（没有 @）不算，留给内核的别名清理逻辑判断；
      - ``mentioned_names``：@ 到的其他显示名，排除自己、广播词和群名；
      - ``self_names``：本账号可能被 @ 到的显示名；私聊不算寻址但仍带给内核。
    私聊不做 @ 寻址推导：伴侣私聊本来就会处理，避免把正文里的 @ 当群收件人。
    """
    names = resolve_self_names(extra_names=self_names, exclude=self_usernames)
    if not is_group:
        return {"at_me": False, "mentioned_names": [], "self_names": list(names)}
    mention = parse_group_message(text, source)
    usernames = tuple(str(item).strip() for item in self_usernames if str(item).strip())
    at_me = mentions_identity(mention, self_usernames=usernames, self_names=names)
    self_keys = {_normalize(name) for name in names}
    self_keys.update(_normalize(item) for item in usernames)
    title_key = _normalize(group_title)
    mentioned: list[str] = []
    seen = set()
    max_items = max(0, int(limit))
    for token in mention.display_mentions:
        if len(mentioned) >= max_items:
            break
        key = _normalize(token)
        if not key or key in self_keys or key in IGNORED_MENTIONS:
            continue
        if title_key and key == title_key:
            continue
        if key in seen:
            continue
        seen.add(key)
        mentioned.append(token)
    return {"at_me": bool(at_me), "mentioned_names": mentioned, "self_names": list(names)}


def format_mention(name: str) -> str:
    clean = " ".join(str(name or "").split())
    if not clean or "@" in clean or "\n" in clean:
        raise ValueError("mention display name is invalid")
    return f"@{clean}{AT_DELIM}"


def format_group_reply(name: str, body: str) -> str:
    text = str(body or "").strip()
    if not text:
        raise ValueError("mention body is empty")
    return format_mention(name) + text
