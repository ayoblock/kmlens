# R5：从 legacy/logo.png 生成应用图标（全密度 mipmap + 自适应图标）
# 产物：
#   res/mipmap-*/ic_launcher.png          传统图标（API<26 回退）
#   res/mipmap-*/ic_launcher_round.png    圆形裁切回退
#   res/mipmap-*/ic_launcher_foreground.png  自适应前景（108dp，内容缩至 62% 安全区）
#   res/mipmap-anydpi-v26/ic_launcher(.round).xml
#   res/values/ic_launcher_background.xml   背景色取 logo 底色
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$root  = Split-Path -Parent $PSScriptRoot
$src   = Join-Path $root 'legacy\logo.png'
$res   = Join-Path $root 'app\src\main\res'
$logo  = [System.Drawing.Bitmap]::new($src)

# 采样底色（左上角 30,30）
$bg = $logo.GetPixel(30, 30)
$bgHex = '#{0:X2}{1:X2}{2:X2}' -f $bg.R, $bg.G, $bg.B

function New-Canvas([int]$size){
  $b = [System.Drawing.Bitmap]::new($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::fromImage($b)
  $g.InterpolationMode  = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.SmoothingMode      = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
  $g.PixelOffsetMode    = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  return $b, $g
}

function Save-Png($bmp, $path){
  $dir = Split-Path -Parent $path
  if (!(Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
}

# 密度表：dpi => @(launcher, foreground)
$densities = @{ mdpi=@(48,108); hdpi=@(72,162); xhdpi=@(96,216); xxhdpi=@(144,324); xxxhdpi=@(192,432) }

foreach ($dpi in $densities.Keys) {
  $lSize = $densities[$dpi][0]
  $fSize = $densities[$dpi][1]
  $dir   = Join-Path $res "mipmap-$dpi"

  # 传统图标：整张 logo 缩放（含底色）
  $lb,$lg = New-Canvas $lSize
  $lg.DrawImage($logo, 0, 0, $lSize, $lSize)
  $lg.Dispose(); Save-Png $lb (Join-Path $dir 'ic_launcher.png'); $lb.Dispose()

  # 圆形回退：圆外透明
  $rb,$rg = New-Canvas $lSize
  $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
  $path.AddEllipse(0, 0, $lSize, $lSize)
  $rg.SetClip($path)
  $rg.DrawImage($logo, 0, 0, $lSize, $lSize)
  $rg.Dispose(); $path.Dispose()
  Save-Png $rb (Join-Path $dir 'ic_launcher_round.png'); $rb.Dispose()

  # 自适应前景：logo 缩至 62% 居中（安全区 66/108），四周透明由背景色补
  $fb,$fg = New-Canvas $fSize
  $inner = [int][Math]::Round($fSize * 0.62)
  $off   = [int](($fSize - $inner) / 2)
  $fg.DrawImage($logo, $off, $off, $inner, $inner)
  $fg.Dispose(); Save-Png $fb (Join-Path $dir 'ic_launcher_foreground.png'); $fb.Dispose()
}

# 自适应图标 XML（v26+）
$anydpi = Join-Path $res 'mipmap-anydpi-v26'
New-Item -ItemType Directory -Force -Path $anydpi | Out-Null
$adaptive = @"
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
</adaptive-icon>
"@
Set-Content (Join-Path $anydpi 'ic_launcher.xml')        $adaptive -Encoding UTF8
Set-Content (Join-Path $anydpi 'ic_launcher_round.xml')  $adaptive -Encoding UTF8

# 背景色资源
$values = Join-Path $res 'values'
New-Item -ItemType Directory -Force -Path $values | Out-Null
Set-Content (Join-Path $values 'ic_launcher_background.xml') @"
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">$bgHex</color>
</resources>
"@ -Encoding UTF8

$logo.Dispose()
"OK icons ($bgHex)"
