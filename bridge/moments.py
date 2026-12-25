"""按需读取当前桥接账号的朋友圈缓存；没有 UI 操作，也不下载媒体。"""
import os
import threading


def _error_code(exc, action):
    """把异常收敛成固定错误码，正文只留在本机日志里。

    内核只根据错误码给用户提示，原始异常可能带 XML、昵称或本机路径，
    不能原样过接口。
    """
    if isinstance(exc, ImportError):
        return 'unsupported'
    if isinstance(exc, PermissionError):
        return 'permission'
    if isinstance(exc, ValueError) and 'missing account' in str(exc):
        return 'missing_account'
    if isinstance(exc, ValueError) and ('account mismatch' in str(exc) or 'account_mismatch' in str(exc)):
        return 'account_mismatch'
    if isinstance(exc, RuntimeError) and 'sns.db' in str(exc):
        return 'no_sns_db'
    return 'interaction_failed' if action != 'read' else 'read_failed'


def _cache_files(db):
    """列出朋友圈图片缓存（路径 + 加密后大小）。每轮读取只建一次，别在循环里 glob。"""
    import glob

    account_dir = str(getattr(db, 'account_dir', '') or '')
    if not account_dir:
        return []
    out = []
    for path in glob.glob(os.path.join(account_dir, 'cache', '*', 'Sns', 'Img', '*', '*')):
        try:
            out.append((path, os.path.getsize(path)))
        except OSError:
            continue
    return out


def _save_image(out_dir, md5, data):
    name = (str(md5 or '').lower() or 'x') + '.jpg'
    out = os.path.join(out_dir, name)
    if os.path.exists(out) and os.path.getsize(out) > 1024:
        return out
    os.makedirs(out_dir, exist_ok=True)
    tmp = out + '.tmp'
    with open(tmp, 'wb') as fh:
        fh.write(data)
    os.replace(tmp, out)
    return out


def _moment_image_file(db, md5, out_dir, meta=None, files=None):
    """朋友圈配图：只认本地缓存（CDN 直链需要 tp token，直接下载会 400）。

    缓存文件名和数据库里的 md5 对不上（实测交集 0），所以两条路：
      1) 文件名正好等于 md5（少见，命中就很便宜）；
      2) 用「图片字节数 + 宽高」反查：解密候选文件、比 JPEG 尺寸。
    缓存是 .dat（V2 加密），用图片密钥解密后落成 jpg 给内核识图。
    """
    md5 = str(md5 or '').strip().lower()
    if not md5 and not meta:
        return ''
    cached = os.path.join(out_dir, md5 + '.jpg') if md5 else ''
    if cached and os.path.exists(cached) and os.path.getsize(cached) > 1024:
        return cached
    files = files if files is not None else _cache_files(db)
    if not files:
        return ''
    try:
        from wechatauto.media import MediaDownloader
        dl = MediaDownloader(db)
    except Exception:
        return ''

    # 1) 文件名即 md5
    if md5:
        for path, _size in files:
            if os.path.basename(path).lower() == md5:
                try:
                    data = dl.decrypt_image(path)
                    if len(data) > 1024:
                        return _save_image(out_dir, md5, data)
                except Exception:
                    pass

    # 2) 字节数 + 宽高反查
    size = int((meta or {}).get('size') or 0)
    width = int((meta or {}).get('width') or 0)
    height = int((meta or {}).get('height') or 0)
    if size <= 0:
        return ''
    cands = [path for path, enc in files if size - 8 <= enc <= size + 128]
    if not cands:
        return ''
    try:
        import io
        from PIL import Image
    except Exception:
        return ''
    for path in cands[:8]:
        try:
            data = dl.decrypt_image(path)
            if abs(len(data) - size) > 8:
                continue
            with Image.open(io.BytesIO(data)) as img:
                if width and height and tuple(img.size) != (width, height):
                    continue
            return _save_image(out_dir, md5 or os.path.basename(path), data)
        except Exception:
            continue
    return ''


def collect(db, query, factory=None):
    if factory is None:
        from wechatauto import MomentDB
        factory = MomentDB
    limit = query.get('limit', 20)
    if isinstance(limit, bool) or not isinstance(limit, int) or not 1 <= limit <= 50:
        raise ValueError('invalid limit')
    username = str(getattr(db, 'wxid', '') or '') if query.get('own') else str(query.get('username') or '')
    if query.get('own') and not username:
        raise ValueError('missing account')
    self_wxid = str(getattr(db, 'wxid', '') or '')
    rows = factory(db).get_moments(limit=limit, keyword=str(query.get('keyword') or '')[:100] or None,
                                  username=username[:120] or None)
    _img_files = _cache_files(db) if query.get('withImage') else []
    out_dir = query.get('imageDir') or os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'data', 'moments', 'incoming')
    # 仅返回展示所需字段：不把媒体 URL、路径、定位或评论者信息一并送到内核。
    return [{
        'id': str(row.get('id') or row.get('tid') or '')[:120],
        'nickname': str(row.get('nickname') or '')[:120],
        'text': str(row.get('text') or '')[:6000],
        'create_time': row.get('create_time') or 0,
        'imageCount': len(row.get('images') or []),
        'videoCount': len(row.get('videos') or []),
        # 自动点赞要跳过自己的动态和已经点过赞的动态；只回布尔值，不回点赞名单。
        'own': bool(self_wxid and str(row.get('username') or '') == self_wxid),
        'likedByMe': any(str((like or {}).get('username') or '') == self_wxid
                         for like in (row.get('likes') or []) if isinstance(like, dict)),
        # 自动评论不能在已经留言过的动态下再发一条；同样只回布尔值。
        'commentedByMe': bool(self_wxid and any(
            isinstance(c, dict) and not c.get('b_deleted')
            and str(c.get('username') or '') == self_wxid
            for c in (row.get('comments') or []))),
        # 自动评论要看图：内核明确要求时才解一张缓存图（路径给内核，不回传 URL）。
        'imageFile': ('' if not query.get('withImage') else _moment_image_file(
            db,
            (((row.get('images') or [{}])[0] or {}).get('md5') if row.get('images') else ''),
            out_dir,
            meta=(((row.get('images') or [{}])[0] or {}) if row.get('images') else {}),
            files=_img_files,
        )),
    } for row in rows[:limit]]


def collect_own_comments(db, query, factory=None):
    """读取本人近期动态的评论，给评论助手做增量比对；只返回稳定标识和展示字段。"""
    if factory is None:
        from wechatauto import MomentDB
        factory = MomentDB
    limit = query.get('limit', 10)
    if isinstance(limit, bool) or not isinstance(limit, int) or not 1 <= limit <= 50:
        raise ValueError('invalid limit')
    wxid = str(getattr(db, 'wxid', '') or '')
    if not wxid:
        raise ValueError('missing account')
    posts = factory(db).get_moments(limit=limit, username=wxid)
    result = []
    for post in posts[:limit]:
        if str(post.get('username') or '') != wxid:
            raise ValueError('unexpected account')
        comments = []
        for comment in post.get('comments') or []:
            if (not isinstance(comment, dict) or comment.get('b_deleted')
                    or str(comment.get('username') or '') == wxid):
                continue
            comments.append({
                'id': str(comment.get('comment_id') or '')[:120],
                'authorId': str(comment.get('username') or '')[:120],
                'author': str(comment.get('nickname') or '')[:120],
                'text': str(comment.get('content') or '')[:2000],
                'time': int(comment.get('create_time') or 0) * 1000,
                'replyToId': str(comment.get('ref_comment_id') or '')[:120],
                'type': int(comment.get('type') or 0),
            })
        result.append({
            'id': str(post.get('tid') or post.get('id') or '')[:120],
            'text': str(post.get('text') or '')[:6000],
            'time': int(post.get('create_time') or 0) * 1000,
            'comments': comments,
        })
    return result


def reply_to_comment(moment, query, log=None, *, background=None):
    """回复唯一确定的评论，并用本地 DB 复读确认；UI 操作成功本身视为待核实。"""
    from moments_actions import _bring_foreground, _open_moments
    def fail(code):
        if log:
            log('评论助手回复未确认 reason=%s' % code)
        return {'status': 'failed', 'error': code}

    wx = getattr(moment, '_wx', None)
    db = getattr(wx, '_db', None)
    post_id = str(query.get('postId') or '')
    comment_id = str(query.get('commentId') or '')
    author_id = str(query.get('authorId') or '')
    content = str(query.get('content') or '').strip()
    if not (db and post_id and comment_id and author_id and query.get('text') is not None and content):
        return fail('invalid_target')
    try:
        tid = int(post_id, 10)
        if str(tid) != post_id.strip() or tid == 0:
            return fail('invalid_target')
        from wechatauto import MomentDB
        store = MomentDB(db)
        post = store.get_moment(tid)
    except Exception:
        return fail('read_failed')
    if not post or str(post.get('username') or '') != str(getattr(db, 'wxid', '') or ''):
        return fail('target_not_found')
    matches = [c for c in post.get('comments') or []
               if str(c.get('comment_id') or '') == comment_id and not c.get('b_deleted')]
    if len(matches) != 1 or not matches[0].get('nickname'):
        return fail('target_ambiguous')
    target = matches[0]
    if str(target.get('username') or '') != author_id or str(target.get('content') or '') != str(query['text']):
        return fail('target_mismatch')
    wxid = str(getattr(db, 'wxid', '') or '')
    comments = [c for c in post.get('comments') or [] if not c.get('b_deleted')]
    same_author = [c for c in comments if str(c.get('username') or '') == str(target.get('username') or '')]
    # 底层 OCR 会忽略空格，按正文子串定位。按同一规则排除所有歧义。
    def compact(value):
        return str(value or '').replace(' ', '')
    same_name_text = [c for c in comments if compact(c.get('nickname')) == compact(target.get('nickname'))
                      and compact(target.get('content')) in compact(c.get('content'))]
    if str(target.get('username') or '') == wxid:
        return fail('target_mismatch')
    # UIA 回复 API 以昵称和原文定位评论。相同昵称+原文无法唯一落到 comment_id。
    if len(same_name_text) != 1:
        return fail('target_ambiguous')
    # 自动模式不在同一动态下替同一作者的多条评论自行选择回复对象。
    if query.get('auto') is True and len(same_author) != 1:
        return fail('target_ambiguous')
    if background is None and (not _open_moments(moment, log) or not _bring_foreground(moment)):
        return fail('window_unavailable')
    # find_moment 的真实接口只接受 publisher/keyword/db/max_screens，不能按 tid 定位。
    # 建立全量 DB 候选集，只有昵称+关键词唯一且 tid 正好相同时才允许 UI 点击。
    candidates = store.get_moments(limit=0, username=wxid)
    post_text = str(post.get('text') or '')
    keyword = post_text[:80]
    if not keyword.strip() or not post.get('nickname'):
        return fail('target_ambiguous')
    matching_posts = [p for p in candidates if str(p.get('nickname') or '') == str(post.get('nickname') or '')
                      and keyword in str(p.get('text') or '')]
    if len(matching_posts) != 1 or str(matching_posts[0].get('tid')) != str(tid):
        return fail('target_ambiguous')
    if background is None:
        item = moment.find_moment(publisher=post.get('nickname'), keyword=keyword,
                                  db=db, max_screens=20)
        if item is None:
            return fail('target_not_found')
        item._ensure_parsed()
        if item.nickname.strip() != str(post.get('nickname') or '').strip() or \
                (post.get('text') or '')[:80] not in (item.content or ''):
            return fail('target_mismatch')
    before_ids = {str(c.get('comment_id') or '') for c in comments}
    try:
        permission = query.get('_permission_allowed')
        if not callable(permission) or permission() is not True:
            return fail('permission_denied')
        if background is not None:
            outcome = background.interact(moment, 'reply', post['nickname'], keyword, content,
                                          target['nickname'], target.get('content') or '')
            if outcome is not True:
                return fail(outcome)
        else:
            moment.ReplyComment(item, reply_to=target['nickname'], content=content,
                                target_text=target.get('content') or '')
    except Exception:
        return {'status': 'uncertain', 'error': 'send_result_unknown'}
    # 微信本地库同步可能延迟。只在发现由当前账号新发且回复关系明确的记录时确认成功。
    try:
        refreshed = store.get_moment(tid) or {}
        added = [c for c in refreshed.get('comments') or []
                 if c.get('comment_id') and not c.get('b_deleted') and str(c.get('comment_id')) not in before_ids
                 and str(c.get('username') or '') == wxid]
        if (len(added) == 1 and str(added[0].get('ref_comment_id') or '') == comment_id
                and str(added[0].get('content') or '') == content):
            return {'status': 'sent'}
    except Exception:
        pass
    return {'status': 'uncertain', 'error': 'send_result_unknown'}


class MomentsReader:
    def __init__(self, db, http, base, headers, log, factory=None, interact=None, publish=None):
        self.db, self.http, self.base = db, http, base
        self.headers, self.log, self.factory = headers, log, factory
        self.interact = interact
        self.publish = publish
        self.stop_event = threading.Event()
        # 同一个错误只记一次，恢复后才允许记录下一轮；避免内核没启动时刷屏。
        self._claim_error = None
        self._permission_error = None
        self._complete_error = None

    def _account(self):
        # 启动器 /api/status 里的 bridge.account 是账号目录（wechat.account），
        # 不是 wxid；两边用同一个标识做任务绑定。缺目录时退回 wxid。
        return str(getattr(self.db, 'account', '') or getattr(self.db, 'wxid', '') or '')

    def _note(self, field, message):
        if getattr(self, field) != message:
            setattr(self, field, message)
            self.log(message)

    def _permission_allowed(self, job_id, account):
        try:
            response = self.http.post(self.base + '/api/moments/permission',
                                      json={'id': job_id, 'account': account},
                                      headers=self.headers, timeout=3)
        except Exception as exc:
            self._note('_permission_error', '朋友圈任务执行前复核失败 type=%s' % type(exc).__name__)
            return False
        if response.status_code != 200:
            self._note('_permission_error', '朋友圈任务执行前复核失败 status=%s' % response.status_code)
            return False
        try:
            allowed = response.json().get('allowed') is True
        except Exception as exc:
            self._note('_permission_error', '朋友圈复核响应无法解析 type=%s' % type(exc).__name__)
            return False
        self._permission_error = None
        return allowed

    def tick(self):
        account = self._account()
        response = self.http.post(self.base + '/api/moments/claim',
                                  json={'account': account}, headers=self.headers, timeout=8)
        if response.status_code != 200:
            self._note('_claim_error', '朋友圈任务领取失败 status=%s（请检查桥接 token 与内核地址）'
                       % response.status_code)
            return
        self._claim_error = None
        try:
            job = response.json().get('job')
        except Exception as exc:
            self._note('_claim_error', '朋友圈领取响应无法解析 type=%s' % type(exc).__name__)
            return
        if not job:
            return
        action = job.get('action', 'read')
        result = {'id': job['id'], 'account': account}
        try:
            if action != 'publish' and not self._permission_allowed(job['id'], account):
                # 复核失败时不执行，也不把未执行的取消伪装成互动失败。
                return
            if action == 'read':
                result['items'] = collect(self.db, job['query'], self.factory)
            elif action == 'comments_read':
                requested_account = str(job['query'].get('account') or '')
                if not requested_account:
                    raise ValueError('missing account')
                if requested_account != account:
                    raise ValueError('account mismatch')
                result['items'] = collect_own_comments(self.db, job['query'], self.factory)
            elif action == 'comments_reply':
                requested_account = str(job['query'].get('account') or '')
                if not requested_account or requested_account != account:
                    result.update(status='failed', error='account_mismatch')
                # 前面的 permission 是领取时闸口。发送动作前再读一次状态，避免排队期间设置、账号或任务授权变化。
                elif not self._permission_allowed(job['id'], account):
                    return
                else:
                    # 另把权限门传到 GUI 执行器，在目标复核完成、发送调用紧前再确认一次。
                    query = dict(job['query'])
                    query['_permission_allowed'] = lambda: self._permission_allowed(job['id'], account)
                    outcome = self.interact(action, query) if self.interact else 'unsupported'
                    if isinstance(outcome, dict):
                        result.update(outcome)
                    else:
                        result.update(status='failed', error=outcome if isinstance(outcome, str) else 'interaction_failed')
            elif action == 'publish':
                def allowed():
                    try:
                        response = self.http.post(self.base + '/api/moments/publish-gate',
                                                  json={'id': job['id'], 'account': account},
                                                  headers=self.headers, timeout=3)
                        return response.status_code == 200 and response.json().get('allowed') is True
                    except Exception:
                        return False
                self.log('朋友圈发表：开始 id=%s' % job['id'])
                status, code = self.publish(job['query'], allowed) if self.publish else ('failed', 'unsupported')
                self.log('朋友圈发表：完成 status=%s code=%s' % (status, code or '-'))
                result.update(publishStatus=status, error=code)
            elif self.interact:
                query = dict(job['query'])
                if action == 'comment' and query.get('autoComment') is True:
                    query['_permission_allowed'] = lambda: self._permission_allowed(job['id'], account)
                outcome = self.interact(action, query)
                # perform() 成功返回 True；失败返回固定错误码，便于内核给出准确提示。
                if outcome is True:
                    result['performed'] = True
                else:
                    result['error'] = outcome if isinstance(outcome, str) else 'interaction_failed'
            else:
                result['error'] = 'unsupported'
        except ImportError:
            result['error'] = 'unsupported'
        except Exception as exc:
            result['error'] = _error_code(exc, action)
            # 异常正文可能含 XML/本机路径：日志只留异常类型，不输出朋友圈内容。
            self.log(('朋友圈互动失败' if action != 'read' else '朋友圈读取失败')
                     + ' type=%s' % type(exc).__name__)
        if action == 'publish' and 'publishStatus' not in result:
            result.update(publishStatus='unconfirmed', error='publish_exception')
        complete = self.http.post(self.base + '/api/moments/complete', json=result,
                                  headers=self.headers, timeout=8)
        if complete.status_code != 200:
            self._note('_complete_error', '朋友圈结果回传失败 status=%s' % complete.status_code)
        else:
            self._complete_error = None

    def run(self):
        failed = False
        while not self.stop_event.is_set():
            try:
                self.tick()
                failed = False
            except Exception as exc:
                # 内核未启动时不能每五秒刷屏；恢复后才允许记录下一轮失败。
                if not failed:
                    self.log('朋友圈通道异常 type=%s' % type(exc).__name__)
                failed = True
            self.stop_event.wait(5)

    def start(self):
        thread = threading.Thread(target=self.run, name='moments-read', daemon=True)
        thread.start()
        return self

    def stop(self):
        self.stop_event.set()
