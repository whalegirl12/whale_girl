"""对已安装 wechatauto 的最小兼容补丁。

桥接运行时加载的是 runtime/python 里的 wechatauto，不一定是仓库 vendor；
这里集中处理运行期必须的补丁，避免把兼容代码散落在朋友圈互动流程里，
也避免直接修改 vendor/wechatauto 的上游源码。

当前补丁：
1. 新版 OpenCV 对非连续数组做 matchTemplate 会访问违规；
2. Like/Comment 的右键单元格兜底一律关闭，只走已确认浮层的 “…” 路线；
3. 评论框「发送」按钮按实心绿块识别，失败才退回模板和 OCR；
4. 打开评论框优先点「赞」右侧的评论按钮，不再只按名字找；
5. 粘贴评论前先清空旧草稿，避免两条评论拼在一起。

WeChatauto 1.3.0.13 原生实现了朋友圈联合匹配、数据库 tid 保留和安全取消点赞。
这些行为由上游维护，避免本兼容层覆盖上游 API 和状态结果。
"""

import logging


log = logging.getLogger("wechatauto.moment_compat")
_INSTALLED = False


def _install_contiguous_patch():
    """新版 OpenCV 对非连续数组做 matchTemplate 会访问违规。"""
    try:
        from wechatauto.moment import Moment
    except Exception:
        return False
    original = getattr(Moment, '_match_template_multi', None)
    if original is None:
        return False
    if getattr(original, '_whale_contiguous', False):
        return True

    def fixed(self, scr, tpl, rleft, rtop, rw, rh, scales=None, min_ncc=0.65):
        try:
            import cv2
            import numpy as np
        except Exception:
            return None
        if scales is None:
            scales = (0.6, 0.7, 0.8, 0.9, 1.0, 1.05, 1.1, 1.15, 1.2)
        sub = np.ascontiguousarray(scr[rtop:rtop + rh, rleft:rleft + rw])
        best = (0.0, None)
        for scale in scales:
            tw, th = int(tpl.shape[1] * scale), int(tpl.shape[0] * scale)
            if tw < 8 or th < 8 or tw >= sub.shape[1] or th >= sub.shape[0]:
                continue
            tmp = cv2.resize(np.ascontiguousarray(tpl), (tw, th), interpolation=cv2.INTER_AREA)
            res = cv2.matchTemplate(sub, tmp, cv2.TM_CCOEFF_NORMED)
            _, score, _, loc = cv2.minMaxLoc(res)
            if score > best[0]:
                best = (score, (int(rleft + loc[0] + tw // 2), int(rtop + loc[1] + th // 2), scale))
        if best[0] < min_ncc:
            return None
        score, (cx, cy, scale) = best
        return (score, cx, cy, scale)

    fixed._whale_contiguous = True
    Moment._match_template_multi = fixed
    return True


def _install_no_right_click_patch():
    """Like/Comment 不再右键动态单元格。

    上游在“…”浮层弹不出来时会回退 ``_invoke_action_menu``：有 ButtonControl 就
    左键，没有就 ``RightClick`` 整条动态。用户明确要求宁可失败也不要右键，
    这里把回退入口直接封掉，让 Like/Comment 只走已经验证浮层的
    ``_locate_more_click`` 那条路。
    """
    try:
        from wechatauto.moment import Moment
    except Exception:
        return False
    if getattr(Moment._invoke_action_menu, '_whale_no_right_click', False):
        return True

    def invoke_action_menu(self, item):
        log.debug('跳过右键兜底：朋友圈互动只走 “…” 浮层')
        return None

    invoke_action_menu._whale_no_right_click = True
    Moment._invoke_action_menu = invoke_action_menu
    return True


def _note(msg):
    """桥接用户可见日志的解释行；只在结构化信息上记，不带动态正文。"""
    try:
        import bridge_log
        bridge_log.log(msg)
    except Exception:
        log.debug(msg)


def _comment_region(self):
    """评论框所在的候选屏幕区域：时间线底部往上 320、往下 88，并裁到屏幕内。

    时间线底边 + 88 可能比屏幕还低（实测 bottom=1097 > 1080）；ImageGrab 抓
    超出屏幕的框会得到黑图，OCR 一行都识别不到。
    """
    try:
        rect = self._time_line_rect()
    except Exception:
        rect = None
    if rect:
        left, top, right, bottom = rect
        box = (int(left), max(0, int(bottom) - 320), int(right), int(bottom) + 88)
    else:
        try:
            import win32gui
            gui = getattr(getattr(self, '_wx', None), '_gui', None)
            hwnd = int(getattr(gui, 'main_hwnd', 0) or 0)
            if not hwnd:
                return None
            left, top, right, bottom = win32gui.GetWindowRect(hwnd)
            box = (int(left), int(top), int(right), int(bottom))
        except Exception:
            return None
    try:
        import ctypes
        sw = int(ctypes.windll.user32.GetSystemMetrics(0))
        sh = int(ctypes.windll.user32.GetSystemMetrics(1))
        # 无桌面会话里 GetSystemMetrics 可能返回 0，退回不裁边，别把区域直接算成空。
        if sw > 0 and sh > 0:
            box = (max(0, box[0]), max(0, box[1]), min(box[2], sw), min(box[3], sh))
    except Exception:
        pass
    if box[2] <= box[0] or box[3] <= box[1]:
        return None
    return box


def _install_comment_send_patch():
    """4.2.x 评论框的「发送」按钮：按实心绿块识别，模板和 OCR 只作兜底。

    4.2.x 的「发送」是白字绿底的自绘按钮（RGB≈0,195,117），4.1.x 的模板和
    Windows OCR 都认不出白字绿底的小按钮；按颜色在时间线底部找 14~60 行高、
    30~160 列宽的连续绿块点中心。OCR 放到独立子进程：桥接进程已 import 过
    uiautomation，同进程调 OCR 会卡到超时。
    """
    try:
        from wechatauto.moment import Moment
        from wechatauto.param import WxResponse
        import time
    except Exception:
        return False
    if getattr(Moment._click_comment_send, '_whale_green_send', False):
        return True
    original = Moment._click_comment_send

    def _click_by_ocr(self):
        try:
            import json
            import os
            import subprocess
            import sys
            import pyautogui
        except Exception:
            return False
        box = _comment_region(self)
        if not box:
            return False
        helper = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'moments_ocr_cli.py')
        try:
            done = subprocess.run(
                [sys.executable, helper, str(box[0]), str(box[1]), str(box[2]), str(box[3])],
                capture_output=True, text=True, encoding='utf-8', timeout=45)
        except Exception as exc:
            _note('朋友圈互动：OCR 子进程失败 type=%s' % type(exc).__name__)
            return False
        if done.returncode != 0:
            _note('朋友圈互动：OCR 子进程异常 rc=%s' % done.returncode)
        lines = []
        for raw in (done.stdout or '').splitlines():
            raw = raw.strip()
            if raw.startswith('['):
                try:
                    lines = json.loads(raw)
                except Exception:
                    lines = []
        for item in lines or []:
            try:
                if '发送' not in str(item.get('text', '')):
                    continue
                cx = box[0] + int(item['x'] + item['w'] / 2)
                cy = box[1] + int(item['y'] + item['h'] / 2)
                pyautogui.click(cx, cy)
                time.sleep(0.5)
                _note('朋友圈互动：OCR 点到发送按钮 (%s,%s)' % (cx, cy))
                return True
            except Exception:
                continue
        _note('朋友圈互动：OCR 没找到发送按钮 lines=%d' % len(lines or []))
        return False

    def _green_send(self):
        """微信 4.2.x 评论框右下角的「发送」是实心绿色按钮（RGB≈0,195,117）。"""
        try:
            import numpy as np
            from PIL import ImageGrab
            import pyautogui
        except Exception:
            return False
        box = _comment_region(self)
        if not box:
            return False
        try:
            shot = ImageGrab.grab(bbox=box)
            a = np.array(shot.convert('RGB')).astype(int)
        except Exception:
            return False
        mask = ((np.abs(a[:, :, 0] - 0) <= 60) & (np.abs(a[:, :, 1] - 195) <= 55)
                & (np.abs(a[:, :, 2] - 117) <= 60))
        rows = np.where(mask.sum(axis=1) >= 20)[0]
        if not len(rows):
            return False
        runs = []
        start = prev = int(rows[0])
        for r in rows[1:]:
            r = int(r)
            if r != prev + 1:
                runs.append((start, prev))
                start = r
            prev = r
        runs.append((start, prev))
        for r0, r1 in runs:
            hh = r1 - r0 + 1
            if hh < 14 or hh > 60:
                continue
            sub = mask[r0:r1 + 1]
            xs = np.where(sub.sum(axis=0) >= max(6, int(hh * 0.4)))[0]
            if not len(xs):
                continue
            ww = int(xs.max()) - int(xs.min()) + 1
            if ww < 30 or ww > 160:
                continue
            cx = int(box[0]) + (int(xs.min()) + int(xs.max())) // 2
            cy = int(box[1]) + (r0 + r1) // 2
            try:
                _note('朋友圈互动：找到绿色发送按钮 %dx%d (%s,%s)' % (ww, hh, cx, cy))
                pyautogui.click(cx, cy)
                time.sleep(0.6)
                return True
            except Exception as exc:
                _note('朋友圈互动：点击绿色发送按钮失败 type=%s' % type(exc).__name__)
                return False
        _note('朋友圈互动：没找到绿色发送按钮')
        return False

    def patched(self):
        # 快速路径：评论框是自绘的，绿色「发送」按钮用颜色识别，1 秒内完成。
        try:
            if _green_send(self):
                return WxResponse.success('绿色按钮发送评论')
        except Exception:
            pass
        resp = original(self)
        ok = False
        try:
            ok = bool(resp) and ((isinstance(resp, dict) and resp.get('status') == '成功')
                                 or getattr(resp, 'is_success', False))
        except Exception:
            ok = False
        if ok:
            return resp
        if _click_by_ocr(self):
            return WxResponse.success('OCR 点击发送评论')
        # 最后的退路：回车（某些版本是发送；实测 4.2.2 是换行，所以只当兜底）。
        try:
            import pyautogui
            pyautogui.press('enter')
            time.sleep(0.5)
        except Exception:
            pass
        return resp

    patched._whale_green_send = True
    Moment._click_comment_send = patched
    return True


def _install_comment_open_patch():
    """4.2.x 朋友圈浮层：点「赞」右边那个按钮（评论），不再只按名字找「评论」。

    实测：浮层里的「赞」能找到、点赞也成功；按名字找「评论」有时会命中别处
    （历史/隐藏控件），坐标落到封面图上，一点就打开了封面大图。
    已点赞的动态浮层显示的是「取消」而不是「赞」，所以两个都要找。
    找不到赞按钮时仍退回原来的按名字找，不要反而更坏。
    """
    try:
        from wechatauto.moment import Moment
        import time
    except Exception:
        return False
    if getattr(Moment._comment_open, '_whale_right_of_like', False):
        return True
    original = Moment._comment_open

    def _pick(self, like, parent, lr, cy):
        pool = []
        if parent is not None:
            try:
                pool.extend(parent.GetChildren() or [])
            except Exception:
                pass
            # 嵌套一层的也找找（浮层里按钮有时包在容器里）。
            try:
                for c in list(pool)[:40]:
                    pool.extend(c.GetChildren() or [])
            except Exception:
                pass
        best = None
        for c in pool:
            if c is like:
                continue
            try:
                if c.ControlTypeName != 'ButtonControl':
                    continue
                r = c.BoundingRectangle
                if r.right - r.left <= 0 or r.bottom - r.top <= 0:
                    continue
                ccy = (r.top + r.bottom) / 2
                if abs(ccy - cy) <= max(14, lr.height) and r.left >= lr.right - 6 and r.left - lr.right < 260:
                    best = r
                    break
            except Exception:
                continue
        return best

    def _right_of_like(self):
        like = None
        for nm in ('赞', '取消'):
            try:
                like = self._find_float_button(nm, timeout=1.0)
            except Exception:
                like = None
            if like is not None:
                break
        if like is None:
            return False
        try:
            lr = like.BoundingRectangle
            cy = (lr.top + lr.bottom) / 2
        except Exception:
            return False
        try:
            parent = like.GetParentControl()
        except Exception:
            parent = None
        best = _pick(self, like, parent, lr, cy)
        if best is None:
            # 按「两个按钮等宽并排」平移一格；只在找到赞按钮之后才走这一步。
            w = max(24, int(lr.right - lr.left))
            cx = int(lr.right) + 10 + w // 2
        else:
            cx = (best.left + best.right) // 2
            cy = (best.top + best.bottom) // 2
        try:
            import pyautogui
            pyautogui.click(cx, cy)
            time.sleep(0.6)
            _note('朋友圈互动：按赞右侧点评论按钮 (%s,%s)' % (int(cx), int(cy)))
            return True
        except Exception:
            return False

    def patched(self):
        res = False
        try:
            res = bool(_right_of_like(self))
        except Exception:
            res = False
        if not res:
            try:
                res = bool(original(self))
            except Exception:
                res = False
        return res

    patched._whale_right_of_like = True
    Moment._comment_open = patched
    return True


def _install_comment_clear_patch():
    """输入评论前先清掉输入框里的旧草稿（上次发送失败留下的）。

    评论框是自绘控件，上次失败后文字会留在框里；下次再粘贴就变成两条拼在一起。
    先 Ctrl+A 再退格清空，再粘贴新内容。
    """
    try:
        from wechatauto.moment import Moment
        import time
    except Exception:
        return False
    if getattr(Moment._type_comment, '_whale_clear', False):
        return True
    original = Moment._type_comment

    def patched(self, content):
        try:
            import pyautogui
            pyautogui.hotkey('ctrl', 'a')
            time.sleep(0.1)
            pyautogui.press('backspace')
            time.sleep(0.15)
        except Exception:
            pass
        return original(self, content)

    patched._whale_clear = True
    Moment._type_comment = patched
    return True


def install():
    """幂等安装；wechatauto 不可用时安静返回 False，不影响桥接启动。"""
    global _INSTALLED
    if _INSTALLED:
        return True
    try:
        import wechatauto.moment  # noqa: F401  确认目标版本已可导入
    except Exception as exc:
        log.debug('moment_compat: wechatauto 不可用，跳过：%s', exc)
        return False

    patches = (
        ('contiguous', _install_contiguous_patch),
        ('no-right-click', _install_no_right_click_patch),
        ('comment-send', _install_comment_send_patch),
        ('comment-open', _install_comment_open_patch),
        ('comment-clear', _install_comment_clear_patch),
    )
    applied = []
    failed = []
    for name, installer in patches:
        try:
            (applied if installer() else failed).append(name)
        except Exception as exc:  # 上游结构变了也不能拖垮桥接，但要留下证据
            failed.append(name)
            log.warning('moment_compat: %s 补丁未生效 type=%s', name, type(exc).__name__)
    _INSTALLED = True
    if failed:
        log.warning('moment_compat: 已生效 %s；未生效 %s（wechatauto 可能升级了）',
                    ','.join(applied) or '-', ','.join(failed))
    else:
        log.debug('moment_compat: 全部生效 %s', ','.join(applied))
    return True

