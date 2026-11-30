#!/usr/bin/env bash
# R8：从 legacy/logo.png 生成应用图标（PowerShell 版迁移为 shell + Python PIL）
# 产物：
#   res/mipmap-*/ic_launcher.png          传统图标（API<26 回退）
#   res/mipmap-*/ic_launcher_round.png    圆形裁切回退
#   res/mipmap-*/ic_launcher_foreground.png  自适应前景（内容缩至 62% 安全区）
#   res/mipmap-anydpi-v26/ic_launcher(.round).xml
#   res/values/ic_launcher_background.xml
# 用法：bash scripts/make_icons.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export KMLENS_ROOT="$ROOT"
/usr/bin/python3 - <<'PY'
import os, pathlib
from PIL import Image, ImageDraw
root = pathlib.Path(os.environ['KMLENS_ROOT'])
src = root/'legacy'/'logo.png'
res = root/'app'/'src'/'main'/'res'
logo = Image.open(src).convert('RGBA')
bg = logo.getpixel((30, 30))
bg_hex = '#%02X%02X%02X' % bg[:3]
densities = {'mdpi':(48,108), 'hdpi':(72,162), 'xhdpi':(96,216),
             'xxhdpi':(144,324), 'xxxhdpi':(192,432)}

def resized(size, crop=False):
    im = logo.resize((size,size), Image.Resampling.LANCZOS)
    if crop:
        mask = Image.new('L', (size,size), 0)
        ImageDraw.Draw(mask).ellipse((0,0,size-1,size-1), fill=255)
        im.putalpha(mask)
    return im

def save(im, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    im.save(path)

for dpi,(l,f) in densities.items():
    d = res/('mipmap-'+dpi)
    save(resized(l), d/'ic_launcher.png')
    save(resized(l, crop=True), d/'ic_launcher_round.png')
    inner = round(f*0.62); off=(f-inner)//2
    canvas = Image.new('RGBA', (f,f), (0,0,0,0))
    canvas.alpha_composite(resized(inner), (off,off))
    save(canvas, d/'ic_launcher_foreground.png')

adaptive = '''<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
</adaptive-icon>
'''
anydpi = res/'mipmap-anydpi-v26'; anydpi.mkdir(parents=True, exist_ok=True)
(anydpi/'ic_launcher.xml').write_text(adaptive, encoding='utf-8')
(anydpi/'ic_launcher_round.xml').write_text(adaptive, encoding='utf-8')
values = res/'values'; values.mkdir(parents=True, exist_ok=True)
(values/'ic_launcher_background.xml').write_text(
    '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
    '    <color name="ic_launcher_background">%s</color>\n</resources>\n' % bg_hex,
    encoding='utf-8')
print('OK icons (%s)' % bg_hex)
PY
