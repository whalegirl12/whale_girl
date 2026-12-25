"""Minimal NumPy/Pillow OpenCV compatibility subset used by the runtime."""

import numpy as np
from PIL import Image


INTER_AREA = 3
COLOR_RGB2GRAY = 7
TM_CCOEFF_NORMED = 5


def imread(filename, flags=None):
    """Read an image as a contiguous uint8 BGR array; return None if unreadable."""
    try:
        with Image.open(filename) as image:
            rgb = np.asarray(image.convert("RGB"), dtype=np.uint8)
    except OSError:
        return None
    return np.ascontiguousarray(rgb[..., ::-1])


def _resize_plane(plane, size, resample):
    image = Image.fromarray(np.ascontiguousarray(plane))
    resized = image.resize(size, resample=resample)
    return np.ascontiguousarray(np.asarray(resized))


def resize(src, dsize=None, dst=None, fx=0.0, fy=0.0, interpolation=INTER_AREA):
    """Resize a 2D or HxWxC array, preserving channel order and dtype."""
    image = np.asarray(src)
    if image.ndim not in (2, 3) or image.shape[0] == 0 or image.shape[1] == 0:
        raise ValueError("resize expects a non-empty 2D or HxWxC array")
    if image.ndim == 3 and image.shape[2] == 0:
        raise ValueError("resize expects at least one channel")

    src_height, src_width = image.shape[:2]
    width = height = None
    if dsize is not None:
        dimensions = tuple(int(value) for value in dsize)
        if len(dimensions) != 2:
            raise ValueError("dsize must contain (width, height)")
        width, height = dimensions
        if width == 0 and height == 0:
            width = height = None
        elif width <= 0 or height <= 0:
            raise ValueError("dsize dimensions must both be positive")

    if width is None:
        if fx <= 0 or fy <= 0:
            raise ValueError("positive fx and fy are required when dsize is empty")
        width = int(round(src_width * fx))
        height = int(round(src_height * fy))
    if width <= 0 or height <= 0:
        raise ValueError("resized dimensions must be positive")

    # BOX is Pillow's area-averaging filter for decimation; BILINEAR smooths upscales.
    resample = Image.Resampling.BOX if width <= src_width and height <= src_height else Image.Resampling.BILINEAR
    if image.ndim == 2:
        return _resize_plane(image, (width, height), resample)

    planes = [_resize_plane(image[..., channel], (width, height), resample)
              for channel in range(image.shape[2])]
    return np.ascontiguousarray(np.stack(planes, axis=-1))


def cvtColor(src, code, dst=None, dstCn=0):
    """Convert an RGB uint8 image to grayscale using OpenCV's fixed-point weights."""
    if code != COLOR_RGB2GRAY:
        raise ValueError("only COLOR_RGB2GRAY is supported")
    rgb = np.asarray(src)
    if rgb.ndim != 3 or rgb.shape[2] != 3:
        raise ValueError("COLOR_RGB2GRAY expects an HxWx3 array")
    if rgb.dtype != np.uint8:
        raise TypeError("COLOR_RGB2GRAY expects uint8 input")

    red = rgb[..., 0].astype(np.int32)
    green = rgb[..., 1].astype(np.int32)
    blue = rgb[..., 2].astype(np.int32)
    gray = (red * 4899 + green * 9617 + blue * 1868 + 8192) >> 14
    return np.ascontiguousarray(gray.astype(np.uint8))


def _window_sums(values, height, width):
    integral = np.pad(values, ((1, 0), (1, 0))).cumsum(axis=0).cumsum(axis=1)
    return (integral[height:, width:] - integral[:-height, width:]
            - integral[height:, :-width] + integral[:-height, :-width])


def matchTemplate(image, templ, method):
    """Correlate a 2D or HxWxC template using FFT and integral images."""
    if method != TM_CCOEFF_NORMED:
        raise ValueError("only TM_CCOEFF_NORMED is supported")
    source = np.asarray(image)
    template = np.asarray(templ)
    if source.ndim not in (2, 3) or template.ndim != source.ndim:
        raise ValueError("matchTemplate expects matching 2D or HxWxC arrays")
    if source.size == 0 or template.size == 0:
        raise ValueError("matchTemplate requires non-empty arrays")
    if source.ndim == 3 and source.shape[2] != template.shape[2]:
        raise ValueError("matchTemplate channel counts must match")

    src_height, src_width = source.shape[:2]
    tpl_height, tpl_width = template.shape[:2]
    if tpl_height > src_height or tpl_width > src_width:
        raise ValueError("template must not be larger than the image")
    out_height = src_height - tpl_height + 1
    out_width = src_width - tpl_width + 1

    if source.ndim == 2:
        source_channels = [np.asarray(source, dtype=np.float64)]
        template_channels = [np.asarray(template, dtype=np.float64)]
    else:
        source_channels = [np.asarray(source[..., channel], dtype=np.float64)
                           for channel in range(source.shape[2])]
        template_channels = [np.asarray(template[..., channel], dtype=np.float64)
                             for channel in range(template.shape[2])]

    centered_template = [channel - channel.mean() for channel in template_channels]
    template_variance = float(sum(np.sum(channel * channel) for channel in centered_template))
    if template_variance == 0.0:
        return np.ones((out_height, out_width), dtype=np.float32)

    pad_height = src_height + tpl_height - 1
    pad_width = src_width + tpl_width - 1
    source_pad = np.zeros((pad_height, pad_width), dtype=np.float64)
    template_pad = np.zeros((pad_height, pad_width), dtype=np.float64)
    correlation = np.zeros((out_height, out_width), dtype=np.float64)
    image_variance = np.zeros((out_height, out_width), dtype=np.float64)
    area = tpl_height * tpl_width
    for source_channel, template_channel in zip(source_channels, centered_template):
        source_pad.fill(0.0)
        source_pad[:src_height, :src_width] = source_channel
        template_pad.fill(0.0)
        template_pad[:tpl_height, :tpl_width] = template_channel
        correlation += np.fft.irfft2(
            np.fft.rfft2(source_pad) * np.conj(np.fft.rfft2(template_pad)),
            s=(pad_height, pad_width),
        )[:out_height, :out_width]
        sums = _window_sums(source_channel, tpl_height, tpl_width)
        squares = _window_sums(source_channel * source_channel, tpl_height, tpl_width)
        image_variance += squares - sums * sums / area

    scale = max(1.0, *(float(np.max(np.abs(channel))) for channel in source_channels))
    variance_tolerance = (np.finfo(np.float64).eps * max(source.size, template.size)
                          * scale * scale * 16.0)
    valid = image_variance > variance_tolerance
    np.maximum(image_variance, 0.0, out=image_variance)
    correlation[~valid] = 0.0
    np.divide(correlation, np.sqrt(template_variance * image_variance),
              out=correlation, where=valid)
    np.clip(correlation, -1.0, 1.0, out=correlation)
    return np.ascontiguousarray(correlation.astype(np.float32))


def minMaxLoc(src):
    """Return (minVal, maxVal, (xmin, ymin), (xmax, ymax)) like OpenCV."""
    values = np.asarray(src)
    if values.ndim != 2 or values.size == 0:
        raise ValueError("minMaxLoc expects a non-empty 2D array")

    flat = values.ravel()
    min_index = int(np.argmin(flat))
    max_index = int(np.argmax(flat))
    width = values.shape[1]

    def location(index):
        return (int(index % width), int(index // width))

    return (float(flat[min_index]), float(flat[max_index]),
            location(min_index), location(max_index))
