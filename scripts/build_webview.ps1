# 从 legacy/Local KML.html 回灌生成 app/src/main/assets/kmlens/index.html
# R1：CDN 依赖替换为本地 assets 相对路径；默认数据改为内置示例 sample.kml。
# 用法：pwsh scripts/build_webview.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$tpl  = Join-Path $root 'legacy\Local KML.html'
$out  = Join-Path $root 'app\src\main\assets\kmlens\index.html'

$t = Get-Content -LiteralPath $tpl -Raw -Encoding UTF8

# 1) 默认数据：内置示例；解析推迟到 L（leaflet）就绪之后，避免本地资产加载过快引发 L 未定义竞态
$t = $t.Replace(
  "const DEFAULT_FILES = ['maya_1491.kml', 'maya_1491.geojson'];",
  "const DEFAULT_FILES = ['data/sample.kml'];")
$t = $t.Replace(
  "  const dataPromise = fetchDefault().catch(e => e);",
@"
  const dataPromise = (async () => {
    for (let i = 0; i < 200 && typeof L === 'undefined'; i++)
      await new Promise(r => setTimeout(r, 50));
    if (typeof L === 'undefined') throw new Error('Leaflet 未就绪');
    return fetchDefault();
  })().catch(e => e);
"@)

# 2b) 初始年份：取数据实际上界向下取整（原 max-1 落在外扩 10 年的轴端，初始视图 0 要素可见）
$t = $t.Replace(
  "    year = Math.round(max - 1);",
  "    year = Math.floor(hi);")

# 2) Leaflet CSS：CDN 数组 → 本地单路径
$t = $t.Replace(@"
  await loadCssSeq([
    'https://unpkg.com/leaflet@1.9.4/dist/leaflet.css',
    'https://cdn.jsdelivr.net/npm/leaflet@1.9.4/dist/leaflet.css',
    'https://cdnjs.cloudflare.com/ajax/libs/leaflet/1.9.4/leaflet.css'
  ]).catch(() => console.warn('Leaflet CSS 未載入，使用兜底樣式'));
"@, @"
  await loadCssSeq(['./leaflet/leaflet.css'])
    .catch(() => console.warn('Leaflet CSS 未載入，使用兜底樣式'));
"@)

# 3) Leaflet JS
$t = $t.Replace(@"
    await loadScriptSeq([
      'https://unpkg.com/leaflet@1.9.4/dist/leaflet.js',
      'https://cdn.jsdelivr.net/npm/leaflet@1.9.4/dist/leaflet.js',
      'https://cdnjs.cloudflare.com/ajax/libs/leaflet/1.9.4/leaflet.js'
    ]);
"@, @"
    await loadScriptSeq(['./leaflet/leaflet.js']);
"@)

# 4) noUiSlider CSS
$t = $t.Replace(@"
  await loadCssSeq([
    'https://cdn.jsdelivr.net/npm/nouislider@15.7.0/dist/nouislider.min.css',
    'https://unpkg.com/nouislider@15.7.0/dist/nouislider.min.css'
  ]).catch(()=>{});
"@, @"
  await loadCssSeq(['./nouislider/nouislider.min.css']).catch(()=>{});
"@)

# 5) noUiSlider JS
$t = $t.Replace(@"
  await loadScriptSeq([
    'https://cdn.jsdelivr.net/npm/nouislider@15.7.0/dist/nouislider.min.js',
    'https://unpkg.com/nouislider@15.7.0/dist/nouislider.min.js',
    'https://cdnjs.cloudflare.com/ajax/libs/noUiSlider/15.7.0/nouislider.min.js'
  ]).catch(()=> console.warn('noUiSlider 未載入，改用原生滑桿'));
"@, @"
  await loadScriptSeq(['./nouislider/nouislider.min.js'])
    .catch(()=> console.warn('noUiSlider 未載入，改用原生滑桿'));
"@)

# 校验：产物不得残留 CDN 脚本引用
$leftover = [regex]::Matches($t, "https://(unpkg\.com|cdn\.jsdelivr\.net|cdnjs\.cloudflare\.com)/[^'`"]*\.(js|css)")
if ($leftover.Count -gt 0) {
  throw "仍有 $($leftover.Count) 处 CDN js/css 引用未替换，请核对模板差异"
}
if ($t -notmatch "\./leaflet/leaflet\.js" -or $t -notmatch "data/sample\.kml") {
  throw "替换未生效，请核对模板文本"
}

Set-Content -LiteralPath $out -Value $t -Encoding UTF8 -NoNewline
"OK -> $out ($((Get-Item $out).Length) bytes)"
