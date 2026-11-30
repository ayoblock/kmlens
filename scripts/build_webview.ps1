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

# 2c) R2：应用内「開啟檔案」走原生 SAF（KmlensHost.pickFile），浏览器环境保留 file input 兜底
$t = $t.Replace(
  "  `$('loadbtn').addEventListener('click', () => `$('filein').click());",
@"
  `$('loadbtn').addEventListener('click', () => {
    if (window.KmlensHost && window.KmlensHost.pickFile) window.KmlensHost.pickFile();
    else `$('filein').click();
  });
"@)

# 2d) R2：原生喂入文件 / 最近文件注入点（追加到主脚本末尾）
$hook = @'

/* ===================== 19. Kmlens 原生桥（R2） ===================== */
window.__onKmlensFile = function(name, text){
  try {
    const parsed = parseData(text, name);
    mount(parsed);
    toggleSide(true);
  } catch(e){
    ERR('無法載入 ' + name + '：' + e.message);
    if (window.KmlensHost && window.KmlensHost.openExternalError)
      window.KmlensHost.openExternalError('解析失敗：' + e.message);
  }
};
window.__onKmlensCancel = function(){ STATUS('已取消選擇'); };

(function initRecents(){
  if (!window.KmlensHost || !window.KmlensHost.getRecents) return;
  const btn = document.createElement('button');
  btn.id = 'recentsbtn';
  btn.textContent = '最近';
  btn.title = '最近開啟的檔案';
  $('bar').insertBefore(btn, $('attr'));
  btn.addEventListener('click', () => {
    let items = [];
    try { items = JSON.parse(KmlensHost.getRecents()); } catch(e){}
    if (!items.length){ STATUS('尚無最近檔案'); return; }
    const box = document.createElement('div');
    box.style.cssText = 'position:fixed;inset:0;z-index:7000;background:rgba(13,17,23,.9);display:flex;align-items:center;justify-content:center';
    const menu = document.createElement('div');
    menu.style.cssText = 'background:#161b22;border:1px solid #30363d;border-radius:10px;padding:8px;min-width:260px;max-width:80vw;max-height:60vh;overflow:auto';
    items.forEach(it => {
      const row = document.createElement('button');
      row.textContent = it.displayName;
      row.style.cssText = 'display:block;width:100%;text-align:left;background:none;border:0;color:#c9d1d9;padding:8px 10px;font-size:12.5px;border-radius:6px;cursor:pointer;white-space:nowrap;overflow:hidden;text-overflow:ellipsis';
      row.addEventListener('mouseenter', () => row.style.background = '#21262d');
      row.addEventListener('mouseleave', () => row.style.background = 'none');
      row.addEventListener('click', () => { box.remove(); KmlensHost.openRecent(it.uri); });
      menu.appendChild(row);
    });
    const close = document.createElement('button');
    close.textContent = '關閉';
    close.style.cssText = 'display:block;width:100%;margin-top:6px;background:#21262d;border:1px solid #30363d;color:#9aa4b2;padding:6px;border-radius:6px;cursor:pointer';
    close.addEventListener('click', () => box.remove());
    menu.appendChild(close);
    box.appendChild(menu);
    box.addEventListener('click', e => { if (e.target === box) box.remove(); });
    document.body.appendChild(box);
  });
})();
'@
$t = $t.Replace("</script>`n</body>", "$hook`n</script>`n</body>")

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
if ($t -notmatch "__onKmlensFile" -or $t -notmatch "recentsbtn" -or $t -notmatch "KmlensHost\.pickFile") {
  throw "R2 桥接补丁未生效"
}

Set-Content -LiteralPath $out -Value $t -Encoding UTF8 -NoNewline
"OK -> $out ($((Get-Item $out).Length) bytes)"
