#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""独立 OCR 小工具：给朋友圈评论框找「发送」按钮用。

为什么要单独起进程：在桥接进程里（已经 import 过 wechatauto / uiautomation）
调 winrt 的 OcrEngine 会一直卡到超时；新开一个干净的解释器只做截图 + OCR，
几秒就能出结果。

用法：python moments_ocr_cli.py left top right bottom
输出：一行 JSON 数组：[{"text":"发送","x":..,"y":..,"w":..,"h":..}, ...]
坐标是相对截图左上角的像素。
"""
import asyncio
import io
import json
import sys


async def _run(image):
    from winrt.windows.media.ocr import OcrEngine
    from winrt.windows.graphics.imaging import BitmapDecoder
    from winrt.windows.storage.streams import DataWriter, InMemoryRandomAccessStream

    png = io.BytesIO()
    image.save(png, format='PNG')
    stream = InMemoryRandomAccessStream()
    try:
        writer = DataWriter(stream)
        try:
            writer.write_bytes(png.getvalue())
            await writer.store_async()
            writer.detach_stream()
        finally:
            writer.close()
        stream.seek(0)
        decoder = await BitmapDecoder.create_async(stream)
        bitmap = await decoder.get_software_bitmap_async()
        try:
            engine = OcrEngine.try_create_from_user_profile_languages()
            if engine is None:
                return []
            result = await engine.recognize_async(bitmap)
            lines = []
            for line in result.lines:
                text = ''.join(line.text.split())
                if not text or not line.words:
                    continue
                boxes = [w.bounding_rect for w in line.words]
                x = min(r.x for r in boxes)
                y = min(r.y for r in boxes)
                right = max(r.x + r.width for r in boxes)
                bottom = max(r.y + r.height for r in boxes)
                lines.append({'text': text, 'x': int(x), 'y': int(y),
                              'w': int(right - x), 'h': int(bottom - y)})
            return lines
        finally:
            bitmap.close()
    finally:
        stream.close()


def main():
    if len(sys.argv) < 5:
        print('[]')
        return 1
    left, top, right, bottom = [int(float(v)) for v in sys.argv[1:5]]
    from PIL import ImageGrab
    image = ImageGrab.grab(bbox=(left, top, right, bottom))
    lines = asyncio.run(asyncio.wait_for(_run(image), timeout=25))
    print(json.dumps(lines, ensure_ascii=False))
    return 0


if __name__ == '__main__':
    sys.exit(main())
