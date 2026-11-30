#!/usr/bin/env bash
# 从 legacy/Local KML.html 回灌生成 app/src/main/assets/kmlens/index.html
# R8：PowerShell 版本迁移为 shell（文本替换由内嵌 Python3 执行，语义与 PS 版等价）
# 用法：bash scripts/build_webview.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export KMLENS_ROOT="$ROOT"
/usr/bin/python3 - <<'PY'
import os, re, pathlib
root = pathlib.Path(os.environ['KMLENS_ROOT'])
tpl  = root / 'legacy' / 'Local KML.html'
out  = root / 'app' / 'src' / 'main' / 'assets' / 'kmlens' / 'index.html'
t = tpl.read_text(encoding='utf-8')

def rep(old, new, label):
    global t
    if old not in t:
        raise SystemExit('替换目标未找到[%s]：%r' % (label, old[:80]))
    t = t.replace(old, new, 1)

# 1) 默认数据：内置示例；解析推迟到 L 就绪
rep("const DEFAULT_FILES = ['maya_1491.kml', 'maya_1491.geojson'];",
    "const DEFAULT_FILES = ['data/sample.kml'];", '1a')
rep("  const dataPromise = fetchDefault().catch(e => e);", """  const dataPromise = (async () => {
    for (let i = 0; i < 200 && typeof L === 'undefined'; i++)
      await new Promise(r => setTimeout(r, 50));
    if (typeof L === 'undefined') throw new Error('Leaflet 未就绪');
    return fetchDefault();
  })().catch(e => e);""", '1b')

# 2b) 初始年份向下取整
rep("    year = Math.round(max - 1);", "    year = Math.floor(hi);", '2b')

# 2c) 开启文件走原生 SAF
rep("  $('loadbtn').addEventListener('click', () => $('filein').click());", """  $('loadbtn').addEventListener('click', () => {
    if (window.KmlensHost && window.KmlensHost.pickFile) window.KmlensHost.pickFile();
    else $('filein').click();
  });""", '2c')

# 2f) 回放按钮
rep('  <span id="count">—</span>',
    '  <button id="playbtn" hidden>▶ 回放</button>\n  <span id="count">—</span>', '2f')

# 2g) 懒渲染
rep("""      } else if (ln === 'Placemark'){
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
""", """      } else if (ln === 'Placemark'){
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
""", '2g')

# 2h) 文件夹 open 标记
rep("""        const nm = K.txt(c, 'name') || (ln === 'Document' ? '文件' : '未命名資料夾');
        const child = newNode(nm, node);
        walk(c, child);
""", """        const nm = K.txt(c, 'name') || (ln === 'Document' ? '文件' : '未命名資料夾');
        const child = newNode(nm, node);
        if (K.txt(c, 'open') === '0') child.open = false;
        walk(c, child);
""", '2h')

# 2i) applyTime
rep("""    if (on !== f.shown){
      f.shown = on;
      if (on) f.folder.group.addLayer(f.fg);
      else f.folder.group.removeLayer(f.fg);
    }
""", """    if (on !== f.shown){
      f.shown = on;
      if (f.fg){
        if (on) f.folder.group.addLayer(f.fg);
        else f.folder.group.removeLayer(f.fg);
      } else if (on && f.folder.open){
        buildFeature(f);
      }
    }
""", '2i')

# 2j) fitAll / zoomNode
rep("""  feats.forEach(f => {
    if (!f.shown) return;
    try {
      const gb = f.fg.getBounds();
""", """  feats.forEach(f => {
    if (!f.shown || !f.fg) return;
    try {
      const gb = f.fg.getBounds();
""", '2j1')
rep("""    x.feats.forEach(f => {
      try {
        const gb = f.fg.getBounds();
""", """    x.feats.forEach(f => {
      if (f.shown) buildFeature(f);
      try {
        const gb = f.fg ? f.fg.getBounds() : null;
""", '2j2')

# 2k) 树展开构建
rep("""  row.querySelector('.tw').addEventListener('click', ev => {
    ev.stopPropagation();
    n.open = !n.open;
    wrap.classList.toggle('closed', !n.open);
  });
""", """  row.querySelector('.tw').addEventListener('click', ev => {
    ev.stopPropagation();
    n.open = !n.open;
    wrap.classList.toggle('closed', !n.open);
    if (n.open) n.feats.forEach(f => { if (f.shown) buildFeature(f); });
  });
""", '2k')

# 2l) pickItem 先构建 / 全开构建
rep("""function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
""", """function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
  buildFeature(f);
""", '2l1')
rep("  $('tall').onclick = () => { nodes.forEach(n => { n.checked = true; }); repaintTreeChecks(); syncFolders(); refreshTree(); refreshAll(); };",
    "  $('tall').onclick = () => { nodes.forEach(n => { n.checked = true; }); repaintTreeChecks(); syncFolders(); refreshTree(); refreshAll(); feats.forEach(f => { if (f.shown) buildFeature(f); }); };", '2l2')

# 2m) clearAll 停回放
rep("""function clearAll(){
  if (map){
""", """function clearAll(){
  if (typeof stopReplayIfAny === 'function') stopReplayIfAny();
  if (map){
""", '2m')

# 2n) mount 构建展开文件夹
rep("""  syncFolders();
  fitAll();
""", """  syncFolders();
  buildOpenFolders();
  fitAll();
""", '2n')

# 2o) pickItem 收回侧栏
rep("""function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
  buildFeature(f);
""", """function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
  buildFeature(f);
  toggleSide(false);
""", '2o')

# 2q) R7 保持缩放层级
rep("""  const gb = f.fg.getBounds ? f.fg.getBounds() : null;
  if (gb && gb.isValid()) map.flyToBounds(gb.pad(.55), {duration:.8});
  else {
    const first = f.fg.getLayers ? f.fg.getLayers()[0] : null;
    if (first && first.getLatLng) map.flyTo(first.getLatLng(), 11, {duration:.8});
  }
""", """  /* R7：保持现有层级跳转——取要素中心平移，不改 zoom */
  const gb = f.fg.getBounds ? f.fg.getBounds() : null;
  const z = map.getZoom();
  if (gb && gb.isValid()) map.flyTo(gb.getCenter(), z, {duration:.8});
  else {
    const first = f.fg.getLayers ? f.fg.getLayers()[0] : null;
    if (first && first.getLatLng) map.flyTo(first.getLatLng(), z, {duration:.8});
  }
""", '2q')

# 2r) R8：点击地图空白处关闭图层侧栏（map 初始化后立即绑定）
rep("""  map = L.map('map', {
    center:[17.2,-90.2], zoom:6, minZoom:2, maxZoom:20,
    zoomControl:false, attributionControl:false, preferCanvas:true
  });
""", """  map = L.map('map', {
    center:[17.2,-90.2], zoom:6, minZoom:2, maxZoom:20,
    zoomControl:false, attributionControl:false, preferCanvas:true
  });
  /* R8：点击地图空白处关闭图层侧栏（要素点击仍由 fg click 处理） */
  map.on('click', () => { if (typeof toggleSide === 'function') toggleSide(false); });
""", '2r')

# ===== R9：格式扩展内核补丁（2s）=====

# 2s-1) GeoJSONSeq / NDJSON 依副档名逐行解析
rep("""function parseData(txt, name){
  const s = txt.replace(/^\\uFEFF/, '').trim();
  if (s.charAt(0) === '<') return parseKml(s, name);
""", """function parseData(txt, name){
  const s = txt.replace(/^\\uFEFF/, '').trim();
  if (s.charAt(0) === '<') return parseKml(s, name);
  if (/\\.(geojsonl|ndjson|jsonl)$/i.test(name || '')) return parseGeoJsonSeq(s, name);
""", '2s-1')

# 2s-2) GeoJSON 要素属性表（CSV / GPX / GPKG / shapefile 属性可见）
rep("""    const fg = L.featureGroup(parts);
    fg.bindPopup(popupHtml(nm, p.note || ''), {maxWidth:360, autoPan:true});""",
"""    const fg = L.featureGroup(parts);
    fg.bindPopup(popupHtml(nm, [p.desc, p.note].filter(Boolean).join(' · ') + propsTable(p)), {maxWidth:360, autoPan:true});""", '2s-2')

# 2s-3) GeoJSON 要素描述补 desc
rep("""      desc: [p.polity, p.region, p.note].filter(Boolean).join(' · '),""",
"""      desc: [p.desc, p.polity, p.region, p.note].filter(Boolean).join(' · '),""", '2s-3')

# 2s-4) gx:Track / gx:MultiTrack 航迹 + data: 内嵌图标
rep("""      case 'Point': {
        const co = parseCoords(K.txt(c, 'coordinates'));
        if (co.length) out.push(L.circleMarker([co[0][1], co[0][0]], pointStyle(st)));
        break;
      }""",
"""      case 'Track': {
        const tr = gxTrack(c);
        if (tr) out.push(L.polyline(tr.latlngs, lineStyle(st)));
        break;
      }
      case 'MultiTrack': {
        for (const t of K.els(c, 'Track')){
          const tr = gxTrack(t);
          if (tr) out.push(L.polyline(tr.latlngs, lineStyle(st)));
        }
        break;
      }
      case 'Point': {
        const co = parseCoords(K.txt(c, 'coordinates'));
        if (co.length){
          const href = st.iconHref || '';
          if (/^data:image\\//i.test(href)){
            const sz = Math.max(12, Math.min(48, Math.round(24 * (st.scale || 1))));
            out.push(L.marker([co[0][1], co[0][0]], {
              icon: L.icon({iconUrl: href, iconSize:[sz, sz], iconAnchor:[sz/2, sz/2]})
            }));
          } else {
            out.push(L.circleMarker([co[0][1], co[0][0]], pointStyle(st)));
          }
        }
        break;
      }""", '2s-4')

# 2s-5) IconStyle 的 Icon/href（仅 data: 内嵌图标生效，KMZ 相对路径需资产管线，留待后续轮次）
rep("""  const is = K.first(el, 'IconStyle');
  if (is){
    const c = kmlColor(K.txt(is, 'color')); if (c) out.icon = c;
    const sc = parseFloat(K.txt(is, 'scale')); if (isFinite(sc)) out.scale = sc;
  }""",
"""  const is = K.first(el, 'IconStyle');
  if (is){
    const c = kmlColor(K.txt(is, 'color')); if (c) out.icon = c;
    const sc = parseFloat(K.txt(is, 'scale')); if (isFinite(sc)) out.scale = sc;
    /* 修复：IconStyle 可能不含 <Icon>，K.txt(null,...) 会读 null.children 崩溃（真机堆栈实证） */
    const ic = K.first(is, 'Icon');
    const href = ic ? K.txt(ic, 'href') : '';
    if (href) out.iconHref = href;
  }""", '2s-5')

# 2s-6) PolyStyle outline=0 生效
rep("""function polyStyle(st){
  const s = st.stroke, f = st.fill;
  return {
    color: css(s) || DEF_POLY.color,""",
"""function polyStyle(st){
  const s = st.stroke, f = st.fill;
  return {
    stroke: st.outline !== false,
    color: css(s) || DEF_POLY.color,""", '2s-6')

# 2s-7) KML ExtendedData 展示（Data / SimpleData）
rep("""          desc: desc.replace(/<[^>]+>/g, ' ').slice(0, 400),
          descHtml: desc,""",
"""          desc: (desc + ' ' + xdPlain(c)).replace(/<[^>]+>/g, ' ').trim().slice(0, 400),
          descHtml: desc + xdHtml(c),""", '2s-7')

# 2s-8) gx:Track 航迹时间进年份时间轴（when 序列首末）
rep("""  if (b == null && e != null) b = e;
  if (e == null && b != null) e = b;
  return {b, e};
}""",
"""  if (b == null && e == null){
    /* R9：gx:Track 航迹时间取 when 序列首末 */
    const tracks = [];
    (function scan(e){
      for (const ch of K.toArr(e.children)){
        if (ch.localName === 'Track') tracks.push(ch);
        else scan(ch);
      }
    })(pm);
    for (const t of tracks){
      const whens = K.els(t, 'when');
      if (!whens.length) continue;
      const b0 = decimalYear(whens[0].textContent.trim());
      const e0 = decimalYear(whens[whens.length - 1].textContent.trim());
      if (b0 != null) b = b0;
      if (e0 != null) e = e0;
    }
  }
  if (b == null && e != null) b = e;
  if (e == null && b != null) e = b;
  return {b, e};
}""", '2s-8')

# 2s-9) GeoJSON 要素命名回退（shapefile 的 DBF 欄位名千奇百怪，無 name 欄位時啟發式取名）
rep("""    const nm = p.name || '(無名)';""",
"""    const nm = featName(p, i);""", '2s-9')

# hook 19-22
hook = '''
/* ===================== 19. Kmlens 原生桥（R2） ===================== */
window.__onKmlensFile = function(name, text){
  try {
    if (/\\.zip$/i.test(name)){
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
        case 'Track': case 'MultiTrack': hasLine = true; break;   /* R9：gx:Track 航迹视为线要素 */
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

/* ===================== 23. R9 格式扩展 ===================== */
/* ---------- 23.1 GeoJSONSeq / NDJSON（逐行解析） ---------- */
function parseGeoJsonSeq(text, fname){
  const lines = text.split('\\n').map(s => s.trim()).filter(s => s);
  const feats = [];
  let bad = 0;
  for (const line of lines){
    try {
      const j = JSON.parse(line);
      if (!j || typeof j !== 'object'){ bad++; continue; }
      if (j.type === 'Feature') feats.push(j);
      else if (j.type === 'FeatureCollection' && Array.isArray(j.features)) feats.push(...j.features);
      else bad++;
    } catch(e){ bad++; }
  }
  if (!feats.length) throw new Error('無可解析要素' + (bad ? '（壞行 ' + bad + '）' : ''));
  const gj = { type:'FeatureCollection', name:fname || 'GeoJSONSeq', features:feats };
  const parsed = parseGeoJSON(gj, fname);
  parsed.skipped = bad;
  return parsed;
}

/* ---------- 23.2 GeoJSON 要素属性表 ---------- */
function propsTable(p){
  const skip = {layer:1, name:1, desc:1, note:1, polity:1, region:1, times:1, times_truncated:1};
  const rows = [];
  for (const k in p){
    if (skip[k]) continue;
    const v = p[k];
    if (v === null || v === undefined || v === '') continue;
    if (Array.isArray(v) || typeof v === 'object') continue;
    rows.push([k, String(v)]);
  }
  if (!rows.length) return '';
  return '<table>' + rows.map(r => '<tr><th>' + esc(r[0]) + '</th><td>' + esc(r[1]) + '</td></tr>').join('') + '</table>';
}

/* ---------- 23.3 gx:Track 航迹（when 与 gx:coord 按序配对） ---------- */
function gxTrack(el){
  const whens = K.els(el, 'when');
  const coords = K.els(el, 'coord');
  const n = Math.min(whens.length, coords.length);
  if (n < 2) return null;
  const latlngs = [], times = [];
  for (let i = 0; i < n; i++){
    const parts = (coords[i].textContent || '').trim().split(/\\s+/);
    const lon = parseFloat(parts[0]), lat = parseFloat(parts[1]);
    if (!isFinite(lon) || !isFinite(lat)) continue;
    latlngs.push([lat, lon]);
    times.push((whens[i].textContent || '').trim());
  }
  if (latlngs.length < 2) return null;
  return {latlngs:latlngs, times:times};
}

/* ---------- 23.4 KML ExtendedData（Data / SimpleData） ---------- */
function extendedData(pm){
  const rows = [];
  for (const d of K.els(pm, 'ExtendedData')){
    for (const x of K.toArr(d.children)){
      if (x.localName === 'Data'){
        const nm = x.getAttribute('name') || '';
        const v = K.txt(x, 'value') || (x.textContent || '').trim();
        if (nm || v) rows.push([nm, v]);
      } else if (x.localName === 'SchemaData'){
        for (const sd of K.els(x, 'SimpleData')){
          const nm = sd.getAttribute('name') || '';
          const v = (sd.textContent || '').trim();
          if (nm || v) rows.push([nm, v]);
        }
      }
    }
  }
  return rows;
}
function xdHtml(pm){
  const rows = extendedData(pm);
  if (!rows.length) return '';
  return '<table>' + rows.map(r => '<tr><th>' + esc(r[0]) + '</th><td>' + esc(r[1]) + '</td></tr>').join('') + '</table>';
}
function xdPlain(pm){
  return extendedData(pm).map(r => (r[0] ? r[0] + '：' : '') + r[1]).join('；');
}

/* ---------- 23.4b 要素命名启发式（R9：shapefile 的 DBF 欄位名多樣） ---------- */
/* 優先順序：p.name → 常见名称欄位（大小寫不敏感）→ 第一個非空文字欄位 → 編號 */
const NAME_KEYS = ['name', 'title', 'label', 'nam', 'nname', 'name_chn', 'name_chinese',
                   '名稱', '名稱繁體', '名', '標題', '标题', 'objname', 'objectname',
                   'alias', 'text', 'caption', 'station', 'place', 'locname', 'geoname'];
function featName(p, i){
  if (p && p.name) return String(p.name);
  if (!p) return '要素 ' + (i + 1);
  const lower = {};
  for (const k in p) lower[k.toLowerCase()] = p[k];
  for (const k of NAME_KEYS){
    const v = lower[k.toLowerCase()];
    if (v !== undefined && v !== null && String(v).trim() !== '') return String(v).trim();
  }
  /* DBF 常見後綴：*_LABEL / *_NAME / *_CH / *_FT */
  for (const k in p){
    if (/(?:^|_)(label|name|nm)(?:_|$)/i.test(k)){
      const v = p[k];
      if (v !== undefined && v !== null && String(v).trim() !== '') return String(v).trim();
    }
  }
  /* 退而求其次：任一非空文字欄位（數字不算） */
  for (const k in p){
    const v = p[k];
    if (v === undefined || v === null || v === '') continue;
    if (Array.isArray(v) || typeof v === 'object') continue;
    const s = String(v).trim();
    if (s && !/^-?\\d+(\\.\\d+)?$/.test(s)) return s;
  }
  return '要素 ' + (i + 1);
}

/* ---------- 23.5 shapefile 散档案（sidecar 组件由原生侧组装后交 shpjs） ---------- */
function b64buf(b64){
  const bin = atob(b64 || '');
  const buf = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) buf[i] = bin.charCodeAt(i);
  return buf.buffer;
}
window.__onKmlensShapefile = function(name, shpB64, dbfB64, cpg, prj){
  (async function(){
    try {
      if (typeof shp === 'undefined') throw new Error('shpjs 未載入');
      STATUS('解析 ' + name + ' …');
      const payload = { shp: b64buf(shpB64) };
      if (dbfB64) payload.dbf = b64buf(dbfB64);
      if (cpg) payload.cpg = cpg;
      if (prj) payload.prj = prj;
      let gj = await shp(payload);
      if (Array.isArray(gj)){
        gj = { type:'FeatureCollection', name:name,
               features: gj.reduce((a,c) => a.concat(c.features || []), []) };
      }
      if (!gj || !gj.features || !gj.features.length) throw new Error('無可解析要素');
      mount(parseGeoJSON(gj, name));
      toggleSide(true);
      STATUS('已載入 ' + name + '：' + gj.features.length + ' 個要素');
    } catch(e){
      window.__shpErr = (e.stack || e.message || String(e)).slice(0, 400);
      if (window.KmlensHost && window.KmlensHost.openExternalError)
        window.KmlensHost.openExternalError('shapefile 解析失敗：' + e.message);
      ERR('無法解析 ' + name + '：' + e.message);
    }
  })();
};
'''
rep('</script>\n</body>', hook + '\n</script>\n</body>', 'hook')

# CSS / JS 本地化
rep("""  await loadCssSeq([
    'https://unpkg.com/leaflet@1.9.4/dist/leaflet.css',
    'https://cdn.jsdelivr.net/npm/leaflet@1.9.4/dist/leaflet.css',
    'https://cdnjs.cloudflare.com/ajax/libs/leaflet/1.9.4/leaflet.css'
  ]).catch(() => console.warn('Leaflet CSS 未載入，使用兜底樣式'));
""", """  await loadCssSeq(['./leaflet/leaflet.css'])
    .catch(() => console.warn('Leaflet CSS 未載入，使用兜底樣式'));
""", '3')
rep("""    await loadScriptSeq([
      'https://unpkg.com/leaflet@1.9.4/dist/leaflet.js',
      'https://cdn.jsdelivr.net/npm/leaflet@1.9.4/dist/leaflet.js',
      'https://cdnjs.cloudflare.com/ajax/libs/leaflet/1.9.4/leaflet.js'
    ]);
""", """    await loadScriptSeq(['./leaflet/leaflet.js']);
""", '4')
rep("""  await loadCssSeq([
    'https://cdn.jsdelivr.net/npm/nouislider@15.7.0/dist/nouislider.min.css',
    'https://unpkg.com/nouislider@15.7.0/dist/nouislider.min.css'
  ]).catch(()=>{});
""", """  await loadCssSeq(['./nouislider/nouislider.min.css']).catch(()=>{});
""", '5css')
rep("""  await loadScriptSeq([
    'https://cdn.jsdelivr.net/npm/nouislider@15.7.0/dist/nouislider.min.js',
    'https://unpkg.com/nouislider@15.7.0/dist/nouislider.min.js',
    'https://cdnjs.cloudflare.com/ajax/libs/noUiSlider/15.7.0/nouislider.min.js'
  ]).catch(()=> console.warn('noUiSlider 未載入，改用原生滑桿'));
""", """  await loadScriptSeq(['./nouislider/nouislider.min.js'])
    .catch(()=> console.warn('noUiSlider 未載入，改用原生滑桿'));
""", '5js')
rep("""  await loadScriptSeq(['./nouislider/nouislider.min.js'])
    .catch(()=> console.warn('noUiSlider 未載入，改用原生滑桿'));
""", """  await loadScriptSeq(['./nouislider/nouislider.min.js'])
    .catch(()=> console.warn('noUiSlider 未載入，改用原生滑桿'));
  await loadScriptSeq(['./turf/turf.min.js'])
    .catch(()=> console.warn('turf 未載入，軌跡回放停用'));
""", '5b')
rep("""  await loadScriptSeq(['./turf/turf.min.js'])
    .catch(()=> console.warn('turf 未載入，軌跡回放停用'));
""", """  await loadScriptSeq(['./turf/turf.min.js'])
    .catch(()=> console.warn('turf 未載入，軌跡回放停用'));
  await loadScriptSeq(['./shp/shp.min.js'])
    .catch(()=> console.warn('shpjs 未載入，zip 形態 shapefile 停用'));
""", '5c')

# 校验
leftover = re.findall(r"https://(?:unpkg\.com|cdn\.jsdelivr\.net|cdnjs\.cloudflare\.com)/[^'\"]*\.(?:js|css)", t)
if leftover:
    raise SystemExit('仍有 %d 处 CDN js/css 引用未替换' % len(leftover))
for pat in [r'\./leaflet/leaflet\.js', r'data/sample\.kml', r'__onKmlensFile',
            r'recentsbtn', r'KmlensHost\.pickFile']:
    if not re.search(pat, t): raise SystemExit('替换未生效或桥接补丁缺失: ' + pat)
missing = [m for m in ['buildOpenFolders','placemarkKind','turf\\.min\\.js','shp\\.min\\.js',
                       'loadZipShapefile','startReplay','playbtn','getCenter\\(\\), z,']
           if not re.search(m, t)]
if missing: raise SystemExit('R3 懒渲染/回放补丁缺失: ' + ', '.join(missing))
if not re.search(r'buildFeature\(f\);\s*toggleSide\(false\);', t):
    raise SystemExit('R5 pickItem 收回图层侧栏补丁未生效')
if not re.search(r"fg\.on\('click', \(\) => toggleSide\(false\)\);", t):
    raise SystemExit('R5 buildFeature 点击收回补丁未生效')
if not re.search(r"map\.on\('click', \(\) => \{ if \(typeof toggleSide === 'function'\) toggleSide\(false\); \}\);", t):
    raise SystemExit('R8 空白点击关闭侧栏补丁未生效')
# R9：格式扩展补丁校验
for pat in [r'parseGeoJsonSeq', r'__onKmlensShapefile', r'gxTrack', r'propsTable',
            r'extendedData', r'iconHref', r'stroke: st\.outline !== false']:
    if not re.search(pat, t): raise SystemExit('R9 格式扩展补丁缺失: ' + pat)
if 'geojsonl|ndjson|jsonl' not in t or 'parseGeoJsonSeq(s, name)' not in t:
    raise SystemExit('R9 GeoJSONSeq 派发补丁未生效')
if 'featName(p, i)' not in t or 'function featName(' not in t:
    raise SystemExit('R9 要素命名启发式补丁未生效')

out.write_text(t, encoding='utf-8')
print('OK -> %s (%d bytes)' % (out, out.stat().st_size))
PY
