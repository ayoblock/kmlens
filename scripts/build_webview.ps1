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

# 2f) R3：回放按钮入底栏
$t = $t.Replace(
  '  <span id="count">—</span>',
  '  <button id="playbtn" hidden>▶ 回放</button>' + "`n" + '  <span id="count">—</span>')

# 2g) R3：懒渲染——Placemark 不再即时建图层，记录元素与样式待展开/选中构建
$t = $t.Replace(@"
      } else if (ln === 'Placemark'){
        const parts = geomLayers(c, resolveStyle(c, ctx), []);
        if (!parts.length){ skipped++; continue; }        /* 無幾何，如純表格 */
        const nm = K.txt(c, 'name') || '(無名)';
        const desc = K.txt(c, 'description');
        const fg = L.featureGroup(parts);
        fg.bindPopup(popupHtml(nm, desc), {maxWidth:360, autoPan:true});
        node.group.addLayer(fg);
        const t = kmlTime(c);
        const f = {
          key: 'k' + feats.length, name: nm,
          desc: desc.replace(/<[^>]+>/g, ' ').slice(0, 400),
          tb: t.b, te: t.e, fg, folder: node, shown: true,
          kind: /Polygon/.test(parts[0] instanceof L.Polygon ? 'Polygon' : '')
                || parts.some(p => p instanceof L.Polygon) ? 'polygon'
              : (parts.some(p => p instanceof L.Polyline && !(p instanceof L.Polygon)) ? 'line' : 'point')
        };
        feats.push(f);
        node.feats.push(f);
"@, @"
      } else if (ln === 'Placemark'){
        /* 懒渲染（R3）：记录元素与样式上下文，展开/选中/播放时才经 buildFeature 建图层 */
        const nm = K.txt(c, 'name') || '(無名)';
        const desc = K.txt(c, 'description');
        const t = kmlTime(c);
        const f = {
          key: 'k' + feats.length, name: nm,
          desc: desc.replace(/<[^>]+>/g, ' ').slice(0, 400),
          descHtml: desc,
          tb: t.b, te: t.e, fg: null, folder: node, shown: true,
          kind: placemarkKind(c),
          pendingEl: c, pendingCtx: ctx, built: false
        };
        feats.push(f);
        node.feats.push(f);
"@)

# 2h) R3：文件夹展开态读取 KML <open> 标记（默认折叠的文件夹不建图层）
$t = $t.Replace(@"
        const nm = K.txt(c, 'name') || (ln === 'Document' ? '文件' : '未命名資料夾');
        const child = newNode(nm, node);
        walk(c, child);
"@, @"
        const nm = K.txt(c, 'name') || (ln === 'Document' ? '文件' : '未命名資料夾');
        const child = newNode(nm, node);
        if (K.txt(c, 'open') === '0') child.open = false;
        walk(c, child);
"@)

# 2i) R3：applyTime 对未构建要素只改状态不动图层；展开文件夹内转可见的要素即时构建
$t = $t.Replace(@"
    if (on !== f.shown){
      f.shown = on;
      if (on) f.folder.group.addLayer(f.fg);
      else f.folder.group.removeLayer(f.fg);
    }
"@, @"
    if (on !== f.shown){
      f.shown = on;
      if (f.fg){
        if (on) f.folder.group.addLayer(f.fg);
        else f.folder.group.removeLayer(f.fg);
      } else if (on && f.folder.open){
        buildFeature(f);
      }
    }
"@)

# 2j) R3：fitAll 只统计已构建图层；zoomNode 展开前构建该文件夹可见要素
$t = $t.Replace(@"
  feats.forEach(f => {
    if (!f.shown) return;
    try {
      const gb = f.fg.getBounds();
"@, @"
  feats.forEach(f => {
    if (!f.shown || !f.fg) return;
    try {
      const gb = f.fg.getBounds();
"@)
$t = $t.Replace(@"
    x.feats.forEach(f => {
      try {
        const gb = f.fg.getBounds();
"@, @"
    x.feats.forEach(f => {
      if (f.shown) buildFeature(f);
      try {
        const gb = f.fg ? f.fg.getBounds() : null;
"@)

# 2k) R3：树节点展开时构建该文件夹可见要素
$t = $t.Replace(@"
  row.querySelector('.tw').addEventListener('click', ev => {
    ev.stopPropagation();
    n.open = !n.open;
    wrap.classList.toggle('closed', !n.open);
  });
"@, @"
  row.querySelector('.tw').addEventListener('click', ev => {
    ev.stopPropagation();
    n.open = !n.open;
    wrap.classList.toggle('closed', !n.open);
    if (n.open) n.feats.forEach(f => { if (f.shown) buildFeature(f); });
  });
"@)

# 2l) R3：pickItem 先构建；全開 按钮构建全部可见
$t = $t.Replace(@"
function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
"@, @"
function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
  buildFeature(f);
"@)
$t = $t.Replace(@"
  `$('tall').onclick = () => { nodes.forEach(n => { n.checked = true; }); repaintTreeChecks(); syncFolders(); refreshTree(); refreshAll(); };
"@, @"
  `$('tall').onclick = () => { nodes.forEach(n => { n.checked = true; }); repaintTreeChecks(); syncFolders(); refreshTree(); refreshAll(); feats.forEach(f => { if (f.shown) buildFeature(f); }); };
"@)

# 2m) R3：clearAll 先停回放
$t = $t.Replace(@"
function clearAll(){
  if (map){
"@, @"
function clearAll(){
  if (typeof stopReplayIfAny === 'function') stopReplayIfAny();
  if (map){
"@)

# 2n) R3：mount 后构建展开文件夹的可见要素
$t = $t.Replace(@"
  syncFolders();
  fitAll();
"@, @"
  syncFolders();
  buildOpenFolders();
  fitAll();
"@)

# 2o) R5：pickItem 选中要素后自动收回图层侧栏
$t = $t.Replace(@"
function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
  buildFeature(f);
"@, @"
function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
  buildFeature(f);
  toggleSide(false);
"@)

# 2q) R7：pickItem 跳转保持当前缩放层级，仅平移居中，不再放大
$t = $t.Replace(@"
  const gb = f.fg.getBounds ? f.fg.getBounds() : null;
  if (gb && gb.isValid()) map.flyToBounds(gb.pad(.55), {duration:.8});
  else {
    const first = f.fg.getLayers ? f.fg.getLayers()[0] : null;
    if (first && first.getLatLng) map.flyTo(first.getLatLng(), 11, {duration:.8});
  }
"@, @"
  /* R7：保持现有层级跳转——取要素中心平移，不改 zoom */
  const gb = f.fg.getBounds ? f.fg.getBounds() : null;
  const z = map.getZoom();
  if (gb && gb.isValid()) map.flyTo(gb.getCenter(), z, {duration:.8});
  else {
    const first = f.fg.getLayers ? f.fg.getLayers()[0] : null;
    if (first && first.getLatLng) map.flyTo(first.getLatLng(), z, {duration:.8});
  }
"@)

# 2p) R5：地图上点击要素（popup 直开路径）同样收回图层侧栏 —— 直接并入 hook 节 20 buildFeature
$hook = @'

/* ===================== 19. Kmlens 原生桥（R2） ===================== */
window.__onKmlensFile = function(name, text){
  try {
    if (/\.zip$/i.test(name)){
      /* R6：zip 形态 shapefile，text 为 base64，shpjs 异步解析 */
      loadZipShapefile(name, text);
      return;
    }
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
/* ===================== 20. 懒渲染构建器（R3） ===================== */
function placemarkKind(el){
  let hasLine = false, hasPoint = false, hasPoly = false;
  (function scan(e){
    for (const ch of K.toArr(e.children)){
      switch (ch.localName){
        case 'Polygon': hasPoly = true; break;
        case 'LineString': case 'LinearRing': hasLine = true; break;
        case 'Point': hasPoint = true; break;
        case 'MultiGeometry': scan(ch); break;
        default: break;
      }
    }
  })(el);
  return hasPoly ? 'polygon' : (hasLine ? 'line' : (hasPoint ? 'point' : 'none'));
}

function buildFeature(f){
  if (f.fg) return f.fg;
  const parts = geomLayers(f.pendingEl, resolveStyle(f.pendingEl, f.pendingCtx), []);
  f.built = true;
  if (!parts.length) return null;               /* 無幾何，如純表格 */
  const fg = L.featureGroup(parts);
  fg.bindPopup(popupHtml(f.name, f.descHtml || ''), {maxWidth:360, autoPan:true});
  fg.on('click', () => toggleSide(false));
  f.fg = fg;
  if (f.shown && f.folder.checked) f.folder.group.addLayer(fg);
  return fg;
}

function buildOpenFolders(){
  nodes.forEach(n => {
    if (n !== root && n.open && n.checked)
      n.feats.forEach(f => { if (f.shown) buildFeature(f); });
  });
}

/* ===================== 21. 轨迹回放动画（R3，并入 Trip Router 逻辑） ===================== */
let replay = null;

function stopReplayIfAny(){
  if (!replay) return;
  clearInterval(replay.timer);
  replay.tracks.forEach(t => {
    try { map.removeLayer(t.marker); map.removeLayer(t.partial); } catch(e){}
  });
  replay = null;
  const btn = document.getElementById('playbtn');
  if (btn){ btn.textContent = '▶ 回放'; btn.classList.remove('on'); }
}

function startReplay(){
  if (replay){ stopReplayIfAny(); return; }
  if (typeof turf === 'undefined'){ ERR('turf 未載入，無法回放'); return; }
  const lines = feats.filter(f => f.shown && f.kind === 'line');
  if (!lines.length){ STATUS('無可回放的線要素'); return; }

  const tracks = [];
  lines.forEach(f => {
    buildFeature(f);
    if (!f.fg) return;
    const poly = f.fg.getLayers().find(l => l instanceof L.Polyline && !(l instanceof L.Polygon));
    if (!poly) return;
    const pts = poly.getLatLngs().map(ll => [ll.lng, ll.lat]);
    if (pts.length < 2) return;
    const line = turf.lineString(pts);
    const total = turf.length(line, {units:'kilometers'});
    if (total <= 0) return;
    const partial = L.polyline([], {color:'#f2a63b', weight:4, opacity:.95});
    const marker = L.circleMarker(pts[0].slice().reverse(),
      {color:'#fff', weight:2, fillColor:'#f2a63b', fillOpacity:1, radius:6});
    tracks.push({line, total, partial, marker});
    map.addLayer(partial); map.addLayer(marker);
  });
  if (!tracks.length){ STATUS('線要素均無有效軌跡'); return; }

  replay = {progress: 0, tracks, timer: null};
  const btn = document.getElementById('playbtn');
  if (btn){ btn.textContent = '■ 停止'; btn.classList.add('on'); }
  replay.timer = setInterval(() => {
    replay.progress += 0.006;
    const p = Math.min(1, replay.progress);
    replay.tracks.forEach(t => {
      const target = p * t.total;
      const at = turf.along(t.line, target, {units:'kilometers'});
      const coords = at.geometry.coordinates;
      /* 部分轨迹：按累积距离截取 */
      const segs = turf.lineSlice(turf.point(t.line.geometry.coordinates[0]), at, t.line);
      t.partial.setLatLngs(segs.geometry.coordinates.map(c => [c[1], c[0]]));
      t.marker.setLatLng([coords[1], coords[0]]);
    });
    if (p >= 1) stopReplayIfAny();
  }, 30);
}

(function initReplay(){
  const btn = document.getElementById('playbtn');
  if (!btn) return;
  document.addEventListener('click', e => {
    /* 有已构建的线要素且可见时才亮出回放入口（时间轴/图层变化后由 refreshAll 广播触发） */
    const any = feats.some(f => f.kind === 'line' && f.shown);
    btn.hidden = !any;
  }, true);
  btn.addEventListener('click', startReplay);
  const origRefresh = refreshAll;
  refreshAll = function(){ origRefresh(); const any = feats.some(f => f.kind === 'line' && f.shown); btn.hidden = !any; };
})();

/* ===================== 22. zip 形态 shapefile（R6，shpjs） ===================== */
async function loadZipShapefile(name, base64){
  try {
    if (typeof shp === 'undefined') throw new Error('shpjs 未載入');
    STATUS('解析 ' + name + ' …');
    const bin = atob(base64);
    const buf = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) buf[i] = bin.charCodeAt(i);
    let gj = await shp(buf.buffer);
    if (Array.isArray(gj)){
      gj = { type:'FeatureCollection', name:name,
             features: gj.reduce((a,c)=>a.concat(c.features||[]), []) };
    }
    if (!gj || !gj.features || !gj.features.length) throw new Error('無可解析要素');
    mount(parseGeoJSON(gj, name));
    toggleSide(true);
    STATUS('已載入 ' + name);
  } catch(e){
    window.__zipErr = (e.stack || e.message || String(e)).slice(0, 400);
    if (window.KmlensHost && window.KmlensHost.openExternalError)
      window.KmlensHost.openExternalError('shapefile 解析失敗：' + e.message);
    ERR('無法解析 ' + name + '：' + e.message);
  }
}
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

# 5b) R3：turf 本地加载（noUiSlider 之后）
$t = $t.Replace(@"
  await loadScriptSeq(['./nouislider/nouislider.min.js'])
    .catch(()=> console.warn('noUiSlider 未載入，改用原生滑桿'));
"@, @"
  await loadScriptSeq(['./nouislider/nouislider.min.js'])
    .catch(()=> console.warn('noUiSlider 未載入，改用原生滑桿'));
  await loadScriptSeq(['./turf/turf.min.js'])
    .catch(()=> console.warn('turf 未載入，軌跡回放停用'));
"@)

# 5c) R6：shpjs 本地加载（turf 之后），zip 形态 shapefile
$t = $t.Replace(@"
  await loadScriptSeq(['./turf/turf.min.js'])
    .catch(()=> console.warn('turf 未載入，軌跡回放停用'));
"@, @"
  await loadScriptSeq(['./turf/turf.min.js'])
    .catch(()=> console.warn('turf 未載入，軌跡回放停用'));
  await loadScriptSeq(['./shp/shp.min.js'])
    .catch(()=> console.warn('shpjs 未載入，zip 形態 shapefile 停用'));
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
$missing = @()
foreach ($m in 'buildOpenFolders','placemarkKind','turf\.min\.js','shp\.min\.js','loadZipShapefile','startReplay','playbtn','getCenter\(\), z,') {
  if ($t -notmatch $m) { $missing += $m }
}
if ($missing.Count -gt 0) {
  throw "R3 懒渲染/回放补丁未生效，缺失: $($missing -join ', ')"
}
if ($t -notmatch 'buildFeature\(f\);\s*toggleSide\(false\);') {
  throw "R5 pickItem 收回图层侧栏补丁未生效"
}
if ($t -notmatch "fg\.on\('click', \(\) => toggleSide\(false\)\);") {
  throw "R5 buildFeature 点击收回补丁未生效"
}

Set-Content -LiteralPath $out -Value $t -Encoding UTF8 -NoNewline
"OK -> $out ($((Get-Item $out).Length) bytes)"
