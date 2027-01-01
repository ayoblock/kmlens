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
        /* 懒渲染（R3，R30 修正）：记录元素与样式上下文，勾选/选中/播放时才经 buildFeature 建图层；折叠不再隐藏要素 */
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
      } else if (on && f.folder.checked){   /* R30：折叠不隐藏要素 */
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

# 2n) mount 构建勾选文件夹（R30：原为 buildOpenFolders，折叠不再隐藏要素）
rep("""  syncFolders();
  fitAll();
""", """  syncFolders();
  buildCheckedFolders();
  fitAll();
""", '2n')

# 3f-1) 勾选补建（R30）：勾选未构建要素所在文件夹时补建（挂载后手动勾选的场景）
rep("""  cb.addEventListener('change', () => {
    setNodeChecked(n, cb.checked, true);
    syncFolders();
    refreshTree();
    refreshAll();
  });
""", """  cb.addEventListener('change', () => {
    setNodeChecked(n, cb.checked, true);
    syncFolders();
    if (cb.checked) buildNodeFeats(n);   /* R30：補建未構建要素 */
    refreshTree();
    refreshAll();
  });
""", '3f-1')

# 3f-2) 反选补建（R30）：反选后新勾选的文件夹可能含未构建要素（buildFeature 幂等）
rep("""  $('tinv').onclick = () => {
    nodes.forEach(n => { if (n.parent) n.checked = !n.checked; });
    repaintTreeChecks(); syncFolders(); refreshTree(); refreshAll();
  };
""", """  $('tinv').onclick = () => {
    nodes.forEach(n => { if (n.parent) n.checked = !n.checked; });
    repaintTreeChecks(); syncFolders();
    feats.forEach(f => { if (f.shown) buildFeature(f); });   /* R30：補建未構建要素 */
    refreshTree(); refreshAll();
  };
""", '3f-2')

# 2o) pickItem 收回侧栏（R18 起受钉住守卫）
rep("""function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
  buildFeature(f);
""", """function pickItem(k){
  const f = byKey.get(k);
  if (!f) return;
  buildFeature(f);
  if (!sidePinned) toggleSide(false);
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
  /* R8：点击地图空白处关闭图层侧栏（要素点击仍由 fg click 处理）；R18 钉住时不停用 */
  map.on('click', () => { if (typeof toggleSide === 'function' && !sidePinned) toggleSide(false); });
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

# 2t-1) 底图扩展（R11）：離線經緯網格 + 天地图官方 WGS84（影像 img_w + 中文注记 cia_w）
rep("""  {id:'street',  label:'街道', mnz:18,
   url:'https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}'}
];""",
"""  {id:'street',   label:'街道', mnz:18,
   url:'https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}'},
  /* 2t（R11）：離線模式（零网络零资产，纯色底 + 经纬网格，无任何政区表达） */
  {id:'offline', label:'離線', mnz:0, url:null},
  /* 2t（R11）：天地图官方底图（WGS84 与资料坐标完全对齐），Key 经对话框填入后存 localStorage；R12 标签由「天地影像」改「天地图」 */
  {id:'tdtimg',  label:'天地图', mnz:18, tdt:['img_w','cia_w']}
];""", '2t-1')

# 2t-2) setBasemap 重构：offline 分支（网格）/ tdt 分支（双层瓦片 + Key 流程）/ Esri 分支（per-bm 归属行）
rep("""function setBasemap(i){
  const bm = BASEMAPS[i] || BASEMAPS[0];
  bmIndex = BASEMAPS.indexOf(bm);
  if (baseLayer) map.removeLayer(baseLayer);
  baseLayer = L.tileLayer(bm.url, {maxNativeZoom:bm.mnz, maxZoom:20, minZoom:2, attribution:ESRI_ATTR});
  baseLayer.on('tileerror', onTileError);
  baseLayer.addTo(map);
  $('bmtxt').textContent = bm.label;
  document.querySelectorAll('#bmm button[data-bm]').forEach(b =>
    b.setAttribute('aria-selected', String(b.dataset.bm === bm.id)));
}""",
"""let baseAnno = null, grat = null, tdtPending = null, world = null;
const TDT_KEY = 'kmlens_tdt_tk';
/* 2t-6（R12）：離線世界陆块——Natural Earth 110m land（纯大陆轮廓，无任何国界政区，202KB 离线资产） */
function loadWorld(cb){
  if (world){ cb(); return; }
  fetch('./geo/ne110m_land.json').then(r => r.json()).then(gj => {
    world = L.geoJSON(gj, {interactive:false, pane:'worldpane',
      style: () => ({color:'#3d4653', weight:1, fillColor:'#1a222c', fillOpacity:1})});
    cb();
  }).catch(() => cb());
}
const ESRI_ATTR_HTML = '底圖 © <a href="https://www.esri.com/" target="_blank" rel="noopener">Esri</a> — Source: Esri, Maxar, Earthstar Geographics, and the GIS User Community';
function buildGraticule(){
  /* 自适应间隔：按当前视野经度跨度从 1-2-5 阶梯选步长（约 6~12 条线），zoomend 时重建 */
  const b = map.getBounds(), w = b.getWest(), e = b.getEast(), s = b.getSouth(), n = b.getNorth();
  const span = Math.max(e - w, 0.0001);
  const steps = [30,20,10,5,2,1,0.5,0.2,0.1,0.05,0.02,0.01,0.005,0.002,0.001,0.0005,0.0002,0.0001];
  const step = steps.find(v => span / v >= 6) || 0.0001;
  const seg = [];
  for (let i = Math.ceil(s / step); i <= Math.floor(n / step); i++){
    const lat = i * step;
    if (lat < -85 || lat > 85) continue;
    seg.push([[lat, w - span], [lat, e + span]]);
  }
  for (let j = Math.ceil(w / step); j <= Math.floor(e / step); j++){
    const lon = j * step;
    if (lon < -180 || lon > 180) continue;
    seg.push([[-85, lon], [85, lon]]);
  }
  return L.polyline(seg, {color:'#30363d', weight:1, opacity:.9, dashArray:'5 5', interactive:false, pane:'worldpane'});
}
function refreshGraticule(){
  if (grat){ map.removeLayer(grat); }
  grat = buildGraticule(); grat.addTo(map);
}
function clearBaseExtras(){
  if (map){
    map.off('zoomend', refreshGraticule);
    if (baseAnno){ map.removeLayer(baseAnno); baseAnno = null; }
    if (grat){ map.removeLayer(grat); grat = null; }
    if (world && map.hasLayer(world)) map.removeLayer(world);
  }
}
function tdtLayer(t, tk, mnz){
  return L.tileLayer('https://t{s}.tianditu.gov.cn/DataServer?T=' + t + '&x={x}&y={y}&l={z}&tk=' + tk,
    {subdomains:'01234567', maxNativeZoom:mnz, maxZoom:20, minZoom:2, attribution:'© 天地圖'});
}
function setBasemap(i){
  const bm = BASEMAPS[i] || BASEMAPS[0];
  if (bm.tdt && !localStorage.getItem(TDT_KEY)){ showTdtKeyDialog(bm); return; }
  bmIndex = BASEMAPS.indexOf(bm);
  if (baseLayer){ map.removeLayer(baseLayer); baseLayer = null; }
  clearBaseExtras();
  if (!bm.url){
    map.getContainer().style.background = '#0d1117';
    /* 世界陆块与网格专用低层 pane（zIndex 350）：瓦片之上、要素 overlayPane(400) 之下，避免盖住已挂载要素 */
    if (!map.getPane('worldpane')){ map.createPane('worldpane').style.zIndex = 350; }
    loadWorld(() => {
      if (grat && world){
        world.addTo(map);
        /* 网格重加在世界层之上，保持经纬线可见 */
        if (map.hasLayer(grat)){ map.removeLayer(grat); grat.addTo(map); }
      }
    });
    grat = buildGraticule(); grat.addTo(map);
    map.on('zoomend', refreshGraticule);
    $('attr').innerHTML = '離線模式 · 世界陸塊 + 經緯網格';
  } else if (bm.tdt){
    const tk = localStorage.getItem(TDT_KEY);
    baseLayer = tdtLayer(bm.tdt[0], tk, bm.mnz);
    baseLayer.on('tileerror', onTileError);
    baseLayer.addTo(map);
    baseAnno = tdtLayer(bm.tdt[1], tk, bm.mnz);
    baseAnno.addTo(map);
    $('attr').innerHTML = '底圖 © <a href="https://www.tianditu.gov.cn/" target="_blank" rel="noopener">天地圖</a>';
  } else {
    baseLayer = L.tileLayer(bm.url, {maxNativeZoom:bm.mnz, maxZoom:20, minZoom:2, attribution:ESRI_ATTR});
    baseLayer.on('tileerror', onTileError);
    baseLayer.addTo(map);
    $('attr').innerHTML = ESRI_ATTR_HTML;
  }
  $('bmtxt').textContent = bm.label;
  document.querySelectorAll('#bmm button[data-bm]').forEach(b =>
    b.setAttribute('aria-selected', String(b.dataset.bm === bm.id)));
}
function showTdtKeyDialog(bm){
  tdtPending = bm;
  $('tdtin').value = localStorage.getItem(TDT_KEY) || '';
  $('tdterr').hidden = true;
  $('tdtmask').hidden = false;
  setTimeout(() => { try { $('tdtin').focus(); } catch(e){} }, 60);
}
function tdtCancel(){
  $('tdtmask').hidden = true; tdtPending = null;
}
function tdtConfirm(){
  const v = $('tdtin').value.trim();
  if (!/^[0-9a-fA-F]{32}$/.test(v)){
    $('tdterr').textContent = 'Key 應為 32 位字母數字（天地圖「瀏覽器端」類型 Key）';
    $('tdterr').hidden = false;
    return;
  }
  localStorage.setItem(TDT_KEY, v);
  $('tdtmask').hidden = true;
  const bm = tdtPending; tdtPending = null;
  if (bm) setBasemap(BASEMAPS.indexOf(bm));
}
$('tdtok').onclick = tdtConfirm;
$('tdtno').onclick = tdtCancel;
$('tdtin').addEventListener('keydown', e => {
  if (e.key === 'Enter') tdtConfirm();
  else if (e.key === 'Escape') tdtCancel();
});
$('tdtmask').addEventListener('click', e => { if (e.target === $('tdtmask')) tdtCancel(); });""", '2t-2')

# 2t-3) 天地图 Key 对话框 HTML（选择天地图且无 Key 时弹出）
rep("""<div id="tip"></div>""",
"""<div id="tdtmask" hidden>
  <div id="tdtdlg" role="dialog" aria-modal="true" aria-labelledby="tdttl">
    <div class="badge">天地圖 TIAN DI TU</div>
    <h3 id="tdttl">填入天地圖 Key</h3>
    <p class="hint">天地圖為國家官方底圖（WGS84，與資料坐標完全對齊）。免費申請：
      <a href="https://console.tianditu.gov.cn/api/key" target="_blank" rel="noopener">console.tianditu.gov.cn</a>
      → 註冊 → 建立應用 → 類型選「瀏覽器端」。Key 僅保存在本機。</p>
    <input id="tdtin" type="text" placeholder="貼上 32 位 Key" autocomplete="off" spellcheck="false">
    <p id="tdterr" hidden></p>
    <div class="btnrow">
      <button id="tdtok" type="button">確認</button>
      <button id="tdtno" type="button" class="ghost">取消</button>
    </div>
  </div>
</div>

<div id="tip"></div>""", '2t-3')

# 2t-4) 对话框样式（暗色卡片 + 渐变确认键 + 输入聚焦环）
rep("""  #bmm button[aria-selected="true"] .dot{opacity:1}""",
"""  #bmm button[aria-selected="true"] .dot{opacity:1}
  /* 2t（R11）：天地图 Key 对话框 */
  #tdtmask{position:fixed;inset:0;z-index:10000;display:flex;align-items:center;justify-content:center;
    background:rgba(1,4,9,.62);backdrop-filter:blur(3px);-webkit-backdrop-filter:blur(3px)}
  #tdtmask[hidden]{display:none}
  #tdtdlg{width:min(340px,86vw);background:linear-gradient(180deg,#161b22,#11161d);
    border:1px solid #30363d;border-radius:14px;padding:18px 18px 16px;
    box-shadow:0 18px 50px rgba(0,0,0,.55), inset 0 1px 0 rgba(255,255,255,.04)}
  #tdtdlg .badge{display:inline-block;font-size:11px;letter-spacing:1px;color:#f2a63b;
    border:1px solid rgba(242,166,59,.45);border-radius:99px;padding:2px 10px;margin-bottom:10px}
  #tdtdlg h3{margin:0 0 8px;font-size:16px;color:#e6edf3}
  #tdtdlg .hint{margin:0 0 12px;font-size:12px;line-height:1.6;color:#8b949e}
  #tdtdlg .hint a{color:#7aa7ff;text-decoration:none}
  #tdtin{width:100%;box-sizing:border-box;background:#0d1117;border:1px solid #30363d;border-radius:8px;
    color:#e6edf3;font-size:14px;padding:10px 12px;outline:none;transition:border-color .15s, box-shadow .15s}
  #tdtin:focus{border-color:#3d7ef0;box-shadow:0 0 0 3px rgba(61,126,240,.22)}
  #tdterr{margin:8px 0 0;font-size:12px;color:#f85149}
  #tdtdlg .btnrow{display:flex;gap:10px;margin-top:14px}
  #tdtok{flex:1;background:linear-gradient(180deg,#f0b445,#d29922);color:#1b1206;font-weight:600;
    border:none;border-radius:8px;padding:10px 0;font-size:14px;cursor:pointer}
  #tdtok:hover{filter:brightness(1.06)}
  #tdtok:active{transform:translateY(1px)}
  #tdtdlg button.ghost{flex:1;background:transparent;color:#c9d1d9;border:1px solid #30363d;
    border-radius:8px;padding:10px 0;font-size:14px;cursor:pointer}
  #tdtdlg button.ghost:hover{border-color:#3d7ef0;color:#fff}""", '2t-4')

# 2t-5) mount 清图层时保留底图扩展层（注记/经纬网格），否则换文件后网格与天地图注记被误删
rep("""    map.eachLayer(l => { if (l !== baseLayer) map.removeLayer(l); });""",
"""    map.eachLayer(l => { if (l !== baseLayer && l !== baseAnno && l !== grat) map.removeLayer(l); });""", '2t-5')

# 2t-7) featTime：要素年代启发式（R13）——属性中找数值年份列（CHGIS BEG_YR/END_YR 等）映射时间轴
rep("""function parseGeoJSON(j, fname){""",
"""/* 2t-7（R13）：要素年代启发式——属性缺 timespan_* 时扫描常见年代栏位（CHGIS BEG_YR/END_YR、START/END、YEAR 等） */
function featTime(p){
  const num = v => (typeof v === 'number') ? (Number.isFinite(v) ? v : null)
                 : (v == null || v === '' ? null
                 : (/^(-?\\d{1,4})(\\.\\d+)?$/.test(String(v).trim()) ? parseFloat(String(v)) : null));
  let b = decimalYear(p.timespan_begin), e = decimalYear(p.timespan_end);
  if (b == null || e == null){
    const BEG = ['beg_yr','begin_yr','begyr','yr_beg','year_beg','start','begin','from','起始年','開始年','开始年','始年'];
    const END = ['end_yr','yr_end','year_end','endyr','stop','end','迄年','末年','结束年','結束年'];
    const ONE = ['year','yr','年份','年代','纪年','紀年'];
    const hit = (k, keys) => keys.some(x => k === x || k.startsWith(x));
    for (const k of Object.keys(p)){
      const nk = String(k).trim().toLowerCase();
      const y = num(p[k]);
      if (y == null) continue;
      if (b == null && hit(nk, BEG)) b = y;
      else if (e == null && hit(nk, END)) e = y;
      else if (b == null && hit(nk, ONE)){ b = y; if (e == null) e = y; }
    }
  }
  if (b != null && e != null && b > e){ const t = b; b = e; e = t; }
  if (b != null && e == null) e = b;
  if (e != null && b == null) b = e;
  return {b, e};
}
function parseGeoJSON(j, fname){""", '2t-7a')

rep("""    feats.push({
      key: 'g' + i, name: nm,
      desc: [p.desc, p.polity, p.region, p.note].filter(Boolean).join(' · '),
      tb: decimalYear(p.timespan_begin), te: decimalYear(p.timespan_end),""",
"""    const ft = featTime(p);   /* 2t-7（R13）：年代栏位启发式 */
    feats.push({
      key: 'g' + i, name: nm,
      desc: [p.desc, p.polity, p.region, p.note].filter(Boolean).join(' · '),
      tb: ft.b, te: ft.e,""", '2t-7b')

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
    /* R14：清除全部最近檔案 */
    const clr = document.createElement('button');
    clr.textContent = '清除全部';
    clr.style.cssText = 'display:block;width:100%;margin-top:6px;background:none;border:1px solid #30363d;color:#f85149;padding:6px;border-radius:6px;cursor:pointer';
    clr.addEventListener('mouseenter', () => clr.style.background = '#21262d');
    clr.addEventListener('mouseleave', () => clr.style.background = 'none');
    clr.addEventListener('click', () => {
      if (window.KmlensHost && window.KmlensHost.clearRecents) KmlensHost.clearRecents();
      box.remove();
      STATUS('已清空最近檔案');
    });
    menu.appendChild(clr);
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
  fg.on('click', () => { if (!sidePinned) toggleSide(false); });   /* R18：钉住时要素点击不收起 */
  f.fg = fg;
  if (f.shown && f.folder.checked) f.folder.group.addLayer(fg);
  return fg;
}

/* R30：语义修正——折叠（open）只影響樹 UI 展開態，可見性只由勾選（checked）決定。
   Google Earth 匯出的 KML 普遍給資料夾寫 <open>0</open>，若折疊不建層，
   掛載後既無要素顯示、fitAll 也拿不到邊界（不縮放），兩個症狀同源。 */
function buildCheckedFolders(){
  nodes.forEach(n => {
    if (n !== root && n.checked)
      n.feats.forEach(f => { if (f.shown) buildFeature(f); });
  });
}

function buildNodeFeats(n){
  n.feats.forEach(f => { if (f.shown) buildFeature(f); });
  n.children.forEach(buildNodeFeats);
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
/* 優先順序：p.name → NAME_CH 等常见名称欄位（大小寫不敏感；R14 起中文欄位列首位）→ 第一個非空文字欄位 → 編號 */
const NAME_KEYS = ['name_ch', 'name', 'title', 'label', 'nam', 'nname', 'name_chn', 'name_chinese',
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

# ===== R18：UI 重排（2u）——缩放/侧栏列右移、底图横排平铺、图层列钉住 =====

# 2u-1 + 2x-1) zoombox 固定右缘（不随侧栏开合移动）；侧栏开启时面板让位 50px（12+30+8）
rep("""  #zoombox{position:absolute;top:12px;left:12px;z-index:900;display:none;flex-direction:column;gap:5px}""",
"""  /* 2u（R18）/2x（R21）：按钮列固定右缘，侧栏开启时面板让位（按钮不随开合移动） */
  #zoombox{position:absolute;top:12px;right:12px;z-index:900;display:none;flex-direction:column;gap:5px}
  body.side-open #side{right:50px}""", '2u-1')

# 2x-1b) #side 过渡补 right，让位随开合平滑滑动
rep("""        transition:transform .22s cubic-bezier(.2,.7,.3,1), opacity .18s ease}""",
"""        transition:transform .22s cubic-bezier(.2,.7,.3,1), opacity .18s ease, right .22s cubic-bezier(.2,.7,.3,1)}""", '2x-1b')

# 2u-2) bmwrap/bmm 横排化：下拉按钮隐藏，bmm 改常驻 chip 行（可换行）
rep("""  #bmwrap{position:absolute;top:12px;left:52px;z-index:900;font-size:11.5px;display:none}
  #bmbtn{background:rgba(22,27,34,.92);color:#c9d1d9;border:1px solid #30363d;border-radius:7px;
         padding:6px 10px;cursor:pointer;backdrop-filter:blur(6px);min-width:88px;text-align:left;
         font-size:11.5px;display:flex;align-items:center;justify-content:space-between;gap:6px}
  #bmbtn:hover{border-color:#3d7ef0;color:#fff}
  #bmm{position:absolute;left:0;top:calc(100% + 5px);min-width:136px;padding:5px;
       background:rgba(22,27,34,.98);border:1px solid #30363d;border-radius:8px;
       box-shadow:0 10px 26px rgba(0,0,0,.5);backdrop-filter:blur(6px)}
  #bmm[hidden]{display:none}
  #bmm button{display:flex;align-items:center;gap:7px;width:100%;text-align:left;
              background:none;border:0;color:#c9d1d9;padding:5px 7px;border-radius:5px;
              cursor:pointer;font-size:12px;font-family:inherit}
  #bmm button:hover{background:#21262d;color:#fff}
  #bmm button[aria-selected="true"]{color:#7aa7ff}
  #bmm .dot{width:6px;height:6px;border-radius:50%;background:#3d7ef0;opacity:0;flex:0 0 auto}
  #bmm button[aria-selected="true"] .dot{opacity:1}""",
"""  /* 2u（R18）：底图切换改左上角横向平铺 chips（原下拉改常驻横排，窄窗自动换行） */
  #bmwrap{position:absolute;top:12px;left:12px;z-index:900;font-size:11.5px;display:none;
          max-width:calc(100% - 60px)}
  #bmbtn{display:none}
  #bmm{position:static;display:flex;flex-wrap:wrap;gap:4px;padding:4px;
       background:rgba(22,27,34,.92);border:1px solid #30363d;border-radius:8px;
       backdrop-filter:blur(6px);-webkit-backdrop-filter:blur(6px)}
  #bmm[hidden]{display:none}
  #bmm button{display:flex;align-items:center;gap:5px;width:auto;text-align:left;
              background:rgba(255,255,255,.04);border:1px solid #30363d;color:#c9d1d9;
              padding:3px 9px;border-radius:6px;cursor:pointer;font-size:11.5px;
              font-family:inherit;white-space:nowrap}
  #bmm button:hover{background:#21262d;border-color:#3d7ef0;color:#fff}
  #bmm button[aria-selected="true"]{color:#fff;background:#1f6feb;border-color:#1f6feb}
  #bmm .dot{width:6px;height:6px;border-radius:50%;background:#fff;opacity:0;flex:0 0 auto}
  #bmm button[aria-selected="true"] .dot{opacity:1}""", '2u-2')

# 2u-3 + 2x-2) 窄窗媒体查询：侧栏宽度不变，开启时面板同样让位（按钮列不再移动）
rep("""  @media (max-width:820px){ #side{width:82vw;max-width:320px} }""",
"""  @media (max-width:820px){
    #side{width:82vw;max-width:320px}
    body.side-open #side{right:50px}
  }""", '2u-3')

# 2u-4) 钉住按钮高亮样式
rep("""  .sidehd button:hover{color:#e6edf7}""",
"""  .sidehd button:hover{color:#e6edf7}
  /* 2u（R18）：钉住态高亮 */
  #sidepin.on{color:#7aa7ff}""", '2u-4')

# 2u-5) 侧栏头部加钉住按钮（✕ 保留：手动收起不受钉住限制）
rep("""      <button id="sideclose" title="收起">✕</button>""",
"""      <span style="display:flex;gap:2px;align-items:center">
        <button id="sidepin" title="釘住圖層列：開啟後點擊地圖/要素不再自動收起">📌</button>
        <button id="sideclose" title="收起">✕</button>
      </span>""", '2u-5')

# 2u-6) 底图横排常驻：原下拉开合逻辑停用（bmbtn 已 display:none）
rep("""  $('bmwrap').style.display = 'block';
  $('zoombox').style.display = 'flex';

  $('bmbtn').onclick = e => {
    e.stopPropagation();
    $('bmm').hidden ? openBasemapMenu() : closeBasemapMenu();
  };
  document.addEventListener('click', e => {
    if (!$('bmwrap').contains(e.target)) closeBasemapMenu();
  });
  document.addEventListener('keydown', e => { if (e.key === 'Escape') closeBasemapMenu(); });
""",
"""  $('bmwrap').style.display = 'block';
  $('zoombox').style.display = 'flex';
  /* 2u（R18）/2v（R19）：底图形态由设置决定（平铺常驻 / 下拉收起） */
  applyBmMode();
""", '2u-6')

# 2u-7) 钉住状态与 toggleSide 联动（body.side-open 驱动 zoombox 让位）
rep("""function toggleSide(open){
  const s = $('side');
  if (typeof open === 'boolean') s.classList.toggle('hide', !open);
  else s.classList.toggle('hide');
  setTimeout(() => { sparkDirty = true; sparkDraw(); }, 240);
}""",
"""/* 2u（R18）：侧栏钉住——钉住时地图空白点击/要素点击/列表跳转不再自动收起（✕ 手动收起不受限） */
let sidePinned = false;
try { sidePinned = localStorage.getItem('kmlens_sidepin') === '1'; } catch(e){}
function applySideOpen(){
  document.body.classList.toggle('side-open', !$('side').classList.contains('hide'));
}
function toggleSide(open){
  const s = $('side');
  if (typeof open === 'boolean') s.classList.toggle('hide', !open);
  else s.classList.toggle('hide');
  applySideOpen();
  setTimeout(() => { sparkDirty = true; sparkDraw(); }, 240);
}""", '2u-7')

# 2u-8) 钉住按钮接线 + 启动时恢复钉住态与让位布局
rep("""  $('sidetoggle').onclick = () => toggleSide(true);
  $('sideclose').onclick  = () => toggleSide(false);
""",
"""  $('sidetoggle').onclick = () => toggleSide(true);
  $('sideclose').onclick  = () => toggleSide(false);
  /* 2u（R18）：钉住切换（状态持久化 localStorage） */
  const sp = $('sidepin');
  sp.classList.toggle('on', sidePinned);
  sp.onclick = () => {
    sidePinned = !sidePinned;
    try { localStorage.setItem('kmlens_sidepin', sidePinned ? '1' : '0'); } catch(e){}
    sp.classList.toggle('on', sidePinned);
    STATUS(sidePinned ? '圖層列已釘住' : '圖層列已取消釘住');
  };
  applySideOpen();
""", '2u-8')

# 2u-9) 底图切换后 chip 栏消失修复：下拉时代遗留的 closeBasemapMenu() 调用会把
# bmm 置 hidden（#bmm[hidden]{display:none}），横排常驻形态下必须去掉
rep("""    setBasemap(BASEMAPS.findIndex(b => b.id === btn.dataset.bm));
    closeBasemapMenu();
  });""",
"""    setBasemap(BASEMAPS.findIndex(b => b.id === btn.dataset.bm));
    /* 2u-9（R18b）：横排常驻，切换后不再收起（原下拉遗留 closeBasemapMenu 会隐藏 chip 栏） */
  });""", '2u-9')

# ===== R21：按钮列固定右缘 + 应用内截图（2x）=====

# 2x-3) 截图按钮 CSS（右下角，与缩放列同右对齐；宿主桥存在才显示）
rep("""  #zoombox button:hover{background:#21262d;border-color:#3d7ef0;color:#fff}""",
"""  #zoombox button:hover{background:#21262d;border-color:#3d7ef0;color:#fff}
  /* 2x（R21）/2y（R22）：右下角按钮列（📷 截图在上 + ⚙ 设置在下；📷 随宿主桥显隐） */
  #shotbox{position:absolute;right:12px;bottom:12px;z-index:900;display:flex;flex-direction:column;gap:5px}
  #shotbox button{width:30px;height:30px;border-radius:7px;border:1px solid #30363d;
                  background:rgba(22,27,34,.92);color:#c9d1d9;cursor:pointer;font-size:13px;
                  display:flex;align-items:center;justify-content:center;backdrop-filter:blur(6px)}
  #shotbox button:hover{background:#21262d;border-color:#3d7ef0;color:#fff}
  #shotbtn{display:none}""", '2x-3')

# 2x-4) 截图按钮 HTML（zoombox 之后、bmwrap 之前）
rep("""    <button id="sidetoggle" title="側欄" style="font-size:13px">☰</button>
  </div>

  <div id="bmwrap">""",
"""    <button id="sidetoggle" title="側欄" style="font-size:13px">☰</button>
  </div>

  <div id="shotbox"><button id="shotbtn" title="截圖：匯出目前畫面為圖片">📷</button><button id="setbtn" title="設置">⚙</button></div>

  <div id="bmwrap">""", '2x-4')

# 2x-5) 初始化接线：宿主支持 exportSnapshot 才显示；stopPropagation 防触发地图点击（不收 popup）
rep("""  $('bmwrap').style.display = 'block';
  $('zoombox').style.display = 'flex';
  /* 2u（R18）/2v（R19）：底图形态由设置决定（平铺常驻 / 下拉收起） */
  applyBmMode();""",
"""  $('bmwrap').style.display = 'block';
  $('zoombox').style.display = 'flex';
  /* 2u（R18）/2v（R19）：底图形态由设置决定（平铺常驻 / 下拉收起） */
  applyBmMode();
  /* 2x（R21）/2y（R22）：应用内截图——宿主桥支持才显示 📷（⚙ 常驻，接线见 2w-8）；stopPropagation 避免被当成地图点击收起要素详情 */
  if (window.KmlensHost && typeof window.KmlensHost.exportSnapshot === 'function') {
    $('shotbtn').style.display = 'flex';
    $('shotbtn').onclick = e => {
      e.stopPropagation();
      try { window.KmlensHost.exportSnapshot(); } catch(err) { STATUS('截圖失敗'); return; }
      STATUS('截圖中…');
    };
  }""", '2x-5')

# ===== R19：设置与自定义底图（2v）=====

# 2v-1) 缩放列尾加设置按钮
rep("""    <button id="sidetoggle" title="側欄" style="font-size:13px">☰</button>
  </div>""",
"""    <button id="sidetoggle" title="側欄" style="font-size:13px">☰</button>
    <button id="setbtn" title="設置" style="font-size:13px">⚙</button>
  </div>""", '2v-1')

# 2w-1)（R20）设置按钮移出缩放列（移至底图行最左，见 2w-2）
rep("""    <button id="sidetoggle" title="側欄" style="font-size:13px">☰</button>
    <button id="setbtn" title="設置" style="font-size:13px">⚙</button>
  </div>""",
"""    <button id="sidetoggle" title="側欄" style="font-size:13px">☰</button>
  </div>""", '2w-1')

# 2w-2)（R20）设置按钮原置于底图行最左 —— R22 已移至右下角截图列（见 2x-4），不再注入 bmwrap

# 2v-2) 设置对话框样式（复用 tdt 对话框模式）+ 下拉形态 CSS
rep("""  #tdtdlg button.ghost:hover{border-color:#3d7ef0;color:#fff}""",
"""  #tdtdlg button.ghost:hover{border-color:#3d7ef0;color:#fff}
  /* 2v（R19）：设置对话框 */
  #setmask{position:fixed;inset:0;z-index:10000;display:flex;align-items:center;justify-content:center;
    background:rgba(1,4,9,.62);backdrop-filter:blur(3px);-webkit-backdrop-filter:blur(3px)}
  #setmask[hidden]{display:none}
  #setdlg{width:min(440px,92vw);max-height:86vh;overflow:auto;background:linear-gradient(180deg,#161b22,#11161d);
    border:1px solid #30363d;border-radius:14px;padding:18px;
    box-shadow:0 18px 50px rgba(0,0,0,.55), inset 0 1px 0 rgba(255,255,255,.04)}
  #setdlg h3{margin:0 0 14px;font-size:16px;color:#e6edf3}
  .setsec{margin-bottom:14px}
  .setlab{font-size:12px;color:#8b949e;margin-bottom:8px;letter-spacing:.02em}
  .setrow{display:flex;gap:8px}
  .setrow button{flex:1;background:#21262d;color:#c9d1d9;border:1px solid #30363d;border-radius:8px;
                 padding:8px 0;font-size:13px;cursor:pointer;font-family:inherit}
  .setrow button:hover{border-color:#3d7ef0;color:#fff}
  .setrow button.on{background:#1f6feb;border-color:#1f6feb;color:#fff}
  .setdlg input{width:100%;box-sizing:border-box;background:#0d1117;border:1px solid #30363d;border-radius:8px;
    color:#e6edf3;font-size:13px;padding:8px 10px;outline:none;margin-bottom:8px;font-family:inherit}
  .setdlg input:focus{border-color:#3d7ef0;box-shadow:0 0 0 3px rgba(61,126,240,.22)}
  #setbmlist{margin-bottom:8px}
  .bmrow{display:flex;align-items:center;gap:8px;padding:5px 8px;border:1px solid #30363d;
         border-radius:7px;margin-bottom:5px;font-size:12px;color:#c9d1d9}
  .bmrow .bmrn{flex:0 0 auto;max-width:120px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  .bmrow .bmrh{flex:1 1 auto;color:#6e7681;font-size:11px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  .bmrow button{background:none;border:0;color:#f85149;cursor:pointer;font-size:12px;padding:0 2px;flex:0 0 auto}
  .bmrow button:hover{color:#ff7b72}
  #seterr{margin:0 0 8px;font-size:12px;color:#f85149}
  #seterr[hidden]{display:none}
  #setdlg .btnrow{display:flex;gap:10px}
  #bmadd{flex:1;background:linear-gradient(180deg,#f0b445,#d29922);color:#1b1206;font-weight:600;
         border:none;border-radius:8px;padding:9px 0;font-size:13px;cursor:pointer;font-family:inherit}
  #bmadd:hover{filter:brightness(1.06)}
  #setdlg button.ghost{flex:1;background:transparent;color:#c9d1d9;border:1px solid #30363d;
    border-radius:8px;padding:9px 0;font-size:13px;cursor:pointer}
  #setdlg button.ghost:hover{border-color:#3d7ef0;color:#fff}

  /* 2v（R19）：底图下拉形态（设置切换，默认平铺） */
  body.bm-dropdown #bmbtn{display:flex;background:rgba(22,27,34,.92);color:#c9d1d9;border:1px solid #30363d;
    border-radius:7px;padding:6px 10px;cursor:pointer;backdrop-filter:blur(6px);min-width:88px;text-align:left;
    font-size:11.5px;align-items:center;justify-content:space-between;gap:6px}
  body.bm-dropdown #bmbtn:hover{border-color:#3d7ef0;color:#fff}
  body.bm-dropdown #bmm{position:absolute;left:0;top:calc(100% + 5px);flex-direction:column;flex-wrap:nowrap;
    min-width:136px;box-shadow:0 10px 26px rgba(0,0,0,.5);background:rgba(22,27,34,.98)}
  body.bm-dropdown #bmm button{width:100%;background:none;border:0;padding:5px 7px;border-radius:5px;font-size:12px}
  body.bm-dropdown #bmm button:hover{background:#21262d;border-color:transparent;color:#fff}
  body.bm-dropdown #bmm button[aria-selected="true"]{background:none;border-color:transparent;color:#7aa7ff}

  /* 2w（R20）：bmwrap 行容器化（⚙ + chips/下拉按钮同行） */
  #bmwrap{gap:4px;align-items:flex-start}
  #setbtn{flex:0 0 auto;background:rgba(255,255,255,.04);border:1px solid #30363d;color:#c9d1d9;
          padding:3px 9px;border-radius:6px;cursor:pointer;font-size:12px;font-family:inherit}
  #setbtn:hover{background:#21262d;border-color:#3d7ef0;color:#fff}

  /* 2w（R20）：代理弹框（仅本应用瓦片/资料请求） */
  #proxymask{position:fixed;inset:0;z-index:10000;display:flex;align-items:center;justify-content:center;
    background:rgba(1,4,9,.62);backdrop-filter:blur(3px);-webkit-backdrop-filter:blur(3px)}
  #proxymask[hidden]{display:none}
  #proxydlg{width:min(400px,92vw);background:linear-gradient(180deg,#161b22,#11161d);
    border:1px solid #30363d;border-radius:14px;padding:18px;
    box-shadow:0 18px 50px rgba(0,0,0,.55), inset 0 1px 0 rgba(255,255,255,.04)}
  #proxydlg h3{margin:0 0 6px;font-size:15px;color:#e6edf3}
  #proxydlg .proxyhint{margin:0 0 12px;font-size:12px;color:#8b949e;line-height:1.6}
  .proxyrow{display:flex;align-items:center;gap:8px;color:#c9d1d9;font-size:13px;margin-bottom:10px;cursor:pointer}
  .proxyrow input{accent-color:#3d7ef0;margin:0;cursor:pointer;width:16px;height:16px}
  #proxydlg input[type=text],#proxydlg input[type=number]{width:100%;box-sizing:border-box;background:#0d1117;
    border:1px solid #30363d;border-radius:8px;color:#e6edf3;font-size:13px;padding:8px 10px;outline:none;
    margin-bottom:8px;font-family:inherit}
  #proxydlg input:focus{border-color:#3d7ef0;box-shadow:0 0 0 3px rgba(61,126,240,.22)}
  #proxyerr{margin:0 0 8px;font-size:12px;color:#f85149}
  #proxyerr[hidden]{display:none}
  #proxydlg .btnrow{display:flex;gap:10px}
  #proxysave{flex:1;background:linear-gradient(180deg,#f0b445,#d29922);color:#1b1206;font-weight:600;
    border:none;border-radius:8px;padding:9px 0;font-size:13px;cursor:pointer;font-family:inherit}
  #proxysave:hover{filter:brightness(1.06)}
  #proxydlg button.ghost{flex:1;background:transparent;color:#c9d1d9;border:1px solid #30363d;
    border-radius:8px;padding:9px 0;font-size:13px;cursor:pointer}
  #proxydlg button.ghost:hover{border-color:#3d7ef0;color:#fff}""", '2v-2')

# 2w-3)（R20）钉住图标开关识别：未钉住半透明、钉住蓝底实心
rep("""  /* 2u（R18）：钉住态高亮 */
  #sidepin.on{color:#7aa7ff}""",
"""  /* 2u（R18）：钉住态高亮 */
  #sidepin.on{color:#7aa7ff}
  /* 2w（R20）：钉住图标开关识别——未钉住半透明，钉住蓝底实心 */
  #sidepin{opacity:.45}
  #sidepin.on{opacity:1;background:rgba(31,111,235,.28);border-radius:6px}""", '2w-3')

# 2v-3) 设置对话框 HTML（插在 tip 之前，tdt 对话框之后）
rep("""<div id="tip"></div>""",
"""<div id="setmask" hidden>
  <div id="setdlg" role="dialog" aria-modal="true" aria-labelledby="setttl">
    <h3 id="setttl">設置</h3>
    <div class="setsec">
      <div class="setlab">底圖切換形態</div>
      <div class="setrow">
        <button type="button" data-bmmode="tile">平鋪</button>
        <button type="button" data-bmmode="dropdown">下拉</button>
      </div>
    </div>
    <div class="setsec">
      <div class="setlab">自訂 XYZ 底圖</div>
      <div id="setbmlist"></div>
      <input id="bmnmin" type="text" placeholder="名稱" maxlength="16" autocomplete="off">
      <input id="bmurlin" type="text" placeholder="URL 模板（需含 {z}/{x}/{y}，可含 {s}）" autocomplete="off" spellcheck="false">
      <input id="bmnzin" type="number" min="2" max="22" placeholder="最大層級（預設 18）">
      <p id="seterr" hidden></p>
      <div class="btnrow">
        <button id="bmadd" type="button">新增底圖</button>
        <button id="setno" type="button" class="ghost">關閉</button>
      </div>
    </div>
  </div>
</div>

<div id="tip"></div>""", '2v-3')

# 2w-4)（R20）设置对话框裁剪：底图形态切换移入设置菜单（见 2w-7），标题改专指 XYZ
rep("""    <h3 id="setttl">設置</h3>
    <div class="setsec">
      <div class="setlab">底圖切換形態</div>
      <div class="setrow">
        <button type="button" data-bmmode="tile">平鋪</button>
        <button type="button" data-bmmode="dropdown">下拉</button>
      </div>
    </div>
    <div class="setsec">
      <div class="setlab">自訂 XYZ 底圖</div>""",
"""    <h3 id="setttl">自訂 XYZ 底圖</h3>
    <div class="setsec">
      <div class="setlab">自訂 XYZ 底圖</div>""", '2w-4')

# 2w-5)（R20）代理弹框 HTML
rep("""<div id="tip"></div>""",
"""<div id="proxymask" hidden>
  <div id="proxydlg" role="dialog" aria-modal="true" aria-labelledby="proxyttl">
    <h3 id="proxyttl">使用代理</h3>
    <p class="proxyhint">僅為 Kmlens 的地圖瓦片/資料請求設定 HTTP 代理，不影響系統其它流量，也不構成加密隧道。</p>
    <label class="proxyrow"><input type="checkbox" id="proxyon"> 啟用代理</label>
    <input id="proxyhost" type="text" placeholder="代理位址，如 127.0.0.1" autocomplete="off" spellcheck="false">
    <input id="proxyport" type="number" min="1" max="65535" placeholder="連接埠，如 7890">
    <p id="proxyerr" hidden></p>
    <div class="btnrow">
      <button id="proxysave" type="button">保存</button>
      <button id="proxyno" type="button" class="ghost">關閉</button>
    </div>
  </div>
</div>

<div id="tip"></div>""", '2w-5')

# 2w-6)（R20）bmwrap 行容器：display 由 block 改 flex（⚙ 与底图控件同行）
rep("""  $('bmwrap').style.display = 'block';
  $('zoombox').style.display = 'flex';""",
"""  $('bmwrap').style.display = 'flex';
  $('zoombox').style.display = 'flex';""", '2w-6')

# 2v-4) setBasemap 通用分支：{s} 子域 + 自定义归属行
rep("""  } else {
    baseLayer = L.tileLayer(bm.url, {maxNativeZoom:bm.mnz, maxZoom:20, minZoom:2, attribution:ESRI_ATTR});
    baseLayer.on('tileerror', onTileError);
    baseLayer.addTo(map);
    $('attr').innerHTML = ESRI_ATTR_HTML;
  }""",
"""  } else {
    /* 2v（R19）：自訂 XYZ 支援 {s} 子域與自訂歸屬行 */
    const lopts = {maxNativeZoom:bm.mnz, maxZoom:20, minZoom:2, attribution:ESRI_ATTR};
    if (/\\{s\\}/i.test(bm.url)) lopts.subdomains = 'abc';
    baseLayer = L.tileLayer(bm.url, lopts);
    baseLayer.on('tileerror', onTileError);
    baseLayer.addTo(map);
    $('attr').innerHTML = bm.attr || ESRI_ATTR_HTML;
  }""", '2v-4')

# 2v-5) buildBasemapMenu：覆盖式绑定（增删重渲染不叠加监听）+ 下拉模式选完即收
rep("""  m.addEventListener('click', e => {
    const btn = e.target.closest('button[data-bm]');
    if (!btn) return;
    setBasemap(BASEMAPS.findIndex(b => b.id === btn.dataset.bm));
    /* 2u-9（R18b）：横排常驻，切换后不再收起（原下拉遗留 closeBasemapMenu 会隐藏 chip 栏） */
  });""",
"""  /* 2v（R19）：onclick 覆蓋式綁定——自訂底圖增刪重渲染不疊加監聽；下拉模式選完即收 */
  m.onclick = e => {
    const btn = e.target.closest('button[data-bm]');
    if (!btn) return;
    setBasemap(BASEMAPS.findIndex(b => b.id === btn.dataset.bm));
    if (bmMode === 'dropdown') $('bmm').hidden = true;
  };""", '2v-5')

# 2v-6) 设置与自定义底图 JS（hook 末尾追加，顶层同步执行：loadCustomBms 先于 init 的 buildBasemapMenu）
rep('</script>\n</body>',
"""/* ===================== 24. 設置與自訂底圖（R19，2v） ===================== */
let bmMode = 'tile';
try { if (localStorage.getItem('kmlens_bmmode') === 'dropdown') bmMode = 'dropdown'; } catch(e){}

function loadCustomBms(){
  let list = [];
  try { list = JSON.parse(localStorage.getItem('kmlens_custom_bms') || '[]'); } catch(e){}
  if (!Array.isArray(list)) list = [];
  for (const c of list){
    if (!c || !c.label || !c.url) continue;
    if (!/^https?:\\/\\//i.test(c.url)) continue;
    if (!/\\{z\\}/i.test(c.url) || !/\\{x\\}/i.test(c.url) || !/\\{y\\}/i.test(c.url)) continue;
    let host = String(c.label);
    try { host = new URL(c.url).host; } catch(e){}
    BASEMAPS.push({ id:String(c.id || ('c' + Date.now() + Math.floor(Math.random()*1e6))),
                    label:String(c.label).slice(0, 16), url:String(c.url),
                    mnz:isFinite(+c.mnz) ? Math.max(2, Math.min(22, +c.mnz)) : 18,
                    custom:true, attr:'自訂底圖 · ' + host });
  }
}
function saveCustomBms(){
  try {
    localStorage.setItem('kmlens_custom_bms',
      JSON.stringify(BASEMAPS.filter(b => b.custom).map(b => ({id:b.id, label:b.label, url:b.url, mnz:b.mnz}))));
  } catch(e){}
}
function applyBmMode(){
  const dd = bmMode === 'dropdown';
  document.body.classList.toggle('bm-dropdown', dd);
  $('bmm').hidden = dd;   /* 平鋪常駐；下拉收起待點開 */
}
function renderBmModeBtns(){
  document.querySelectorAll('#setdlg button[data-bmmode]').forEach(b =>
    b.classList.toggle('on', b.dataset.bmmode === bmMode));
}
function renderSettingsBms(){
  $('setbmlist').innerHTML = BASEMAPS.filter(b => b.custom).map(b =>
    '<div class="bmrow"><span class="bmrn">' + esc(b.label) + '</span>' +
    '<span class="bmrh">' + esc(b.attr || '') + '</span>' +
    '<button type="button" data-del="' + esc(b.id) + '" title="刪除">✕</button></div>').join('');
}
function openSettings(){ $('setmask').hidden = false; renderBmModeBtns(); renderSettingsBms(); }
function closeSettings(){ $('setmask').hidden = true; }
function addCustomBm(){
  const err = $('seterr');
  const fail = msg => { err.textContent = msg; err.hidden = false; };
  const label = $('bmnmin').value.trim();
  const url = $('bmurlin').value.trim();
  const mnzin = parseInt($('bmnzin').value, 10);
  err.hidden = true;
  if (!label){ fail('請填名稱'); return; }
  if (!/^https?:\\/\\//i.test(url)){ fail('URL 需以 http(s):// 開頭'); return; }
  if (!/\\{z\\}/i.test(url) || !/\\{x\\}/i.test(url) || !/\\{y\\}/i.test(url)){
    fail('URL 模板需同時含 {z}、{x}、{y}'); return;
  }
  const mnz = isFinite(mnzin) ? Math.max(2, Math.min(22, mnzin)) : 18;
  let host = label;
  try { host = new URL(url).host; } catch(e){}
  BASEMAPS.push({ id:'c' + Date.now() + Math.floor(Math.random()*1e6), label, url, mnz, custom:true, attr:'自訂底圖 · ' + host });
  saveCustomBms();
  buildBasemapMenu();
  $('bmnmin').value = ''; $('bmurlin').value = ''; $('bmnzin').value = '';
  renderSettingsBms();
  STATUS('已新增自訂底圖：' + label);
}
function delCustomBm(id){
  const idx = BASEMAPS.findIndex(b => b.id === id);
  if (idx < 0) return;
  const curId = BASEMAPS[bmIndex] ? BASEMAPS[bmIndex].id : null;
  BASEMAPS.splice(idx, 1);
  saveCustomBms();
  buildBasemapMenu();
  if (curId === id){
    setBasemap(0);
  } else {
    const ni = BASEMAPS.findIndex(b => b.id === curId);
    if (ni >= 0) bmIndex = ni;
  }
  renderSettingsBms();
  STATUS('已刪除自訂底圖');
}
function wireSettings(){
  /* 2y（R22）：setbtn 改在 2w-8 接 openSetMenu（右下角），此处不再赋 onclick */
  $('setno').onclick = closeSettings;
  $('setmask').addEventListener('click', e => { if (e.target === $('setmask')) closeSettings(); });
  document.querySelectorAll('#setdlg button[data-bmmode]').forEach(b => {
    b.onclick = () => {
      bmMode = b.dataset.bmmode;
      try { localStorage.setItem('kmlens_bmmode', bmMode); } catch(e){}
      applyBmMode();
      renderBmModeBtns();
      STATUS(bmMode === 'dropdown' ? '底圖切換：下拉式' : '底圖切換：平鋪式');
    };
  });
  $('bmadd').onclick = addCustomBm;
  $('setbmlist').addEventListener('click', e => {
    const d = e.target.closest('button[data-del]');
    if (d) delCustomBm(d.dataset.del);
  });
  $('setdlg').addEventListener('keydown', e => {
    if (e.key === 'Enter' && document.activeElement && document.activeElement.tagName === 'INPUT') addCustomBm();
  });
  document.addEventListener('keydown', e => { if (e.key === 'Escape' && !$('setmask').hidden) closeSettings(); });
  /* 下拉模式开合（平铺模式 bmbtn 隐藏，无副作用）；点击外部关闭仅下拉模式生效 */
  $('bmbtn').onclick = e => {
    e.stopPropagation();
    if (bmMode !== 'dropdown') return;
    $('bmm').hidden = !$('bmm').hidden;
  };
  document.addEventListener('click', e => {
    if (bmMode === 'dropdown' && !$('bmm').hidden && !$('bmwrap').contains(e.target)) $('bmm').hidden = true;
  });
  loadCustomBms();
  applyBmMode();
}
wireSettings();
</script>
</body>""", '2v-6')

# 2w-7)（R20）设置下拉菜单 + 代理弹框逻辑 + 钉住图标状态 title（hook 后追加）
rep('</script>\n</body>',
"""/* ===================== 25. 設置下拉選單與宿主設定（R20，2w） ===================== */
let setMenu = null;
function setBmMode(mode){
  bmMode = mode;
  try { localStorage.setItem('kmlens_bmmode', mode); } catch(e){}
  applyBmMode();
  STATUS(mode === 'dropdown' ? '底圖切換：下拉式' : '底圖切換：平鋪式');
}
function closeSetMenu(){ if (setMenu){ setMenu.remove(); setMenu = null; } }
function openSetMenu(){
  if (setMenu){ closeSetMenu(); return; }
  const host = window.KmlensHost || {};
  const items = [
    { label: '底圖切換：平鋪' + (bmMode === 'tile' ? '  ✓' : ''), fn: () => setBmMode('tile') },
    { label: '底圖切換：下拉' + (bmMode === 'dropdown' ? '  ✓' : ''), fn: () => setBmMode('dropdown') },
    { label: '自訂 XYZ 底圖…', fn: openSettings }
  ];
  if (typeof host.setProxy === 'function')
    items.push({ label: '使用代理…', fn: openProxy });
  if (typeof host.toggleFullscreen === 'function')
    items.push({ label: '全螢幕（F11）', fn: () => host.toggleFullscreen() });
  if (typeof host.toggleDecorated === 'function')
    items.push({ label: '無邊框模式' + (host.getDecorated && !host.getDecorated() ? '  ✓' : ''), fn: () => { host.toggleDecorated(); /* R76：宿主不回推，本地同步鏡像修 ✓ 恆陳舊 */ if (host.getDecorated) window.__kmlensDecorated = !window.__kmlensDecorated; } });
  const mask = document.createElement('div');
  mask.style.cssText = 'position:fixed;inset:0;z-index:9000;background:transparent';
  const menu = document.createElement('div');
  menu.style.cssText = 'position:fixed;right:12px;bottom:52px;z-index:9100;background:#161b22;border:1px solid #30363d;'+
    'border-radius:10px;padding:6px;min-width:210px;box-shadow:0 12px 32px rgba(0,0,0,.55)';
  items.forEach(it => {
    const row = document.createElement('button');
    row.textContent = it.label;
    row.style.cssText = 'display:block;width:100%;text-align:left;background:none;border:0;color:#c9d1d9;'+
      'padding:7px 10px;font-size:12.5px;border-radius:6px;cursor:pointer;font-family:inherit';
    row.addEventListener('mouseenter', () => row.style.background = '#21262d');
    row.addEventListener('mouseleave', () => row.style.background = 'none');
    row.addEventListener('click', () => { closeSetMenu(); it.fn(); });
    menu.appendChild(row);
  });
  mask.addEventListener('click', closeSetMenu);
  mask.appendChild(menu);
  document.body.appendChild(mask);
  setMenu = mask;
}
/* ---------- 代理彈框（宿主橋：setProxy/getProxy） ---------- */
function openProxy(){
  let p = { on:false, host:'', port:'' };
  /* R75 修：getProxy 返回的是對象（shim 注入 JSON 字面量），非字符串——JSON.parse 必炸致對話框恆顯空值 */
  try {
    var raw = (window.KmlensHost && window.KmlensHost.getProxy) ? KmlensHost.getProxy() : null;
    if (raw && typeof raw === 'object') p = raw;
    else if (raw) p = JSON.parse(raw) || p;
  } catch(e){}
  $('proxyon').checked = !!p.on;
  $('proxyhost').value = p.host || '';
  $('proxyport').value = p.port || '';
  $('proxyerr').hidden = true;
  $('proxymask').hidden = false;
}
function closeProxy(){ $('proxymask').hidden = true; }
function saveProxy(){
  const err = $('proxyerr');
  const fail = m => { err.textContent = m; err.hidden = false; };
  const on = $('proxyon').checked;
  const host = $('proxyhost').value.trim();
  const port = $('proxyport').value.trim();
  if (on){
    if (!/^[a-zA-Z0-9._-]+$/.test(host)){ fail('請填有效的代理位址'); return; }
    if (!/^\\d{1,5}$/.test(port) || +port < 1 || +port > 65535){ fail('連接埠需為 1-65535'); return; }
  }
  err.hidden = true;
  /* R76 修：同步本地鏡像——宿主不回推，__kmlensProxy 停留啟動注入值致勾選恆陳舊 */
  window.__kmlensProxy = { on: on, host: host, port: +port || 0 };
  try { localStorage.setItem('kmlens_proxy', JSON.stringify({on, host, port})); } catch(e){}
  if (window.KmlensHost && window.KmlensHost.setProxy) KmlensHost.setProxy(on, host, port);
  closeProxy();
  STATUS(on ? ('代理已啟用：' + host + ':' + port) : '代理已停用');
}
/* 2y（R22）：⚙ 移至右下角截图列——stopPropagation 防触发地图点击（不收 popup/详情框） */
$('setbtn').onclick = e => { e.stopPropagation(); openSetMenu(); };
$('proxysave').onclick = saveProxy;
$('proxyno').onclick = closeProxy;
$('proxymask').addEventListener('click', e => { if (e.target === $('proxymask')) closeProxy(); });
document.addEventListener('keydown', e => {
  if (e.key === 'Escape'){ if (!$('proxymask').hidden) closeProxy(); else closeSetMenu(); }
});
/* ---------- 釘住圖示開關識別：title 隨狀態更新 ---------- */
(function(){
  const sp = $('sidepin');
  if (!sp) return;
  const upd = () => { sp.title = sidePinned ? '取消釘住圖層列' : '釘住圖層列'; };
  upd();
  sp.addEventListener('click', upd);
})();
</script>
</body>""", '2w-7')

# ===== R23：右键坐标菜单（2z）=====

# 2z-1) map contextmenu → 坐标菜单（空白处与要素上统一；preventDefault 阻浏览器默认菜单）
rep("""  buildBasemapMenu();""",
"""  /* 2z（R23）：右键弹出坐标复制菜单 */
  map.on('contextmenu', e => {
    if (e.originalEvent) e.originalEvent.preventDefault();
    openCoordMenu(e.latlng.lat, e.latlng.lng,
                  e.originalEvent ? e.originalEvent.clientX : 0,
                  e.originalEvent ? e.originalEvent.clientY : 0);
  });

  buildBasemapMenu();""", '2z-1')

# 2z-2) 坐标菜单逻辑（格式化 + 复制降级链：桥 → navigator.clipboard → execCommand）
rep("""  sp.addEventListener('click', upd);
})();
</script>
</body>""", """  sp.addEventListener('click', upd);
})();

/* ===================== 26. 右键坐标复制菜单（R23）===================== */
function fmtDMS(v, posC, negC){
  const dir = v >= 0 ? posC : negC;
  const a = Math.abs(v);
  const d = Math.floor(a);
  const mF = (a - d) * 60;
  const m = Math.floor(mF);
  const s = ((mF - m) * 60).toFixed(1);
  return d + '\\u00B0' + String(m).padStart(2,'0') + "'" + s.padStart(4,'0') + '"' + dir;
}
function legacyCopy(t){
  try {
    const ta = document.createElement('textarea');
    ta.value = t;
    ta.style.cssText = 'position:fixed;left:-9999px;top:0;opacity:0';
    document.body.appendChild(ta);
    ta.select();
    const ok = document.execCommand('copy');
    ta.remove();
    return ok;
  } catch(e){ return false; }
}
/* 复制降级链：宿主桥（桌面 gdk 剪贴板）→ navigator.clipboard（安全上下文）→ execCommand */
function kmlCopyText(t){
  if (window.KmlensHost && typeof KmlensHost.copyText === 'function'){
    try { KmlensHost.copyText(t); return true; } catch(e){}
  }
  if (navigator.clipboard && navigator.clipboard.writeText){
    try { navigator.clipboard.writeText(t).catch(() => legacyCopy(t)); return true; } catch(e){}
  }
  return legacyCopy(t);
}
let coordMenu = null;
function closeCoordMenu(){ if (coordMenu){ coordMenu.remove(); coordMenu = null; } }
function openCoordMenu(lat, lng, cx, cy){
  closeCoordMenu();
  const dec = lat.toFixed(6) + ', ' + lng.toFixed(6);
  const wkt = 'POINT(' + lng.toFixed(6) + ' ' + lat.toFixed(6) + ')';
  const dms = fmtDMS(lat,'N','S') + ' ' + fmtDMS(lng,'E','W');
  const mask = document.createElement('div');
  mask.style.cssText = 'position:fixed;inset:0;z-index:9000;background:transparent';
  const menu = document.createElement('div');
  menu.style.cssText = 'position:fixed;z-index:9100;background:#161b22;border:1px solid #30363d;'+
    'border-radius:10px;padding:6px;min-width:210px;box-shadow:0 12px 32px rgba(0,0,0,.55)';
  const head = document.createElement('div');
  head.textContent = dec;
  head.style.cssText = 'font-size:11px;color:#8b949e;padding:4px 8px 6px;'+
    'border-bottom:1px solid #21262d;margin-bottom:5px;letter-spacing:.02em';
  menu.appendChild(head);
  [ ['複製座標', dec], ['複製 WKT', wkt], ['複製度分秒', dms] ].forEach(it => {
    const row = document.createElement('button');
    row.textContent = it[0];
    row.style.cssText = 'display:block;width:100%;text-align:left;background:none;border:0;color:#c9d1d9;'+
      'padding:6px 8px;border-radius:6px;cursor:pointer;font-size:12px;font-family:inherit';
    row.onmouseenter = () => { row.style.background = '#21262d'; row.style.color = '#fff'; };
    row.onmouseleave = () => { row.style.background = 'none'; row.style.color = '#c9d1d9'; };
    row.onclick = ev => {
      ev.stopPropagation();
      const ok = kmlCopyText(it[1]);
      closeCoordMenu();
      STATUS(ok ? ('已複製：' + it[1]) : '複製失敗');
    };
    menu.appendChild(row);
  });
  mask.addEventListener('click', closeCoordMenu);
  mask.appendChild(menu);
  document.body.appendChild(mask);
  coordMenu = mask;
  /* 鼠标点弹出，贴近右/下边缘时向内翻转 */
  const mw = 220, mh = 130;
  let x = cx + 6, y = cy + 6;
  if (x + mw > window.innerWidth) x = Math.max(6, window.innerWidth - mw - 6);
  if (y + mh > window.innerHeight) y = Math.max(6, cy - mh - 6);
  menu.style.left = x + 'px';
  menu.style.top = y + 'px';
}

</script>
</body>""", '2z-2')

# 2z-3) Esc 关闭坐标菜单
rep("""  if (e.key === 'Escape'){ if (!$('proxymask').hidden) closeProxy(); else closeSetMenu(); }""",
"""  if (e.key === 'Escape'){ if (!$('proxymask').hidden) closeProxy(); else if (coordMenu) closeCoordMenu(); else closeSetMenu(); }""", '2z-3')

# ===== R24：搜尋（座標三格式 + 地名 Nominatim/天地圖）（3a）=====

# 3a-1) 右下按钮列加 🔍（📷 上方一格）
rep("""  <div id="shotbox"><button id="shotbtn" title="截圖：匯出目前畫面為圖片">📷</button><button id="setbtn" title="設置">⚙</button></div>""",
"""  <div id="shotbox"><button id="searchbtn" title="搜尋：座標或地名">🔍</button><button id="shotbtn" title="截圖：匯出目前畫面為圖片">📷</button><button id="setbtn" title="設置">⚙</button></div>""", '3a-1')

# 3a-2) 搜索浮层 CSS
rep("""  #shotbox button:hover{background:#21262d;border-color:#3d7ef0;color:#fff}""",
"""  #shotbox button:hover{background:#21262d;border-color:#3d7ef0;color:#fff}
  /* 3a（R24）：搜尋浮層 */
  #searchmask{position:fixed;inset:0;background:rgba(0,0,0,.45);z-index:8800;display:flex;align-items:flex-start;justify-content:center}
  #searchmask[hidden]{display:none}
  #searchdlg{position:relative;margin-top:52px;width:min(480px,92vw);background:#161b22;border:1px solid #30363d;border-radius:10px;padding:12px;box-shadow:0 14px 40px rgba(0,0,0,.5)}
  #searchx{position:absolute;top:7px;right:7px;width:24px;height:24px;border-radius:6px;border:1px solid #30363d;background:#21262d;color:#8b949e;cursor:pointer;font-size:12px;line-height:1;display:flex;align-items:center;justify-content:center;padding:0}
  #searchx:hover{border-color:#3d7ef0;color:#fff}
  #searchdlg .sttl{font-size:12.5px;color:#8b949e;margin-bottom:8px}
  #searchdlg .srow{display:flex;gap:6px}
  #searchdlg input{flex:1;min-width:0;background:#0d1117;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:7px 9px;font-size:13px;outline:none}
  #searchdlg input:focus{border-color:#3d7ef0}
  #searchdlg button.sgo{background:#21262d;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:7px 12px;cursor:pointer;font-size:12.5px;white-space:nowrap}
  #searchdlg button.sgo:hover{border-color:#3d7ef0;color:#fff}
  #searchtip{margin-top:8px;font-size:12px;color:#8b949e}
  #searchlist{margin-top:8px;display:flex;flex-direction:column;gap:4px;max-height:46vh;overflow:auto}
  #searchlist:empty{display:none}
  .searchrow{display:flex;flex-direction:column;align-items:flex-start;gap:2px;background:#0d1117;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:7px 9px;cursor:pointer;text-align:left;font-size:12.5px}
  .searchrow:hover{border-color:#3d7ef0;color:#fff}
  .searchrow span{font-size:11px;color:#8b949e}
  /* R49：搜索藍點信息框（Leaflet 外殼已有全局暗色覆寫，此處僅內容） */
  .spop{min-width:180px}
  .spop .spt{display:block;max-width:230px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:12px;color:#8b949e;margin-bottom:4px}
  .spop .spc{font-size:13.5px;color:#3fb950;font-weight:600}
  .spop .spc2{font-size:11.5px;color:#8b949e;margin-top:2px}
  .spop .spb{display:flex;gap:6px;margin-top:8px}
  .spop .spbtn{flex:1;background:#21262d;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:6px 10px;cursor:pointer;font-size:12.5px;white-space:nowrap}
  .spop .spbtn:hover{border-color:#3d7ef0;color:#fff}
  .leaflet-popup-content .spop{margin:6px 2px}""", '3a-2')

# 3a-3) 搜索浮层 HTML（tip 之前）
rep("""<div id="tip"></div>""",
"""<div id="searchmask" hidden><div id="searchdlg">
  <button id="searchx" title="關閉（Esc）" aria-label="關閉搜尋">✕</button>
  <div class="sttl">搜尋座標或地名（座標支援：22.541215, 114.058391 ／ 度分秒 ／ WKT POINT）</div>
  <div class="srow"><input id="searchin" placeholder="輸入座標或地名，Enter 搜尋" autocomplete="off"><button id="searchgo" type="button" class="sgo">搜尋</button></div>
  <div id="searchtip" hidden></div>
  <div id="searchlist"></div>
</div></div>

<div id="tip"></div>""", '3a-3')

# 3a-4) 搜索 JS（脚本尾部独立节，Esc 独立监听不改既有链）
rep("""
</script>
</body>""", """

/* ===================== 27. 搜尋：座標解析 + 地名（Nominatim/天地圖） ===================== */
/* 注意：主腳本頂層執行時 Leaflet 尚未載入（init 內異步 loadScriptSeq），L 相關一律延遲到點擊時 */
let searchMarks = null;
function ensureSearchMarks(){
  /* R64：clearAll/mount 摘掉地图所有图层（含 searchMarks）后变量仍非 null——
     若只在 !searchMarks 时建组，之后搜索跳转的蓝标会加进失联图层组而不可见 */
  if (!searchMarks || !map.hasLayer(searchMarks)) searchMarks = L.layerGroup().addTo(map);
  return searchMarks;
}
let searchFetching = false;
function parseCoordQuery(q){
  q = q.trim();
  let m = q.match(/^POINT\\s*\\(\\s*([+-]?\\d+(?:\\.\\d+)?)\\s+([+-]?\\d+(?:\\.\\d+)?)\\s*\\)\\s*$/i);
  if (m){
    const lng = parseFloat(m[1]), lat = parseFloat(m[2]);
    if (Math.abs(lat) <= 90 && Math.abs(lng) <= 180) return { lat, lng };
  }
  const dm = q.match(/([+-]?\\d+(?:\\.\\d+)?)\\s*[°度]\\s*(\\d+(?:\\.\\d+)?)?\\s*['′分]?\\s*(\\d+(?:\\.\\d+)?)?\\s*["″秒]?\\s*([NSEW])?[,;\\s]+([+-]?\\d+(?:\\.\\d+)?)\\s*[°度]\\s*(\\d+(?:\\.\\d+)?)?\\s*['′分]?\\s*(\\d+(?:\\.\\d+)?)?\\s*["″秒]?\\s*([NSEW])?/i);
  if (dm){
    let lat = parseFloat(dm[1]) + (parseFloat(dm[2]||0))/60 + (parseFloat(dm[3]||0))/3600;
    let lng = parseFloat(dm[5]) + (parseFloat(dm[6]||0))/60 + (parseFloat(dm[7]||0))/3600;
    const h1 = (dm[4]||'').toUpperCase(), h2 = (dm[8]||'').toUpperCase();
    /* R48：顯式負號優先——「−14.85°S」雙重取負曾翻成正號；方位字母只作用於正 magnitude */
    if (h1 === 'S' && lat > 0) lat = -lat;
    if (h2 === 'W' && lng > 0) lng = -lng;
    if (Math.abs(lat) <= 90 && Math.abs(lng) <= 180) return { lat, lng };
  }
  m = q.match(/^([+-]?\\d+(?:\\.\\d+)?)\\s*[,;\\s]\\s*([+-]?\\d+(?:\\.\\d+)?)$/);
  if (m){
    let lat = parseFloat(m[1]), lng = parseFloat(m[2]);
    if (Math.abs(lat) <= 90 && Math.abs(lng) <= 180) return { lat, lng };
    if (Math.abs(lat) > 90 && Math.abs(lng) <= 90 && Math.abs(lng) > 0 && Math.abs(lat) <= 180){
      STATUS('已按「經度,緯度」順序解析');
      return { lat: lng, lng: lat, swapped: true };
    }
  }
  return null;
}
function fmtCoordQ(lat, lng){ return lat.toFixed(6) + ', ' + lng.toFixed(6); }
async function geocodeNominatim(q){
  const u = 'https://nominatim.openstreetmap.org/search?format=json&limit=5&accept-language=zh&q=' + encodeURIComponent(q);
  const r = await fetch(u);
  if (!r.ok) throw new Error('HTTP ' + r.status);
  const a = await r.json();
  return (a || []).map(x => ({ name: x.display_name, lat: parseFloat(x.lat), lng: parseFloat(x.lon), src: 'OSM' }));
}
async function geocodeTdt(q){
  const tk = localStorage.getItem(TDT_KEY);
  if (!tk) return [];
  const ds = encodeURIComponent(JSON.stringify({ keyWord: q }));
  const r = await fetch('https://api.tianditu.gov.cn/geocoder?ds=' + ds + '&tk=' + encodeURIComponent(tk));
  if (!r.ok) throw new Error('HTTP ' + r.status);
  const j = await r.json();
  if (j && j.location) return [{ name: j.formatted_address || q, lat: j.location.lat, lng: j.location.lon, src: '天地圖' }];
  return [];
}
function addSearchRow(it){
  const row = document.createElement('button');
  row.className = 'searchrow';
  const sub = [it.src, it.typeNote].filter(Boolean).join(' · ');
  row.innerHTML = '<b>' + esc(String(it.name).slice(0, 90)) + '</b>' + (sub ? '<span>' + esc(sub) + '</span>' : '');
  row.onclick = () => {
    ensureSearchMarks();
    searchMarks.clearLayers();
    const mk = L.circleMarker([it.lat, it.lng], { radius: 8, color: '#3d7ef0', weight: 2, fillColor: '#3d7ef0', fillOpacity: .25 }).addTo(searchMarks);
    /* R49：藍點信息框（替代 tooltip）——座標十進制+度分秒 + 複製座標 + 標註。
       標註回調閉包持有 it.lat/it.lng 原始浮點值，openNoteDlg 零偏移（右鍵地圖手動取點必有像素偏差） */
    mk.bindPopup('<div class="spop"><b class="spt">' + esc(String(it.name).slice(0, 60)) + '</b>' +
      '<div class="spc">' + fmtCoordQ(it.lat, it.lng) + '</div>' +
      '<div class="spc2">' + fmtDMS(it.lat, 'N', 'S') + ' ' + fmtDMS(it.lng, 'E', 'W') + '</div>' +
      '<div class="spb"><button type="button" class="spbtn" data-act="copy">複製座標</button>' +
      '<button type="button" class="spbtn" data-act="note">標註</button></div></div>',
      { offset: [0, -9], closeButton: true });
    mk.on('popupopen', e => {
      const el = e.popup.getElement();
      const copyB = el.querySelector('[data-act="copy"]');
      copyB.onclick = () => {
        const s = fmtCoordQ(it.lat, it.lng);
        window.__kmlensSearchCopy = s;
        const done = () => { copyB.textContent = '已複製'; setTimeout(() => { try { copyB.textContent = '複製座標'; } catch(err){} }, 1200); };
        const fallback = () => {
          const ta = document.createElement('textarea');
          ta.value = s; ta.style.position = 'fixed'; ta.style.opacity = '0';
          document.body.appendChild(ta); ta.select();
          try { document.execCommand('copy'); } catch(err){}
          document.body.removeChild(ta);
        };
        if (navigator.clipboard && navigator.clipboard.writeText)
          navigator.clipboard.writeText(s).then(done).catch(() => { fallback(); done(); });
        else { fallback(); done(); }
        STATUS('已複製：' + s);
      };
      el.querySelector('[data-act="note"]').onclick = () => {
        e.popup.remove();
        openNoteDlg(it.lat, it.lng);
      };
    });
    const mnz = (BASEMAPS[bmIndex] && BASEMAPS[bmIndex].mnz) || 0;
    const z = mnz > 0 ? Math.min(13, mnz) : 13;
    map.flyTo([it.lat, it.lng], z, { duration: .8 });
    STATUS('已跳轉：' + fmtCoordQ(it.lat, it.lng) + '（點擊藍點：複製座標 / 標註）');
    closeSearch();
  };
  $('searchlist').appendChild(row);
}
async function doSearch(){
  if (searchFetching) return;
  let q = $('searchin').value.trim();
  /* R48：全形符號/Unicode 負號/零寬字符規整——「−2.13」（U+2212）、「，」（全形逗號）、
     全形數字字母（FF01-FF5E 平移）曾致座標解析失敗而跌入地名搜尋，被天地圖境內結果截流 */
  q = q.replace(/[\\uFF01-\\uFF5E]/g, c => String.fromCharCode(c.charCodeAt(0) - 0xFEE0))
       .replace(/[\\u2212\\u2012\\u2013\\u2014\\uFE63]/g, '-')
       .replace(/[\\u3001\\uFF64]/g, ',')
       .replace(/[\\u00A0\\u200B\\u200C\\u200D\\uFEFF]/g, ' ')
       .trim();
  $('searchin').value = q;
  const tip = $('searchtip'), list = $('searchlist');
  list.innerHTML = '';
  if (!q){ tip.hidden = false; tip.textContent = '請輸入座標或地名'; return; }
  const c = parseCoordQuery(q);
  if (c){
    tip.hidden = true;
    addSearchRow({ name: '座標 ' + fmtCoordQ(c.lat, c.lng), lat: c.lat, lng: c.lng, typeNote: c.swapped ? '經度,緯度順序' : '點擊跳轉' });
    return;
  }
  /* R48：座標形輸入（僅數字/分隔符/方位字母）解析失敗時直接提示，不再跌入地名搜尋——
     天地圖 geocoder 對座標數字串常返回境內垃圾位置，是「搜全球落亞洲」的第二根源 */
  if (/^[\\s\\d.,;:+'\\u2032"\\u201A\\u2019\\u201B\\u00B0\\u2103度分秒nsew-]+$/i.test(q) && /\\d/.test(q)){
    tip.hidden = false;
    tip.textContent = '座標無法解析：支援「lat,lng」「14.85°S, 64.48°W」「POINT(lng lat)」';
    return;
  }
  const offline = BASEMAPS[bmIndex] && BASEMAPS[bmIndex].url === null;
  if (offline){ tip.hidden = false; tip.textContent = '離線底圖模式無法搜尋地名（座標搜尋不受限）'; return; }
  searchFetching = true;
  tip.hidden = false; tip.textContent = '搜尋中…';
  try {
    /* R48：天地圖 geocoder 僅對中文查詢調用（境外地名返回境內近似結果截流 OSM 首位），
       非中文查詢直接走 OSM Nominatim */
    const cjk = /[\\u3400-\\u4dbf\\u4e00-\\u9fff]/.test(q);
    const tasks = [geocodeNominatim(q).catch(() => [])];
    if (cjk) tasks.push(geocodeTdt(q).catch(() => []));
    const rs = await Promise.all(tasks);
    const items = rs.length > 1 ? rs[1].concat(rs[0]) : rs[0];
    if (!items.length){ tip.textContent = '未找到結果'; return; }
    tip.hidden = true;
    items.forEach(addSearchRow);
  } catch (e){
    tip.textContent = '搜尋失敗：' + e;
  } finally {
    searchFetching = false;
  }
}
function openSearch(){
  $('searchmask').hidden = false;
  $('searchin').value = '';
  $('searchlist').innerHTML = '';
  $('searchtip').hidden = true;
  $('searchin').focus();
}
function closeSearch(){ if ($('searchmask').hidden) return; $('searchmask').hidden = true; $('searchin').blur(); }
$('searchbtn').onclick = e => { e.stopPropagation(); openSearch(); };
$('searchx').onclick = e => { e.stopPropagation(); closeSearch(); };
/* 3a-6（R25）：Ctrl+F / Cmd+F 唤起搜索（阻止浏览器内建查找） */
document.addEventListener('keydown', e => {
  if ((e.ctrlKey || e.metaKey) && !e.altKey && !e.shiftKey && (e.key === 'f' || e.key === 'F')){
    e.preventDefault();
    if ($('searchmask').hidden) openSearch();
  }
});
$('searchgo').onclick = doSearch;
$('searchin').addEventListener('keydown', e => {
  if (e.key === 'Enter') doSearch();
  else if (e.key === 'Escape') closeSearch();
});
$('searchmask').addEventListener('click', e => { if (e.target === $('searchmask')) closeSearch(); });
document.addEventListener('keydown', e => { if (e.key === 'Escape' && !$('searchmask').hidden) closeSearch(); });
</script>
</body>""", '3a-4')

# ===== R26：詳情彈窗放大/縮小（3b）=====

# 3b-1) CSS：標題行 .khd + 縮放按鈕 .kz；彈窗預設限高滾動，放大態加寬加字
rep("""  .kpop hr{border:0;border-top:1px solid #30363d;margin:8px 0}""",
"""  .kpop hr{border:0;border-top:1px solid #30363d;margin:8px 0}
  /* 3b（R26）：詳情彈窗放大/縮小 */
  .kpop .khd{display:flex;align-items:flex-start;gap:6px;margin-bottom:4px}
  .kpop .khd .kttl{margin-bottom:0;flex:1;min-width:0}
  .kpop .kz{flex:0 0 auto;width:20px;height:20px;border-radius:5px;border:1px solid #30363d;background:#21262d;color:#8b949e;cursor:pointer;font-size:11px;line-height:1;display:flex;align-items:center;justify-content:center;padding:0}
  .kpop .kz:hover{border-color:#3d7ef0;color:#fff}
  /* 3i（R33）：標註刪除按鈕（僅出現在標註彈窗，複用 .kz 形態，hover 紅） */
  .kpop .kdel{flex:0 0 auto;width:20px;height:20px;border-radius:5px;border:1px solid #30363d;background:#21262d;color:#8b949e;cursor:pointer;font-size:11px;line-height:1;display:flex;align-items:center;justify-content:center;padding:0}
  .kpop .kdel:hover{border-color:#e5534b;color:#e5534b}
  .leaflet-popup-content{max-height:46vh;overflow:auto}
  .leaflet-popup-content.kpop-lg{width:600px!important;max-width:86vw}
  .leaflet-popup-content.kpop-lg .kpop{font-size:14px;line-height:1.6;max-height:60vh;overflow:auto}
  .leaflet-popup-content.kpop-lg .kpop .kttl{font-size:15px}
  .leaflet-popup-content.kpop-lg .kpop table{font-size:13px}
  /* 3b-4（R27）：標題行 sticky 釘頂（常態滾動容器為 .leaflet-popup-content、放大態為 .kpop，均生效），
     長內容滾動時 ⤢/⤡ 按鈕不隨內容滾走；padding-right 讓按鈕離開右緣滾動條區（WebKitGTK overlay 滾動條會壓住貼邊按鈕） */
  .kpop .khd{position:sticky;top:0;z-index:2;background:#161b22;padding:1px 16px 3px 0;box-shadow:0 3px 6px -3px rgba(0,0,0,.5)}""", '3b-1')

# 3b-2) popupHtml：標題行包入 .khd，尾部加 ⤢/⤡ 按鈕（點擊行為見 3b-3 的文檔級委託）
rep("""function popupHtml(name, desc){
  const body = (desc || '').trim();
  const looksHtml = /<\\/?[a-z][\\s\\S]*>/i.test(body);
  return `<div class="kpop"><span class="kttl">${esc(name)}</span>
    ${body ? (looksHtml ? body : `<div>${esc(body)}</div>`) : ''}</div>`;
}""",
"""function popupHtml(name, desc){
  const body = (desc || '').trim();
  const looksHtml = /<\\/?[a-z][\\s\\S]*>/i.test(body);
  /* 3b（R26）：標題行 .khd 內含縮放按鈕 .kz，點擊走 init 內文檔級委託 */
  return `<div class="kpop"><div class="khd"><span class="kttl">${esc(name)}</span><button class="kz" title="放大／縮小詳情框" aria-label="放大或縮小詳情框">⤢</button></div>
    ${body ? (looksHtml ? body : `<div>${esc(body)}</div>`) : ''}</div>`;
}""", '3b-2')

# 3b-3) init 內彈窗接線：popupopen 按持久化狀態套用放大態；.kz 點擊文檔級委託（彈窗內容動態重建）
#       位於 init 函數作用域（L/map 已就緒），遵守「頂層禁裸 L/map」紀律
rep("""  map.on('click', () => { if (typeof toggleSide === 'function' && !sidePinned) toggleSide(false); });""",
"""  map.on('click', () => { if (typeof toggleSide === 'function' && !sidePinned) toggleSide(false); });

  /* 3b（R26）：詳情彈窗放大態——popupopen 時按 localStorage 套用；.kz 用文檔級委託（capture 攔截，不外溢關閉其他浮層） */
  function popLgOn(){ try { return localStorage.getItem('kmlens_poplg') === '1'; } catch(e){ return false; } }
  function popApplyLg(content, lg){
    if (!content) return;
    content.classList.toggle('kpop-lg', !!lg);
    const b = content.querySelector('.kpop .kz');
    if (b){ b.textContent = lg ? '⤡' : '⤢'; b.title = lg ? '縮小詳情框' : '放大詳情框'; }
  }
  map.on('popupopen', () => popApplyLg(document.querySelector('.leaflet-popup-content'), popLgOn()));
  document.addEventListener('click', e => {
    const btn = e.target.closest('.kpop .kz');
    if (!btn) return;
    e.stopPropagation();
    const content = btn.closest('.leaflet-popup-content');
    if (!content) return;
    const lg = !content.classList.contains('kpop-lg');
    try { localStorage.setItem('kmlens_poplg', lg ? '1' : '0'); } catch(err){}
    popApplyLg(content, lg);
  }, true);""", '3b-3')

# ===== R27：重新載入按鈕（3c）=====

# 3c-1) shotbox 加 🔄（🔍 上方一格）
rep("""  <div id="shotbox"><button id="searchbtn" title="搜尋：座標或地名">🔍</button><button id="shotbtn" title="截圖：匯出目前畫面為圖片">📷</button><button id="setbtn" title="設置">⚙</button></div>""",
"""  <div id="shotbox"><button id="reloadbtn" title="重新載入目前檔案（外部修改後可同步）">🔄</button><button id="searchbtn" title="搜尋：座標或地名">🔍</button><button id="shotbtn" title="截圖：匯出目前畫面為圖片">📷</button><button id="setbtn" title="設置">⚙</button></div>""", '3c-1')

# 3c-2) parseData 統一快取：宿主重讀不可用時（拖放/內置示例無宿主路徑）的快取重掛載原料
rep("""function parseData(txt, name){
  const s = txt.replace(/^\\uFEFF/, '').trim();""",
"""function parseData(txt, name){
  /* 3c（R27）：快取最近一次喂入原文，供 🔄 無宿主路徑時快取重掛載 */
  try { window.__kmlensLastFeed = { t: txt, n: name }; } catch(e){}
  const s = txt.replace(/^\\uFEFF/, '').trim();""", '3c-2')

# 3c-3) hostFed 標誌：__onKmlensFile（宿主喂入，可重讀磁盤）置 true；本地 filein/拖放來源置 false
rep("""window.__onKmlensFile = function(name, text){
  try {""",
"""window.__onKmlensFile = function(name, text){
  window.__kmlensHostFed = true;
  try {""", '3c-3')
rep("""async function loadFile(file){
  if (!file) return;""",
"""async function loadFile(file){
  if (!file) return;
  window.__kmlensHostFed = false;""", '3c-3b')
rep("""  const f = e.dataTransfer.files[0]; if (!f) return;
  try {
    const parsed = await readFile(f);""",
"""  const f = e.dataTransfer.files[0]; if (!f) return;
  window.__kmlensHostFed = false;
  try {
    const parsed = await readFile(f);""", '3c-3c')

# 3c-4) 28 節：__kmlensRemount（快取兜底）+ reloadbtn 接線（宿主重讀優先，無橋環境走快取）
rep("""
</script>
</body>""",
"""
/* ===================== 28. 重新載入（R27） ===================== */
/* 快取重掛載：parseData 已快取最近一次喂入原文；zip 形態 shapefile（base64 異步鏈）不經 parseData，不覆蓋 */
function __kmlensRemount(){
  const feed = window.__kmlensLastFeed;
  if (!feed){ STATUS('尚無可重新載入的資料'); return false; }
  try {
    mount(parseData(feed.t, feed.n));
    STATUS('已重新載入（快取）');
    return true;
  } catch(e){ ERR('重新載入失敗：' + e.message); return false; }
}
$('reloadbtn').onclick = e => {
  e.stopPropagation();
  if (window.__kmlensHostFed && window.KmlensHost && window.KmlensHost.reload){
    window.KmlensHost.reload();
    return;
  }
  __kmlensRemount();
};
</script>
</body>""", '3c-4')

# 3d-1) treebar 加「全折/全展」按鈕（R28）
rep("""          <button id="tinv">反選</button>
        </div>""",
"""          <button id="tinv">反選</button>
          <button id="tfold" title="折疊全部圖層（僅樹列表顯示，不影響地圖顯隱）">全折</button>
          <button id="tunfold" title="展開全部圖層（僅樹列表顯示，不影響地圖顯隱）">全展</button>
        </div>""", '3d-1')

# 3d-2) 29 節：折疊狀態持久化（R28）——按文檔名鍵控 localStorage，name 鏈路徑 best-effort 匹配
rep("""
</script>
</body>""",
"""
/* ===================== 29. 圖層折疊（R28） ===================== */
/* 全折/全展為純 UI 操作（同搜索展開祖先形態），不觸發 buildFeature；
   折疊狀態按文檔名持久化（localStorage kmlens_fold_v1，保留最近 12 個文檔），
   路徑為 root→節點 name 鏈（\\u0001 分隔，同層重名 best-effort） */
function foldPath(n){
  const parts = [];
  for (let p = n; p && p !== root && p.name; p = p.parent) parts.unshift(p.name);
  return parts.join('\\u0001');
}
function saveFolds(){
  if (!root || !window.__kmlensDocKey) return;
  clearTimeout(saveFolds._t);
  saveFolds._t = setTimeout(() => {
    try {
      const closed = nodes.filter(n => n !== root && n.el && !n.open &&
        (n.children.length || n.feats.length)).map(foldPath);
      const all = JSON.parse(localStorage.getItem('kmlens_fold_v1') || '{}');
      all[window.__kmlensDocKey] = { closed, ts: Date.now() };
      Object.keys(all).sort((a, b) => (all[b].ts || 0) - (all[a].ts || 0))
        .slice(12).forEach(k => delete all[k]);
      localStorage.setItem('kmlens_fold_v1', JSON.stringify(all));
    } catch(e){}
  }, 300);
}
function applyFolds(){
  try {
    if (!root || !window.__kmlensDocKey) return;
    const all = JSON.parse(localStorage.getItem('kmlens_fold_v1') || '{}');
    const rec = all[window.__kmlensDocKey];
    if (!rec || !Array.isArray(rec.closed)) return;
    const closedSet = new Set(rec.closed);
    nodes.forEach(n => {
      if (n === root || !n.el) return;
      if (closedSet.has(foldPath(n)) && n.open){ n.open = false; n.el.classList.add('closed'); }
    });
  } catch(e){}
}
$('tfold').onclick = () => {
  nodes.forEach(n => {
    if (n !== root && n.el && (n.children.length || n.feats.length)){
      n.open = false; n.el.classList.add('closed');
    }
  });
  saveFolds();
};
$('tunfold').onclick = () => {
  nodes.forEach(n => {
    if (n !== root && n.el){ n.open = true; n.el.classList.remove('closed'); }
  });
  saveFolds();
};
</script>
</body>""", '3d-2')

# 3d-3) mount 內記錄文檔鍵（setName 之後）
rep("  setName(parsed.name);",
    "  setName(parsed.name);\n  window.__kmlensDocKey = parsed.name || '—';", '3d-3')

# 3d-4) mount 內 buildTreeUI 之後恢復持久化折疊狀態
rep("  buildTreeUI();",
    "  buildTreeUI();\n  applyFolds();", '3d-4')

# 3d-5) nodeEl 的 .tw 折疊點擊時保存狀態
rep("""    n.open = !n.open;
    wrap.classList.toggle('closed', !n.open);
    if (n.open) n.feats.forEach(f => { if (f.shown) buildFeature(f); });""",
"""    n.open = !n.open;
    wrap.classList.toggle('closed', !n.open);
    if (n.open) n.feats.forEach(f => { if (f.shown) buildFeature(f); });
    saveFolds();""", '3d-5')

# 3d-6) init 默認示例掛載加宿主喂入預判（R28）：避免後到的 fetch 默認鏈覆蓋宿主文件，
#       同時穩定 __kmlensDocKey（折疊持久化鍵不再漂移）
rep("""  if (parsed){
    try { mount(parsed); }
    catch(e){ ERR('初始化失敗：' + e.message); console.error(e); }
  }""",
"""  if (parsed && !window.__kmlensHostFed){
    /* R28：宿主已喂入（CLI/最近文件/拖放橋）時跳過默認示例掛載，避免後到覆蓋用戶文件 */
    try { mount(parsed); }
    catch(e){ ERR('初始化失敗：' + e.message); console.error(e); }
  }""", '3d-6')

# 3d-7) parseData 加 cache 開關（R28）：默認示例 fetch 鏈傳 false，
#       避免其污染 __kmlensLastFeed（否則 CLI 場景 🔄 快取兜底/折疊恢復會指向默認示例）
rep("""function parseData(txt, name){
  /* 3c（R27）：快取最近一次喂入原文，供 🔄 無宿主路徑時快取重掛載 */
  try { window.__kmlensLastFeed = { t: txt, n: name }; } catch(e){}""",
"""function parseData(txt, name, cache){
  /* 3c（R27）：快取最近一次喂入原文，供 🔄 無宿主路徑時快取重掛載；
     R28：默認示例 fetch 鏈傳 cache=false，不污染當前數據的快取 */
  if (cache !== false) { try { window.__kmlensLastFeed = { t: txt, n: name }; } catch(e){} }""", '3d-7')

rep("        const parsed = parseData(t, u);",
    "        const parsed = parseData(t, u, false);", '3d-7b')

rep("        return {parsed, log};",
    "        return {parsed, log, txt: t, name: u};", '3d-7c')

# 3d-8) init 默認示例掛載成功後補寫快取（R28）：緩存語義 = 當前已掛載數據；
#       宿主已喂入時跳過掛載亦跳過補寫，快取始終指向用戶當前文件
rep("""  if (parsed && !window.__kmlensHostFed){
    /* R28：宿主已喂入（CLI/最近文件/拖放橋）時跳過默認示例掛載，避免後到覆蓋用戶文件 */
    try { mount(parsed); }
    catch(e){ ERR('初始化失敗：' + e.message); console.error(e); }
  }""",
"""  if (parsed && !window.__kmlensHostFed){
    /* R28：宿主已喂入（CLI/最近文件/拖放橋）時跳過默認示例掛載，避免後到覆蓋用戶文件 */
    try {
      mount(parsed);
      /* 默認示例掛載成功後補寫快取（fetch 鏈 parseData 傳 false 不寫；供 🔄 快取兜底） */
      if (res && res.txt != null) { try { window.__kmlensLastFeed = { t: res.txt, n: res.name }; } catch(e){} }
    }
    catch(e){ ERR('初始化失敗：' + e.message); console.error(e); }
  }""", '3d-8')

# 3d-9) treebar 允許換行（R28）：五按鈕超出面板寬，反選/全折/全展會溢出不可見
rep("  .treebar{display:flex;gap:6px;align-items:center}",
    "  .treebar{display:flex;flex-wrap:wrap;gap:6px;align-items:center}", '3d-9')

# 3e-1) 標註對話框 CSS（R29，仿 setmask/setdlg）
rep("""  #proxymask{position:fixed;inset:0;z-index:10000;display:flex;align-items:center;justify-content:center;""",
"""  #notemask{position:fixed;inset:0;z-index:10000;display:flex;align-items:center;justify-content:center;
    background:rgba(1,4,9,.62);backdrop-filter:blur(3px);-webkit-backdrop-filter:blur(3px)}
  #notemask[hidden]{display:none}
  #notedlg{width:min(420px,92vw);max-height:86vh;overflow:auto;background:linear-gradient(180deg,#161b22,#11161d);
    border:1px solid #30363d;border-radius:14px;padding:18px;
    box-shadow:0 18px 50px rgba(0,0,0,.55), inset 0 1px 0 rgba(255,255,255,.04)}
  #notedlg h3{margin:0 0 14px;font-size:16px;color:#e6edf3}
  #notecoord{font-size:12px;color:#8b949e;background:#0d1117;border:1px solid #30363d;border-radius:8px;
    padding:8px 10px;margin-bottom:8px;letter-spacing:.02em}
  #notedlg input,#notedlg textarea{width:100%;box-sizing:border-box;background:#0d1117;border:1px solid #30363d;
    border-radius:8px;color:#e6edf3;font-size:13px;padding:8px 10px;outline:none;margin-bottom:8px;font-family:inherit}
  #notedlg input:focus,#notedlg textarea:focus{border-color:#3d7ef0;box-shadow:0 0 0 3px rgba(61,126,240,.22)}
  #notedesc{min-height:110px;resize:vertical;line-height:1.5}
  #noteerr{margin:0 0 8px;font-size:12px;color:#f85149}
  #noteerr[hidden]{display:none}
  #notedlg .btnrow{display:flex;gap:10px}
  #notesave{flex:1;background:linear-gradient(180deg,#f0b445,#d29922);color:#1b1206;font-weight:600;
    border:none;border-radius:8px;padding:9px 0;font-size:13px;cursor:pointer;font-family:inherit}
  #notesave:hover{filter:brightness(1.06)}
  #notedlg button.ghost{flex:1;background:transparent;color:#c9d1d9;border:1px solid #30363d;
    border-radius:8px;padding:9px 0;font-size:13px;cursor:pointer}
  #notedlg button.ghost:hover{border-color:#3d7ef0;color:#fff}
  .notecoord{font-size:11px;color:#8b949e;margin-bottom:6px;letter-spacing:.02em}
  .note-pin{background:transparent;border:0}
  .note-pin svg{filter:drop-shadow(0 2px 3px rgba(0,0,0,.45))}
  #proxymask{position:fixed;inset:0;z-index:10000;display:flex;align-items:center;justify-content:center;""", '3e-1')

# 3e-2) 標註對話框 HTML（R29，插在 proxymask 前）
rep("""<div id="proxymask" hidden>""",
"""<div id="notemask" hidden>
  <div id="notedlg" role="dialog" aria-modal="true" aria-labelledby="notettl">
    <h3 id="notettl">新增標註</h3>
    <div id="notecoord">—</div>
    <input id="notetitle" type="text" placeholder="標題（可空，預設為座標）" maxlength="80" autocomplete="off">
    <textarea id="notedesc" placeholder="描述（可空）"></textarea>
    <p id="noteerr" hidden></p>
    <div class="btnrow">
      <button id="notesave" type="button">保存並同步</button>
      <button id="noteno" type="button" class="ghost">取消</button>
    </div>
  </div>
</div>

<div id="proxymask" hidden>""", '3e-2')

# 3e-3) 右鍵菜單加「新增標註」行（R29）+ 菜單高度調整
rep("""  });
  mask.addEventListener('click', closeCoordMenu);""",
"""  });
  const noteRow = document.createElement('button');
  noteRow.textContent = '新增標註';
  noteRow.style.cssText = 'display:block;width:100%;text-align:left;background:none;border:0;color:#c9d1d9;'+
    'padding:6px 8px;border-radius:6px;cursor:pointer;font-size:12px;font-family:inherit';
  noteRow.onmouseenter = () => { noteRow.style.background = '#21262d'; noteRow.style.color = '#fff'; };
  noteRow.onmouseleave = () => { noteRow.style.background = 'none'; noteRow.style.color = '#c9d1d9'; };
  noteRow.onclick = ev => { ev.stopPropagation(); closeCoordMenu(); openNoteDlg(lat, lng); };
  menu.appendChild(noteRow);
  mask.addEventListener('click', closeCoordMenu);""", '3e-3')

rep("  const mw = 220, mh = 130;",
    "  const mw = 220, mh = 170;", '3e-3b')

# 3e-4) mount 內掛載後恢復標註（R29）
rep("  applyFolds();",
    "  applyFolds();\n  applyNotes();", '3e-4')

# 3e-5) 30 節：標註（R29）——對話框 + 標註圖層 + localStorage 持久化 + 橋同步 gscratchpad
rep("""
</script>
</body>""",
"""
/* ===================== 30. 標註（R29） ===================== */
/* 右鍵「新增標註」→ 模態對話框（標題/坐標/描述）→ 落圖 marker（.kpop 結構，復用彈窗縮放/釘頂）+
   localStorage kmlens_notes_v1 按文檔名持久化 + 橋 captureNote 同步 gscratchpad（CLI append，靜默降級） */
let annots = null;
let noteDlgPt = null;
let notesCur = null;   /* R32：內存權威標註列表（側車恢復後 localStorage 不可作保存依據，防覆蓋丟數據） */
function ensureAnnots(){
  if (!annots || (typeof map !== 'undefined' && map && !map.hasLayer(annots)))
    annots = L.layerGroup().addTo(map);
  return annots;
}
function noteKeyOf(docKey){
  let k = 'kmlens:' + encodeURIComponent(docKey || 'notes');
  return k.length > 200 ? k.slice(0, 200) : k;
}
function noteListOf(docKey){
  try {
    const all = JSON.parse(localStorage.getItem('kmlens_notes_v1') || '{}');
    return Array.isArray(all[docKey]) ? all[docKey] : [];
  } catch(e){ return []; }
}
function noteSaveList(docKey, arr){
  try {
    const all = JSON.parse(localStorage.getItem('kmlens_notes_v1') || '{}');
    all[docKey] = arr;
    localStorage.setItem('kmlens_notes_v1', JSON.stringify(all));
  } catch(e){}
}
function openNoteDlg(lat, lng){
  noteDlgPt = { lat, lng };
  $('notecoord').textContent = fmtDMS(lat, 'N', 'S') + ' ' + fmtDMS(lng, 'E', 'W') +
    '  (' + lat.toFixed(6) + ', ' + lng.toFixed(6) + ')';
  $('notetitle').value = '';
  $('notedesc').value = '';
  $('noteerr').hidden = true;
  $('notemask').hidden = false;
  setTimeout(() => { try { $('notetitle').focus(); } catch(err){} }, 60);
}
function closeNoteDlg(){ $('notemask').hidden = true; noteDlgPt = null; }
function noteMdText(n){
  return '### ' + (n.title || ('標註 ' + n.lat.toFixed(5) + ', ' + n.lng.toFixed(5))) + '\\n' +
    '- 座標：' + n.lat.toFixed(6) + ', ' + n.lng.toFixed(6) + '\\n' +
    '- 文件：' + (window.__kmlensDocKey || '—') + '\\n' +
    '- 時間：' + new Date(n.ts).toLocaleString('zh-TW') + '\\n' +
    (n.desc ? '\\n' + n.desc + '\\n' : '');
}
function noteMarker(n){
  /* R29：DivIcon 內聯 SVG 釘子（無 PNG 資產依賴；自定義 className 避開 leaflet-div-icon 白底默認樣式）；
     R33：noteId 存 marker options 供刪除時定位 */
  return L.marker([n.lat, n.lng], { title: n.title || '標註', noteId: n.id || '', icon: L.divIcon({
      className: 'note-pin',
      html: '<svg width="22" height="30" viewBox="0 0 22 30" xmlns="http://www.w3.org/2000/svg">' +
        '<path d="M11 0C4.9 0 0 4.9 0 11c0 7.2 8.6 15.4 10.2 19.2a1 1 0 0 0 1.7 0C13.4 26.4 22 18.2 22 11 22 4.9 17.1 0 11 0z" fill="#f0b445" stroke="#1b1206" stroke-width="1.2"/>' +
        '<circle cx="11" cy="11" r="4.5" fill="#1b1206"/></svg>',
      iconSize: [22, 30], iconAnchor: [11, 30], popupAnchor: [0, -30]
  }) }).bindPopup(
    '<div class="kpop"><div class="khd"><span class="kttl">' + esc(n.title || '標註') +
    '</span><button class="kdel" data-knid="' + esc(n.id || '') + '" title="刪除此標註">🗑</button>' +
    '<button class="kz" title="放大／縮小詳情框">⤢</button></div>' +
    '<div class="notecoord">' + esc(fmtDMS(n.lat, 'N', 'S') + ' ' + fmtDMS(n.lng, 'E', 'W')) + '</div>' +
    (n.desc ? '<div>' + esc(n.desc) + '</div>' : '') + '</div>');
}
function applyNotes(){
  if (!root || typeof L === 'undefined' || typeof map === 'undefined' || !map) return;
  /* R33：側車為唯一權威（宿主投喂的磁盤文件必注入——有側車=其 notes，無/非法=空數組），
     刪除側車 JSON 後重開即為空；非宿主鏈（fetch 示例/拖放，__kmlensHostFed=false）
     維持 localStorage 回退。__kmlensSidecarLast 供刷新緩存重掛載時復用 */
  let arr = null;
  if (window.__kmlensHostFed) {
    try {
      if (Array.isArray(window.__kmlensSidecarNotes)) arr = window.__kmlensSidecarNotes;
      else if (Array.isArray(window.__kmlensSidecarLast)) arr = window.__kmlensSidecarLast;
    } catch(e){}
    if (arr !== null) window.__kmlensSidecarLast = arr;
  }
  if (arr === null) arr = noteListOf(window.__kmlensDocKey || '');
  notesCur = arr.slice();
  annots = L.layerGroup().addTo(map);
  arr.forEach(n => { try { noteMarker(n).addTo(annots); } catch(err){} });
}
function deleteNote(id){
  /* R33：刪除標註——以 notesCur 為基準同步 localStorage + 側車（saveNotes 橋） */
  if (!notesCur) notesCur = noteListOf(window.__kmlensDocKey || '');
  const i = notesCur.findIndex(n => n.id === id);
  if (i < 0) return;
  notesCur.splice(i, 1);
  noteSaveList(window.__kmlensDocKey || 'notes', notesCur);
  try {
    const rm = [];
    if (annots) annots.eachLayer(l => { if (l.options && l.options.noteId === id) rm.push(l); });
    rm.forEach(l => annots.removeLayer(l));
  } catch(err){}
  if (window.KmlensHost && typeof window.KmlensHost.saveNotes === 'function') {
    try { window.KmlensHost.saveNotes(JSON.stringify({ version: 1, doc: window.__kmlensDocKey || 'notes', notes: notesCur })); } catch(err){}
  }
  STATUS('標註已刪除');
}
document.addEventListener('click', e => {
  const b = e.target.closest ? e.target.closest('.kdel') : null;
  if (!b) return;
  e.preventDefault(); e.stopPropagation();
  deleteNote(b.getAttribute('data-knid'));
}, true);
$('noteno').onclick = e => { e.stopPropagation(); closeNoteDlg(); };
$('notemask').addEventListener('click', e => { if (e.target === $('notemask')) closeNoteDlg(); });
document.addEventListener('keydown', e => { if (e.key === 'Escape' && !$('notemask').hidden) closeNoteDlg(); });
$('notesave').onclick = e => {
  e.stopPropagation();
  if (!noteDlgPt) { closeNoteDlg(); return; }
  const t = $('notetitle').value.trim();
  const d = $('notedesc').value.trim();
  const n = { id: 'n' + Date.now() + Math.random().toString(36).slice(2, 7),
              lat: noteDlgPt.lat, lng: noteDlgPt.lng, title: t, desc: d, ts: Date.now() };
  const docKey = window.__kmlensDocKey || 'notes';
  const arr = notesCur === null ? noteListOf(docKey) : notesCur;   /* R32：以內存權威列表為基準 */
  arr.push(n);
  notesCur = arr;
  noteSaveList(docKey, arr);
  if (window.KmlensHost && typeof window.KmlensHost.saveNotes === 'function') {
    try { window.KmlensHost.saveNotes(JSON.stringify({ version: 1, doc: docKey, notes: arr })); } catch(err){}
  }
  try { ensureAnnots(); noteMarker(n).addTo(annots); } catch(err){}
  closeNoteDlg();
  STATUS('標註已建立');
  if (window.KmlensHost && typeof window.KmlensHost.captureNote === 'function') {
    try {
      window.KmlensHost.captureNote(noteKeyOf(docKey), docKey,
        n.lat.toFixed(6) + ', ' + n.lng.toFixed(6), noteMdText(n));
      STATUS('標註已建立並同步');
    } catch(err){ /* 契約 §6.3：靜默降級 */ }
  }
};
</script>
</body>""", '3e-5')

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

# ===== R31：正北復位按鈕 + Shift 調整方向與偽3D（leaflet-rotate 0.6.2 本地化） =====

# 3g-1) 插件加載（緊跟 leaflet）。R31b：pitchDrag/shiftKeyRotate 均關閉（見 3g-2），
#       插件的右鍵 pitch 拖拽與 Shift 滾輪處理器不再掛鉤，右鍵標註無衝突、無需覆蓋
rep("""    await loadScriptSeq(['./leaflet/leaflet.js']);
""", """    await loadScriptSeq(['./leaflet/leaflet.js']);
    await loadScriptSeq(['./rotate/leaflet-rotate.js'])
      .catch(() => console.warn('leaflet-rotate 未載入，旋轉停用'));
""", '3g-1')

# 3g-2) map 開啟旋轉（自管 🧭 按鈕，不用插件 rotateControl）。
#       R31b：pitchDrag:false + shiftKeyRotate:false——①真機實證 WebKitGTK 對 rotateX 3D 變換的
#       瓦片合成有缺陷（pitch 大時地面全黑，瓦片已加載不可見），偽3D 暫禁用；②GTK 會把 Shift+滾輪
#       轉成橫向捲動（deltaX≠0/deltaY=0），插件 _handleShiftScroll 用 sign(deltaY) 恒等無操作，
#       Shift 滾輪改由 31 節自管（鍵盤 Shift 狀態追蹤 + deltaY||deltaX 取軸向）
rep("""  map = L.map('map', {
    center:[17.2,-90.2], zoom:6, minZoom:2, maxZoom:20,
    zoomControl:false, attributionControl:false, preferCanvas:true
  });
""", """  map = L.map('map', {
    center:[17.2,-90.2], zoom:6, minZoom:2, maxZoom:20,
    zoomControl:false, attributionControl:false, preferCanvas:true,
    rotate:true, bearing:0, pitch:0, rotateControl:false, pitchDrag:false, shiftKeyRotate:false   /* R31/R31b */
  });
""", '3g-2')

# 3g-3) shotbox 列加 🧭（🔄 上方一格）+ 未復位態淡化樣式
rep("""  <div id="shotbox"><button id="reloadbtn" title="重新載入目前檔案（外部修改後可同步）">🔄</button>""",
"""  <div id="shotbox"><button id="northbtn" title="正北復位（Shift+拖拽 / Shift+滾輪：旋轉方向）">🧭</button><button id="reloadbtn" title="重新載入目前檔案（外部修改後可同步）">🔄</button>""", '3g-3')
rep("""  body.side-open #side{right:50px}""",
"""  body.side-open #side{right:50px}
  #zoombox button.off{opacity:.45}""", '3g-4')

# 3g-5) 31 節：🧭 接線 + Shift+左鍵拖拽（水平→bearing）+ 自管 Shift 滾輪 + 指針隨向旋轉
#       R31b：去 pitch（WebKitGTK 3D 合成缺陷黑屏）、Shift 滾輪自管（GTK 軸向轉換致插件 handler 無操作）
rep("""
</script>
</body>""",
"""
/* ===================== 31. 正北復位與姿態（R31/R31b） ===================== */
/* 🧭 點擊 resetNorthPitch（正北+俯仰歸零）；Shift+左鍵拖拽：水平→bearing；
   Shift+滾輪→bearing（31 節自管：鍵盤 Shift 狀態追蹤 + deltaY||deltaX 取軸向，
   因 GTK 會把 Shift+滾輪轉成橫向捲動 deltaY=0、插件 sign(deltaY) 恒等無操作）；
   偽3D（pitch）因 WebKitGTK 3D 合成缺陷（真機實證 pitch 大時地面瓦片全黑）暫禁用 */
(function(){
  const nb = document.getElementById('northbtn');
  function ready(){ return typeof map !== 'undefined' && map && typeof map.getBearing === 'function'; }
  function updBtn(){
    if (!nb || !ready()) return;
    const b = map.getBearing() || 0, p = map.getPitch() || 0;
    const on = Math.abs(b) > .01 || Math.abs(p) > .01;
    nb.classList.toggle('off', !on);
    nb.style.transform = Math.abs(b) > .01 ? ('rotate(' + (-b) + 'deg)') : '';
  }
  if (nb) nb.addEventListener('click', e => {
    e.stopPropagation();
    if (!ready()) return;
    map.resetNorthPitch({animate:true});
    setTimeout(updBtn, 700);
  });
  /* Shift 狀態追蹤：滾輪事件本身在 GTK 下 shiftKey/軸向不可靠，改用鍵盤態 */
  let shiftDown = false;
  window.addEventListener('keydown', e => { if (e.key === 'Shift') shiftDown = true; });
  window.addEventListener('keyup', e => { if (e.key === 'Shift') shiftDown = false; });
  window.addEventListener('blur', () => { shiftDown = false; });
  window.__kmlensShiftDown = () => shiftDown;
  (function w(){
    if (!ready()) return setTimeout(w, 120);
    /* Shift+滾輪旋轉：容器捕獲階段，先於 Leaflet 滾輪縮放 */
    map.getContainer().addEventListener('wheel', ev => {
      if (!shiftDown) return;
      const d = (Math.abs(ev.deltaY) >= Math.abs(ev.deltaX)) ? ev.deltaY : ev.deltaX;
      if (!d) return;
      ev.preventDefault(); ev.stopPropagation();
      map.setBearing(map.getBearing() + Math.sign(d) * 5);
    }, {passive:false, capture:true});
    map.on('rotate', updBtn); map.on('pitch', updBtn);
    updBtn();
  })();
  /* Shift+左鍵拖拽（水平→bearing）：document 捕獲階段攔截，先於 Leaflet 拖拽 handler，避免同時平移 */
  document.addEventListener('mousedown', ev => {
    if (!ev.shiftKey || ev.button !== 0) return;
    if (!ready() || !map.options.rotate) return;
    if (!map.getContainer().contains(ev.target)) return;
    ev.preventDefault(); ev.stopPropagation();
    const x0 = ev.clientX, b0 = map.getBearing() || 0;
    const mv = e => { map.setBearing(b0 + (e.clientX - x0) * .3); };
    const up = () => { document.removeEventListener('mousemove', mv); document.removeEventListener('mouseup', up); };
    document.addEventListener('mousemove', mv);
    document.addEventListener('mouseup', up);
  }, true);
})();
</script>
</body>""", '3g-5')

# 3j-0) MBTiles 入口提前以隊列樁定義：onPageFinished 可能早於主腳本尾段執行（R34 真機實證），
#       宿主 flush 時若 window.__kmlensMbtiles 尚為 undefined，`fn && fn(...)` 會靜默丟調用；
#       樁先收進隊列，32 節真實現接管後 drain
rep("""window.__onKmlensFile = function(name, text){""",
"""/* 3j（R34）：MBTiles 入口隊列樁（真實現在 32 節接管並 drain） */
window.__kmlensMbtiles = function(name, url, bounds, minzoom, maxzoom){
  (window.__kmlensMbtilesQueue = window.__kmlensMbtilesQueue || []).push([name, url, bounds, minzoom, maxzoom]);
};
window.__onKmlensFile = function(name, text){""", '3j-0')

# 3k-0) edge-to-edge insets 入口樁：真實現在 32 節接管後套用最後一次參數
#       （insets 是狀態而非事件，樁僅記錄；onPageFinished 可能早於主腳本尾段，同 3j-0 教訓）
rep("""window.__kmlensMbtiles = function(name, url, bounds, minzoom, maxzoom){
  (window.__kmlensMbtilesQueue = window.__kmlensMbtilesQueue || []).push([name, url, bounds, minzoom, maxzoom]);
};""",
"""window.__kmlensSetInset = function(top, bottom){
  window.__kmlensSetInsetArgs = [top, bottom];
};
window.__kmlensMbtiles = function(name, url, bounds, minzoom, maxzoom){
  (window.__kmlensMbtilesQueue = window.__kmlensMbtilesQueue || []).push([name, url, bounds, minzoom, maxzoom]);
};""", '3k-0')

# ===== R34：左側圖標豎列（WMS / MBTiles）+ WMS 對話框 + MBTiles 疊層 + 觸屏雙指旋轉 =====

# 3j-1) 左側居中豎列圖標欄 CSS（錨 3g-4 引入的 zoombox off 樣式）
rep("""  #zoombox button.off{opacity:.45}""", """  #zoombox button.off{opacity:.45}
  /* 3j（R34）：左側居中豎列圖標欄（WMS / MBTiles） */
  #leftbar{position:absolute;left:10px;top:50%;transform:translateY(-50%);z-index:1000;display:flex;flex-direction:column;gap:8px}
  #leftbar button{width:34px;height:34px;border-radius:9px;border:1px solid #30363d;background:rgba(22,27,34,.8);color:#c9d1d9;cursor:pointer;font-size:15px;line-height:1;display:flex;align-items:center;justify-content:center;padding:0}
  #leftbar button:hover{border-color:#3d7ef0;color:#fff}
  /* 3k（R35）：Android edge-to-edge —— 顶层元素避讓狀態欄、圖標原位
     （html.kmlens-edge 類由宿主 insets 橋啟用；桌面 WebKitGTK 無類注入，零回歸）
     頂部不避讓：#main 頂到屏幕頂（地圖繪入狀態欄底下），側欄等浮層 top 各自補償；
     底部經 body padding-bottom 避讓導航條/鍵盤，shotbox 相對 #main 底邊自動原位 */
  html.kmlens-edge body{padding-bottom:var(--kmlens-bottom,0px)}
  html.kmlens-edge #side{top:calc(12px + var(--kmlens-top,0px))}
  html.kmlens-edge #zoombox{top:calc(12px + var(--kmlens-top,0px))}
  html.kmlens-edge #bmwrap{top:calc(12px + var(--kmlens-top,0px))}
  html.kmlens-edge #leftbar{top:calc(50% + var(--kmlens-top,0px) / 2)}""", '3k-1')

# 3l-2) 刪除「全期」固定預設（R37，用戶拍板）：按鈕與 PRESETS.all 一併移除
#       「資料全距」為 tb/te 自適應預設且加載後默認激活，功能覆蓋「全期」；
#       全期 max:1750 為瑪雅示例硬編碼，對超出 1750 的數據（如 1980–2026）會鉗斷時間軸
rep("""  <button data-preset="all">全期</button>
<!--  <button data-preset="late" class="on">後古典期</button>""",
"""<!--  <button data-preset="late" class="on">後古典期</button>""", '3l-2')
rep("""const PRESETS = {
  all : {min:-2000, max:1750, step:250, label:'全期'},
  late:""",
"""const PRESETS = {
  late:""", '3l-2b')

# 3l-3) 刪除「年份 xxxx」重複文本（R39，用戶拍板）：setYear 同步更新 #year 與 #jump，
#       輸入框恆為當前年份，文本無獨立信息量；保留「年份」標籤與輸入框
#       （負數年份輸入框顯示 -2000，不再有「前2000」形態）
rep("""  <span>年份 <b id="year">—</b></span>""",
"""  <span>年份</span>""", '3l-3')
rep("""  $('year').textContent = year < 0 ? '前' + (-year) : year;
  $('jump').value = year;""",
"""  $('jump').value = year;""", '3l-3b')

# 3j-2) leftbar HTML（shotbox 行後追加，不動 shotbox 行本身——R22 校驗正則依賴其原樣）
rep("""  <div id="shotbox"><button id="northbtn" title="正北復位（Shift+拖拽 / Shift+滾輪：旋轉方向）">🧭</button><button id="reloadbtn" title="重新載入目前檔案（外部修改後可同步）">🔄</button><button id="searchbtn" title="搜尋：座標或地名">🔍</button><button id="shotbtn" title="截圖：匯出目前畫面為圖片">📷</button><button id="setbtn" title="設置">⚙</button></div>""",
"""  <div id="shotbox"><button id="northbtn" title="正北復位（Shift+拖拽 / Shift+滾輪：旋轉方向）">🧭</button><button id="reloadbtn" title="重新載入目前檔案（外部修改後可同步）">🔄</button><button id="searchbtn" title="搜尋：座標或地名">🔍</button><button id="shotbtn" title="截圖：匯出目前畫面為圖片">📷</button><button id="setbtn" title="設置">⚙</button></div>
  <div id="leftbar"><button id="wmsbtn" title="WMS 圖層：貼入含 LAYERS 參數的 WMS 位址">🗺</button><button id="mbtbtn" title="MBTiles：開啟本地柵格瓦片包">▦</button></div>""", '3j-2')

# 3j-3) WMS 對話框 CSS（錨 3a-2 搜尋浮層 CSS 尾）
rep("""  .searchrow span{font-size:11px;color:#8b949e}""", """  .searchrow span{font-size:11px;color:#8b949e}
  /* 3j（R34）：WMS 對話框（形態同搜尋浮層） */
  #wmsmask{position:fixed;inset:0;background:rgba(0,0,0,.45);z-index:8800;display:flex;align-items:flex-start;justify-content:center}
  #wmsmask[hidden]{display:none}
  #wmsdlg{position:relative;margin-top:52px;width:min(480px,92vw);background:#161b22;border:1px solid #30363d;border-radius:10px;padding:12px;box-shadow:0 14px 40px rgba(0,0,0,.5)}
  #wmsx{position:absolute;top:7px;right:7px;width:24px;height:24px;border-radius:6px;border:1px solid #30363d;background:#21262d;color:#8b949e;cursor:pointer;font-size:12px;line-height:1;display:flex;align-items:center;justify-content:center;padding:0}
  #wmsx:hover{border-color:#3d7ef0;color:#fff}
  #wmsdlg .wttl{font-size:12.5px;color:#8b949e;margin-bottom:8px}
  #wmsdlg .wrow{display:flex;gap:6px}
  #wmsdlg input{flex:1;min-width:0;background:#0d1117;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:7px 9px;font-size:13px;outline:none}
  #wmsdlg input:focus{border-color:#3d7ef0}
  #wmsdlg button.wgo{background:#21262d;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:7px 12px;cursor:pointer;font-size:12.5px;white-space:nowrap}
  #wmsdlg button.wgo:hover{border-color:#3d7ef0;color:#fff}
  #wmstip{margin-top:8px;font-size:12px;color:#8b949e}""", '3j-3')

# 3j-4) WMS 對話框 HTML（錨 3a-3 引入的 searchmask 尾+tip）
rep("""</div></div>

<div id="tip"></div>""",
"""</div></div>

<div id="wmsmask" hidden><div id="wmsdlg">
  <button id="wmsx" title="關閉（Esc）" aria-label="關閉 WMS">✕</button>
  <div class="wttl">WMS 圖層：貼入含 LAYERS 參數的 WMS 位址（GetMap/GetCapabilities 皆可）；清空並套用可移除圖層</div>
  <div class="wrow"><input id="wmsin" placeholder="https://…/geoserver/wms?LAYERS=圖層名" autocomplete="off"><button id="wmsgo" type="button" class="wgo">套用</button></div>
  <div id="wmstip" hidden></div>
</div></div>

<div id="tip"></div>""", '3j-4')

# 3j-5) 32 節：WMS 接線 + __kmlensMbtiles 疊層入口（宿主鏈，置 hostFed=true 供 🔄 重讀）
rep("""
</script>
</body>""",
"""
/* ===================== 32. WMS 圖層與 MBTiles 疊層（R34） ===================== */
/* 注意：頂層執行時 Leaflet 尚未載入（同 27 節紀律），L 一律在使用時引用 */
(function(){
  let wmsLayer = null, mbtLayer = null;
  function ready(){ return typeof map !== 'undefined' && map; }
  function openWms(){ $('wmsmask').hidden = false; const i = $('wmsin'); i.focus(); i.select(); }
  function closeWms(){ $('wmsmask').hidden = true; }
  function applyWms(){
    const show = m => { const tip = $('wmstip'); tip.textContent = m; tip.hidden = false; };
    const url = ($('wmsin').value || '').trim();
    if (!url){
      if (wmsLayer && ready()){ map.removeLayer(wmsLayer); wmsLayer = null; }
      STATUS('已移除 WMS 圖層'); closeWms(); return;
    }
    if (!/^https?:\\/\\//i.test(url)) return show('位址需以 http:// 或 https:// 開頭');
    let base = url; const params = {};
    const qi = url.indexOf('?');
    if (qi >= 0){
      base = url.slice(0, qi);
      url.slice(qi + 1).split('&').forEach(kv => {
        const p = kv.indexOf('=');
        if (p > 0) params[kv.slice(0, p).toLowerCase()] = decodeURIComponent(kv.slice(p + 1));
      });
    }
    const layers = params.layers || params.layer || params.layernames;
    if (!layers) return show('URL 需含 LAYERS 參數（可直接貼 GetMap 完整位址）');
    if (!ready()) return show('地圖尚未就緒');
    const wp = { layers, format: params.format || 'image/png', transparent: true };
    if (params.version) wp.version = params.version;
    if (params.styles) wp.styles = params.styles;
    if (params.crs) wp.crs = params.crs;
    try {
      if (wmsLayer) map.removeLayer(wmsLayer);
      wmsLayer = L.tileLayer.wms(base, wp).addTo(map);
      STATUS('WMS：' + layers);
      closeWms();
    } catch(e){ show('WMS 失敗：' + e.message); }
  }
  $('wmsbtn').onclick = e => { e.stopPropagation(); openWms(); };
  $('wmsgo').onclick = e => { e.stopPropagation(); applyWms(); };
  $('wmsx').onclick = e => { e.stopPropagation(); closeWms(); };
  $('wmsmask').addEventListener('click', e => { if (e.target === $('wmsmask')) closeWms(); });
  window.addEventListener('keydown', e => {
    if (e.key === 'Escape' && !$('wmsmask').hidden) closeWms();
    else if (e.key === 'Enter' && !$('wmsmask').hidden && document.activeElement === $('wmsin')) applyWms();
  });
  /* MBTiles 疊層入口：宿主（Android）讀元數據後調用；url 為宿主供瓦片的同源模板。
     map 由 init 異步創建（onPageFinished 早於 Leaflet 就緒，R34 真機實證會丟調用），排隊等就緒再掛層 */
  window.__kmlensMbtiles = function(name, url, bounds, minzoom, maxzoom){
    window.__kmlensHostFed = true;
    window.__kmlensMbtilesCalled = (window.__kmlensMbtilesCalled || 0) + 1;
    (function w(){
      if (!ready()) return setTimeout(w, 100);
      try {
        if (mbtLayer){ map.removeLayer(mbtLayer); mbtLayer = null; }
        mbtLayer = L.tileLayer(url, {
          minZoom: minzoom || 0, maxZoom: maxzoom || 22, maxNativeZoom: maxzoom || 22,
          attribution: 'MBTiles · ' + (name || '瓦片包')
        }).addTo(map);
        if (bounds && bounds.length === 4){
          const b = L.latLngBounds([bounds[1], bounds[0]], [bounds[3], bounds[2]]);
          mbtLayer.options.bounds = b;
          map.fitBounds(b);
        }
        STATUS('MBTiles：' + (name || '瓦片包'));
      } catch(e){ ERR('MBTiles 失敗：' + e.message); }
    })();
  };
  /* 3j-0 樁排隊的宿主調用在此 drain（真實現已接管 window.__kmlensMbtiles） */
  (window.__kmlensMbtilesQueue || []).forEach(function(a){
    window.__kmlensMbtiles(a[0], a[1], a[2], a[3], a[4]);
  });
  $('mbtbtn').onclick = e => {
    e.stopPropagation();
    if (window.KmlensHost && window.KmlensHost.pickFile) window.KmlensHost.pickFile();
  };
})();
</script>
</body>""", '3j-5')

# 3k-2) edge-to-edge insets 接管：狀態欄/導航條/鍵盤高度進 CSS 變量，html.kmlens-edge 啟用補償
#       （插在 3j-5 尾段，腳本尾段執行時接管；3k-0 樁記錄的最後參數在此套用）
rep("""  $('mbtbtn').onclick = e => {
    e.stopPropagation();
    if (window.KmlensHost && window.KmlensHost.pickFile) window.KmlensHost.pickFile();
  };""",
"""  /* 3k（R35）：edge-to-edge insets 接管——宿主 insets 橋調用；樁記錄的最後參數套用 */
  window.__kmlensSetInset = function(top, bottom){
    try {
      const d = document.documentElement;
      d.style.setProperty('--kmlens-top', (top || 0) + 'px');
      d.style.setProperty('--kmlens-bottom', (bottom || 0) + 'px');
      if ((top || 0) > 0 || (bottom || 0) > 0) d.classList.add('kmlens-edge');
      else d.classList.remove('kmlens-edge');
      /* 3l（R38）：Android 版權精簡——僅留「底圖 © Esri」右下內聯。放在 setInset 內冪等執行：
         宿主 insets 橋可能在尾段之後才直調（頁面就緒時序），類啟用時機不確定，
         獨立尾段 trim 會錯過；桌面無宿主調用永不觸發，長版權原文保留 */
      const at = document.getElementById('attr');
      if (at && d.classList.contains('kmlens-edge'))
        at.innerHTML = '底圖 © <a href="https://www.esri.com/" target="_blank" rel="noopener">Esri</a>';
    } catch(e){}
  };
  if (window.__kmlensSetInsetArgs){
    const a = window.__kmlensSetInsetArgs;
    window.__kmlensSetInset(a[0], a[1]);
    delete window.__kmlensSetInsetArgs;
  }
  $('mbtbtn').onclick = e => {
    e.stopPropagation();
    if (window.KmlensHost && window.KmlensHost.pickFile) window.KmlensHost.pickFile();
  };""", '3k-2')

# 3j-6) 33 節：觸屏雙指旋轉（兩指角度差 → bearing；不 preventDefault，捏合縮放並行）
rep("""
</script>
</body>""",
"""
/* ===================== 33. 觸屏雙指旋轉（R34） ===================== */
(function(){
  function ready(){ return typeof map !== 'undefined' && map && typeof map.setBearing === 'function'; }
  function ang(ts){
    return Math.atan2(ts[1].clientY - ts[0].clientY, ts[1].clientX - ts[0].clientX) * 180 / Math.PI;
  }
  const el = document.getElementById('map');
  if (!el) return;
  let st = null;
  el.addEventListener('touchstart', e => {
    if (!ready() || !map.options.rotate) return;
    st = (e.touches.length === 2) ? { a: ang(e.touches), b: map.getBearing() || 0 } : null;
  }, {passive:true});
  el.addEventListener('touchmove', e => {
    if (!st || e.touches.length !== 2) return;
    let d = ang(e.touches) - st.a;
    if (d > 180) d -= 360; else if (d < -180) d += 360;
    if (Math.abs(d) > .2) map.setBearing(st.b + d);
  }, {passive:true});
  ['touchend','touchcancel'].forEach(t => el.addEventListener(t, () => { st = null; }, {passive:true}));
})();
</script>
</body>""", '3j-6')

# ===== R42：視窗四至（⛶ 一鍵獲取當前視窗上下左右經緯 + 旋轉後四角） =====

# 3m-1) CSS（復用 WMS 對話框視覺風格）
rep("""  #wmstip{margin-top:8px;font-size:12px;color:#8b949e}""", """  #wmstip{margin-top:8px;font-size:12px;color:#8b949e}
  /* R42b：作者 display:flex 會壓過 UA 的 [hidden]{display:none}（特異性 1,0,0 > 0,1,0），
     導致 mask 類彈窗默認打開且 hidden=true 關不掉——全局 !important 規則一次性修正所有彈窗 */
  [hidden]{display:none!important}
  #extmask{position:fixed;inset:0;background:rgba(0,0,0,.45);z-index:8800;display:flex;align-items:center;justify-content:center}
  #extdlg{position:relative;width:min(92vw,340px);max-height:78vh;overflow:auto;background:#161b22;border:1px solid #30363d;border-radius:10px;padding:12px;box-shadow:0 14px 40px rgba(0,0,0,.5)}
  #extx{position:absolute;top:8px;right:8px;width:24px;height:24px;border-radius:6px;border:1px solid #30363d;background:#21262d;color:#8b949e;cursor:pointer;font-size:12px;display:flex;align-items:center;justify-content:center;padding:0}
  #extx:hover{border-color:#3d7ef0;color:#fff}
  #extdlg .ettl{font-size:12.5px;color:#8b949e;margin-bottom:8px}
  #extdlg .erow{display:flex;align-items:center;gap:8px;margin-bottom:6px}
  #extdlg .elb{flex:0 0 34px;font-size:12.5px;color:#8b949e}
  #extdlg code.ev{flex:1;min-width:0;background:#0d1117;border:1px solid #30363d;border-radius:6px;color:#c9d1d9;padding:6px 9px;font-size:12.5px;cursor:pointer;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  #extdlg code.ev:hover{border-color:#3d7ef0;color:#fff}
  #extdlg .ettl2{font-size:12.5px;color:#8b949e;margin:12px 0 8px}
  #extdlg .ewrap{display:flex;justify-content:flex-end;margin-top:8px}
  #extdlg button.ecopy{background:#21262d;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:6px 12px;cursor:pointer;font-size:12.5px;white-space:nowrap}
  #extdlg button.ecopy:hover{border-color:#3d7ef0;color:#fff}
  #exttip{margin-top:8px;font-size:12px;color:#3fb950}""", '3m-1')

# 3m-2) shotbox 列首加 ⛶（🧭 上方）
rep("""  <div id="shotbox"><button id="northbtn" title="正北復位（Shift+拖拽 / Shift+滾輪：旋轉方向）">🧭</button><button id="reloadbtn" title="重新載入目前檔案（外部修改後可同步）">🔄</button><button id="searchbtn" title="搜尋：座標或地名">🔍</button><button id="shotbtn" title="截圖：匯出目前畫面為圖片">📷</button><button id="setbtn" title="設置">⚙</button></div>
  <div id="leftbar">""",
"""  <div id="shotbox"><button id="extbtn" title="視窗四至：獲取當前視窗上下左右經緯度（N,S,W,E 可複製）">⛶</button><button id="northbtn" title="正北復位（Shift+拖拽 / Shift+滾輪：旋轉方向）">🧭</button><button id="reloadbtn" title="重新載入目前檔案（外部修改後可同步）">🔄</button><button id="searchbtn" title="搜尋：座標或地名">🔍</button><button id="shotbtn" title="截圖：匯出目前畫面為圖片">📷</button><button id="setbtn" title="設置">⚙</button></div>
  <div id="leftbar">""", '3m-2')

# 3m-3) 對話框 HTML（錨 3j-4 引入的 wmsmask 尾+tip）
rep("""<div id="tip"></div>""",
"""<div id="extmask" hidden><div id="extdlg">
  <button id="extx" title="關閉（Esc）" aria-label="關閉視窗四至">✕</button>
  <div class="ettl">當前視窗四至（度，WGS84）——點數值複製單值</div>
  <div class="erow"><span class="elb">北</span><code class="ev" id="extn">—</code></div>
  <div class="erow"><span class="elb">南</span><code class="ev" id="exts">—</code></div>
  <div class="erow"><span class="elb">西</span><code class="ev" id="extw">—</code></div>
  <div class="erow"><span class="elb">東</span><code class="ev" id="exte">—</code></div>
  <div class="ewrap"><button id="extcopyn" type="button" class="ecopy">複製 N,S,W,E</button></div>
  <div class="ettl2">四角（旋轉後螢幕角點，緯度,經度）——順序 NW,NE,SW,SE</div>
  <div class="erow"><span class="elb">西北</span><code class="ev" id="extnw">—</code></div>
  <div class="erow"><span class="elb">東北</span><code class="ev" id="extne">—</code></div>
  <div class="erow"><span class="elb">西南</span><code class="ev" id="extsw">—</code></div>
  <div class="erow"><span class="elb">東南</span><code class="ev" id="extse">—</code></div>
  <div class="ewrap"><button id="extcopyc" type="button" class="ecopy">複製四角</button></div>
  <div id="exttip" hidden></div>
</div></div>

<div id="tip"></div>""", '3m-3')

# 3m-4) 33 節：四至接線（打開時填充；旋轉態 getBounds/角點由 leaflet-rotate 修正換算）
rep("""
</script>
</body>""",
"""
</script>
<script>
/* ===================== 33. 視窗四至（R42） ===================== */
(function(){
  function ready(){ return typeof map !== 'undefined' && map && typeof map.getBounds === 'function'; }
  function fmt(v){ return (Math.round(v * 1e6) / 1e6).toFixed(6); }
  function fill(){
    const b = map.getBounds();
    const n = b.getNorth(), s = b.getSouth(), w = b.getWest(), e = b.getEast();
    $('extn').textContent = fmt(n); $('exts').textContent = fmt(s);
    $('extw').textContent = fmt(w); $('exte').textContent = fmt(e);
    /* 四角：旋轉後螢幕角點的地理坐標（leaflet-rotate 已修正 containerPointToLatLng） */
    const c = map.getContainer(), W = c.clientWidth, H = c.clientHeight;
    const nw = map.containerPointToLatLng([0, 0]), ne = map.containerPointToLatLng([W, 0]);
    const sw = map.containerPointToLatLng([0, H]), se = map.containerPointToLatLng([W, H]);
    $('extnw').textContent = fmt(nw.lat) + ',' + fmt(nw.lng);
    $('extne').textContent = fmt(ne.lat) + ',' + fmt(ne.lng);
    $('extsw').textContent = fmt(sw.lat) + ',' + fmt(sw.lng);
    $('extse').textContent = fmt(se.lat) + ',' + fmt(se.lng);
    window.__kmlensExtCsv = [n, s, w, e].map(fmt).join(',');
    window.__kmlensExtCsvC = [nw, ne, sw, se].map(p => fmt(p.lat) + ',' + fmt(p.lng)).join(',');
    return window.__kmlensExtCsv;
  }
  function copyText(s, okMsg){
    const done = () => { const t = $('exttip'); t.textContent = okMsg; t.hidden = false; };
    const fallback = () => {
      const ta = document.createElement('textarea');
      ta.value = s; ta.style.position = 'fixed'; ta.style.opacity = '0';
      document.body.appendChild(ta); ta.select();
      try { document.execCommand('copy'); } catch(err){}
      document.body.removeChild(ta);
    };
    if (navigator.clipboard && navigator.clipboard.writeText){
      navigator.clipboard.writeText(s).then(done).catch(() => { fallback(); done(); });
    } else { fallback(); done(); }
  }
  function openExt(){
    if (!ready()) return;
    fill();
    $('exttip').hidden = true;
    $('extmask').hidden = false;
  }
  function closeExt(){ $('extmask').hidden = true; }
  $('extbtn').addEventListener('click', e => { e.stopPropagation(); openExt(); });
  $('extx').addEventListener('click', closeExt);
  $('extmask').addEventListener('mousedown', e => { if (e.target === $('extmask')) closeExt(); });
  $('extcopyn').addEventListener('click', () => {
    if (!ready()) return;
    copyText(fill(), '已複製 N,S,W,E：');
  });
  $('extcopyc').addEventListener('click', () => {
    if (!ready()) return;
    fill();
    copyText(window.__kmlensExtCsvC, '已複製四角 NW,NE,SW,SE：');
  });
  /* 單值點擊複製（data 源為 textContent，避免額外狀態） */
  ['extn','exts','extw','exte','extnw','extne','extsw','extse'].forEach(id => {
    const el = document.getElementById(id);
    if (el) el.addEventListener('click', () => {
      if (el.textContent && el.textContent !== '—') copyText(el.textContent, '已複製：');
    });
  });
  document.addEventListener('keydown', e => { if (e.key === 'Escape' && !$('extmask').hidden) closeExt(); });
  window.__kmlensExtFill = fill;   /* 探针入口 */
})();
</script>
</body>""", '3m-4')

# ===== R43：拖放打开（GTK DropTarget 宿主侧）+ 解析器全局污染修复（3n）=====
# 3n 根因：parseKml/parseGeoJSON 裸赋值全局 feats（无局部声明），newNode 推全局 nodes——
# 宿主链（CLI/最近文件/拖放）mount 完成后，init 的 fetchDefault parseData 后到（await
# leaflet 脚本期间宿主喂入先行），裸赋值把全局 feats 换成未构建数组、nodes 追加幽灵节点：
# 要素列表/时间轴/搜索指向幽灵数据、树多出空文件夹（概率性，取决于脚本加载与宿主喂入次序）。
# R28 只跳过了第二次 mount，未防住解析器的全局副作用。拖放属宿主链，必须先修此竞态。
rep("""  feats = [];
  const rt = newNode(rootName, null);""", """  var feats = [];   /* 3n：局部化——解析器不得改写全局 feats */
  const rt = newNode(rootName, null);""", '3n-1')

rep("""  feats = [];
  const rt = newNode(j.name || fname || 'GeoJSON', null);""", """  var feats = [];   /* 3n：局部化——解析器不得改写全局 feats */
  const rt = newNode(j.name || fname || 'GeoJSON', null);""", '3n-2')

rep("""  if (parent) parent.children.push(n);
  nodes.push(n);
  return n;""", """  if (parent) parent.children.push(n);
  /* 3n：不再推全局 nodes——mount 的 collect 从 root 重建；解析器经 collectTreeNodes 返回 */
  return n;""", '3n-3')

rep("""/* ---------- 5.2 KML 解析 ---------- */""", """/* 3n：解析器返回節點列表的即時收集（替代全局 nodes 依賴） */
function collectTreeNodes(rt){
  const out = [rt];
  (function w(n){ n.children.forEach(c => { out.push(c); w(c); }); })(rt);
  return out;
}

/* ---------- 5.2 KML 解析 ---------- */""", '3n-4')

rep("""  return {
    name: fname || rootName,
    root: rt, feats, nodes,
    hasTime: timeCount > 0,
    skipped
  };""", """  return {
    name: fname || rootName,
    root: rt, feats, nodes: collectTreeNodes(rt),
    hasTime: timeCount > 0,
    skipped
  };""", '3n-5')

rep("""  return {
    name: fname || rt.name,
    root: rt, feats, nodes,
    hasTime: timeCount > 0,
    skipped: j.features.length - feats.length
  };""", """  return {
    name: fname || rt.name,
    root: rt, feats, nodes: collectTreeNodes(rt),
    hasTime: timeCount > 0,
    skipped: j.features.length - feats.length
  };""", '3n-6')

# ===== R44：QGIS 工程多文檔合併掛載（3o）=====
# 錨點為全補丁後的最終文本（R32 docKey 行已插入），故必須位於 3h/3n 之後。
# mount 改薄殼走 mountDocs（單文檔路徑與舊掛載逐語句等價，零行為變化）；
# mountDocs 支持多文檔合併：各文檔根掛到虛擬根下（工程名），一次建樹/時間軸/fitAll。
# QGIS 圖層樹 checked=false 的層 → 子文檔根 checked=false →
# buildCheckedFolders/applyTime 的 f.folder.checked 語義天然跳過建層（R30 語義）。
rep("""function mount(parsed){
  clearAll();

  root = parsed.root;
  feats = parsed.feats;
  hasTime = parsed.hasTime;

  nodes.length = 0;
  (function collect(n){ nodes.push(n); n.children.forEach(collect); })(root);

  byKey = new Map(); keyOf = new Map();
  feats.forEach(f => { byKey.set(f.key, f); keyOf.set(f.fg, f.key); });

  map.addLayer(root.group);

  setName(parsed.name);
  window.__kmlensDocKey = parsed.name || '—';
  $('dsname').title = parsed.name;""", """function mount(parsed){
  /* 3o：薄殼——單文檔走 mountDocs（與舊掛載等價，零行為變化） */
  mountDocs([{root: parsed.root, feats: parsed.feats, hasTime: parsed.hasTime, checked: true}], parsed.name);
}
/* 3o（R44）：多文檔合併掛載——QGIS 工程逐層 parse 後各文檔根掛到虛擬根下，一次建樹。
   checked=false 文檔（QGIS 圖層樹隱藏層）經 f.folder.checked 語義天然跳過建層 */
function mountDocs(docs, docName){
  clearAll();

  const multi = docs.length > 1;
  let rt;
  if (multi){
    rt = newNode(docName || '工程', null);
  } else {
    rt = docs[0].root;
  }
  docs.forEach(d => {
    d.root.checked = d.checked !== false;
    if (multi){ d.root.parent = rt; rt.children.push(d.root); rt.group.addLayer(d.root.group); }
  });

  root = rt;
  feats = [];   /* 3o：多文檔 feats 合併 */
  docs.forEach(d => feats.push(...d.feats));
  hasTime = docs.some(d => d.hasTime);

  nodes.length = 0;
  (function collect(n){ nodes.push(n); n.children.forEach(collect); })(root);

  byKey = new Map(); keyOf = new Map();
  feats.forEach(f => { byKey.set(f.key, f); keyOf.set(f.fg, f.key); });

  map.addLayer(root.group);

  setName(docName);
  window.__kmlensDocKey = docName || '—';
  $('dsname').title = docName;""", '3o-1')

# 3o-2：__onKmlensMulti 宿主入口（QGIS 工程整體注入：docs=[{name,text,checked}], projName）
rep("""window.__onKmlensCancel = function(){ STATUS('已取消選擇'); };""", """window.__onKmlensMulti = function(docs, projName){
  /* 3o（R44）：QGIS 工程 → 多文檔合併掛載（宿主單次 evaluateJavascript 注入，
     保證側車 notes 注入先於掛載的時序，與 __onKmlensFile 同款約定） */
  window.__kmlensHostFed = true;
  try {
    if (!Array.isArray(docs) || !docs.length){ ERR('工程無可用圖層'); return; }
    const ds = [];
    docs.forEach(d => {
      if (/\\.zip$/i.test(d.name || '')){ ERR('工程內 zip 圖層暫不支援：' + (d.name || '')); return; }
      const p = parseData(d.text, d.name);
      p.checked = d.checked !== false;
      ds.push({root: p.root, feats: p.feats, hasTime: p.hasTime, checked: d.checked !== false});
    });
    if (!ds.length){ ERR('工程圖層全部不可用'); return; }
    mountDocs(ds, projName || (ds.length === 1 ? ds[0].root.name : '工程'));
    toggleSide(true);
  } catch(e){
    ERR('無法載入工程：' + e.message);
  }
};
window.__onKmlensCancel = function(){ STATUS('已取消選擇'); };""", '3o-2')

# ===== R46：按類型過濾顯示（3p）=====
# geomFilter 狀態（面/線/點三按鈕，勾選樹語義不變）+ applyTime 條件注入。
# kind ∈ polygon/line/point/none（placemarkKind），'none' 無幾何本就不建層，恆放行；
# 過濾走 applyTime 單點權威（f.shown），勾選補建（R30）與反選補建天然繼承；
# 不持久化（docKey 漂移風險），fitAll/統計跟隨 shown 天然縮小範圍。
# 3p-1) treebar 加三個類型開關（全折/全展旁）
rep("""          <button id="tunfold" title="展開全部圖層（僅樹列表顯示，不影響地圖顯隱）">全展</button>
        </div>""",
"""          <button id="tunfold" title="展開全部圖層（僅樹列表顯示，不影響地圖顯隱）">全展</button>
          <button id="gfpoly" class="gft" title="顯示/隱藏全部面（多邊形）要素（僅顯示過濾，不改勾選）">面</button>
          <button id="gfline" class="gft" title="顯示/隱藏全部線要素（僅顯示過濾，不改勾選）">線</button>
          <button id="gfpt" class="gft" title="顯示/隱藏全部點要素（僅顯示過濾，不改勾選）">點</button>
        </div>""", '3p-1')

# 3p-2) .gft 樣式：off 態半透明+虛線框
rep("""  .treebar button:hover{color:#e6edf7;border-color:#3d7ef0}
""",
"""  .treebar button:hover{color:#e6edf7;border-color:#3d7ef0}
  .treebar .gft{min-width:26px;text-align:center}
  .treebar .gft.off{opacity:.35;border-style:dashed;text-decoration:line-through}
""", '3p-2')

# 3p-3) applyTime 條件注入——時間窗 && 類型過濾（'none' 不在表內恆放行）
rep("""    const on = !hasTime || f.tb == null
      || (f.tb <= y && y <= (f.te == null ? f.tb : f.te));""",
"""    const on = (!hasTime || f.tb == null
      || (f.tb <= y && y <= (f.te == null ? f.tb : f.te)))
      && (typeof geomFilter === 'undefined' || geomFilter[f.kind] !== false);   /* 3p：類型過濾 */""", '3p-3')

# 3p-4) 31 節：geomFilter 狀態 + 按鈕綁定（緊跟 29 節 tunfold 之後、R29 30 節之前，
#        與 applyTime 同一 script 塊；init 為異步鏈，掛載必晚於本節執行）
rep("""  saveFolds();
};
/* ===================== 30. 標註（R29） ===================== */""",
"""  saveFolds();
};

/* ===================== 31. 類型過濾（R46） ===================== */
var geomFilter = { polygon: true, line: true, point: true };
function bindGeomFilter(id, kind){
  const b = document.getElementById(id);
  if (!b) return;
  b.onclick = () => {
    geomFilter[kind] = !geomFilter[kind];
    b.classList.toggle('off', !geomFilter[kind]);
    applyTime(year);   /* 單點權威重估 shown；重開過濾時未建層要素由 R30 補建路徑重建 */
  };
}
bindGeomFilter('gfpoly', 'polygon');
bindGeomFilter('gfline', 'line');
bindGeomFilter('gfpt', 'point');

/* ===================== 30. 標註（R29） ===================== */""", '3p-4')

# ===== R47：測量（測距）功能（3q）——復刻 Google Earth 測量對話框 =====
# 用戶拍板：①橢球=GeographicLib JS（Karney 2013，WGS84 測地線）；②單位全量 12 種 + 明朝計量
# 4 種（尺0.32m/丈3.2m/步1.6m/里576m=360步）；③點表「年」列改「段長+累計」雙列（總計=Σ段長）；④按鈕裁剪
# （去 Help/配置，✕ 代 Close，新增=清空重測，複製=CSV）。
# **彈窗為可拖動非模態浮窗（用戶追加要求）**——無遮罩、position:absolute 浮於地圖之上
# （z-index 8600 < mask 8800），拖動標題欄移動，測量期間地圖平移/縮放/取點照常。
# 3q-0) GeographicLib 資產加載（緊跟 shpjs 之後）
rep("""  await loadScriptSeq(['./shp/shp.min.js'])
    .catch(()=> console.warn('shpjs 未載入，zip 形態 shapefile 停用'));
""", """  await loadScriptSeq(['./shp/shp.min.js'])
    .catch(()=> console.warn('shpjs 未載入，zip 形態 shapefile 停用'));
  await loadScriptSeq(['./geographiclib/geographiclib.min.js'])
    .catch(()=> console.warn('GeographicLib 未載入，測量橢球模式退回球面近似'));
""", '3q-0')

# 3q-1) shotbox 列首加 📏（⛶ 上方）
rep("""  <div id="shotbox"><button id="extbtn" title="視窗四至：獲取當前視窗上下左右經緯度（N,S,W,E 可複製）">⛶</button>""",
"""  <div id="shotbox"><button id="measurebtn" title="測量：地圖取點測距離（可拖動浮窗，Esc 退出）">📏</button><button id="drawbtn" title="繪製：地圖新建點／線／面要素（存側車，桌面專用）">✏️</button><button id="extbtn" title="視窗四至：獲取當前視窗上下左右經緯度（N,S,W,E 可複製）">⛶</button>""", '3q-1')

# 3r-0) drawbar：繪製模式選擇條（非模態，頂部中央，z-index 8600 同測量浮窗紀律）
rep("""  .spop .spbtn:hover{border-color:#3d7ef0;color:#fff}
  .leaflet-popup-content .spop{margin:6px 2px}""",
"""  .spop .spbtn:hover{border-color:#3d7ef0;color:#fff}
  .leaflet-popup-content .spop{margin:6px 2px}
  /* R50：彈窗標題按鈕（複製座標/編輯）+ 繪製選擇條 */
  .kc,.ke{flex:none;width:22px;height:22px;border-radius:6px;border:1px solid #30363d;background:#21262d;color:#8b949e;cursor:pointer;font-size:12px;line-height:1;display:flex;align-items:center;justify-content:center;padding:0}
  .kc:hover,.ke:hover{border-color:#3d7ef0;color:#fff}
  .kdr{border-color:#8b3a3a;color:#f28b82}
  .kdr:hover{border-color:#f28b82;color:#f28b82}
  #drawbar{position:absolute;top:8px;left:50%;transform:translateX(-50%);z-index:8600;background:#161b22;border:1px solid #30363d;border-radius:10px;padding:8px 12px;display:none;gap:8px;align-items:center;box-shadow:0 8px 28px rgba(0,0,0,.5);font-size:12.5px;color:#8b949e}
  #drawbar.on{display:flex}
  #drawbar button{background:#21262d;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:6px 14px;cursor:pointer;font-size:12.5px}
  #drawbar button:hover{border-color:#3d7ef0;color:#fff}""", '3r-0')

# 3r-1) popupHtml：.khd 加 📍 複製座標 + ✎ 編輯按鈕（行為在 35 節 popupopen 接線）
rep("""  return `<div class="kpop"><div class="khd"><span class="kttl">${esc(name)}</span><button class="kz" title="放大／縮小詳情框" aria-label="放大或縮小詳情框">⤢</button></div>
    ${body ? (looksHtml ? body : `<div>${esc(body)}</div>`) : ''}</div>`;""",
"""  return `<div class="kpop"><div class="khd"><span class="kttl">${esc(name)}</span><button class="kc" title="複製座標（線／面取最近頂點）">📍</button><button class="ke" title="編輯名稱／描述（存側車，桌面專用）">✎</button><button class="kz" title="放大／縮小詳情框" aria-label="放大或縮小詳情框">⤢</button></div>
    ${body ? (looksHtml ? body : `<div>${esc(body)}</div>`) : ''}</div>`;""", '3r-1')

# 3r-2) noteMarker：彈窗 HTML 抽出 notePopupHtml（加 📍）+ marker 可拖動（E1a：拖動改位即保存側車）
rep("""function noteMarker(n){
  /* R29：DivIcon 內聯 SVG 釘子（無 PNG 資產依賴；自定義 className 避開 leaflet-div-icon 白底默認樣式）；
     R33：noteId 存 marker options 供刪除時定位 */
  return L.marker([n.lat, n.lng], { title: n.title || '標註', noteId: n.id || '', icon: L.divIcon({
      className: 'note-pin',
      html: '<svg width="22" height="30" viewBox="0 0 22 30" xmlns="http://www.w3.org/2000/svg">' +
        '<path d="M11 0C4.9 0 0 4.9 0 11c0 7.2 8.6 15.4 10.2 19.2a1 1 0 0 0 1.7 0C13.4 26.4 22 18.2 22 11 22 4.9 17.1 0 11 0z" fill="#f0b445" stroke="#1b1206" stroke-width="1.2"/>' +
        '<circle cx="11" cy="11" r="4.5" fill="#1b1206"/></svg>',
      iconSize: [22, 30], iconAnchor: [11, 30], popupAnchor: [0, -30]
  }) }).bindPopup(
    '<div class="kpop"><div class="khd"><span class="kttl">' + esc(n.title || '標註') +
    '</span><button class="kdel" data-knid="' + esc(n.id || '') + '" title="刪除此標註">🗑</button>' +
    '<button class="kz" title="放大／縮小詳情框">⤢</button></div>' +
    '<div class="notecoord">' + esc(fmtDMS(n.lat, 'N', 'S') + ' ' + fmtDMS(n.lng, 'E', 'W')) + '</div>' +
    (n.desc ? '<div>' + esc(n.desc) + '</div>' : '') + '</div>');
}""",
"""function notePopupHtml(n){
  /* R50：標註彈窗抽出共用（拖動後 setPopupContent 復用）+ 📍 複製座標 */
  return '<div class="kpop"><div class="khd"><span class="kttl">' + esc(n.title || '標註') +
    '</span><button class="kdel" data-knid="' + esc(n.id || '') + '" title="刪除此標註">🗑</button>' +
    '<button class="kc" title="複製座標">📍</button>' +
    '<button class="kz" title="放大／縮小詳情框">⤢</button></div>' +
    '<div class="notecoord">' + esc(fmtDMS(n.lat, 'N', 'S') + ' ' + fmtDMS(n.lng, 'E', 'W')) + '</div>' +
    (n.desc ? '<div>' + esc(n.desc) + '</div>' : '') + '</div>';
}
function noteMarker(n){
  /* R29：DivIcon 內聯 SVG 釘子（無 PNG 資產依賴；自定義 className 避開 leaflet-div-icon 白底默認樣式）；
     R33：noteId 存 marker options 供刪除時定位；R50/E1a：draggable 拖動改位 */
  return L.marker([n.lat, n.lng], { title: n.title || '標註', noteId: n.id || '', draggable: true, icon: L.divIcon({
      className: 'note-pin',
      html: '<svg width="22" height="30" viewBox="0 0 22 30" xmlns="http://www.w3.org/2000/svg">' +
        '<path d="M11 0C4.9 0 0 4.9 0 11c0 7.2 8.6 15.4 10.2 19.2a1 1 0 0 0 1.7 0C13.4 26.4 22 18.2 22 11 22 4.9 17.1 0 11 0z" fill="#f0b445" stroke="#1b1206" stroke-width="1.2"/>' +
        '<circle cx="11" cy="11" r="4.5" fill="#1b1206"/></svg>',
      iconSize: [22, 30], iconAnchor: [11, 30], popupAnchor: [0, -30]
  }) }).bindPopup(notePopupHtml(n)).on('dragend', function(){
    /* E1a：拖動改位——更新 notesCur 權威列表 + localStorage + 側車橋 */
    const ll = this.getLatLng(), id = this.options.noteId;
    if (!notesCur) notesCur = noteListOf(window.__kmlensDocKey || '');
    const n2 = notesCur.find(x => x.id === id);
    if (!n2) return;
    n2.lat = ll.lat; n2.lng = ll.lng;
    noteSaveList(window.__kmlensDocKey || 'notes', notesCur);
    try { this.setPopupContent(notePopupHtml(n2)); } catch(err){}
    window.__kmlensNotesSaved = true;
    if (window.KmlensHost && typeof window.KmlensHost.saveNotes === 'function') {
      try { window.KmlensHost.saveNotes(JSON.stringify({ version: 1, doc: window.__kmlensDocKey || 'notes', notes: notesCur })); } catch(err){}
    }
    STATUS('標註已移動：' + fmtCoordQ(ll.lat, ll.lng));
  });
}""", '3r-2')

# 3r-3) noteDlg 模式擴展（edit/drawn 復用標註對話框）+ closeNoteDlg 重置
rep("let noteDlgPt = null;",
    "let noteDlgPt = null;\nlet noteDlgMode = null;   /* R50/E1：null=新增標註，'edit'=編輯 Placemark 屬性，'drawn'=繪製要素命名 */\nlet editKey = null;", '3r-3')
rep("function closeNoteDlg(){ $('notemask').hidden = true; noteDlgPt = null; }",
    "function closeNoteDlg(){ $('notemask').hidden = true; noteDlgPt = null; noteDlgMode = null; editKey = null; }\nfunction openEditDlg(key, name, desc, coordStr, mode){\n  /* R50/E1：復用標註對話框——編輯 Placemark 名稱/描述 / 繪製要素命名 */\n  noteDlgMode = mode || 'edit';\n  editKey = key;\n  $('notettl').textContent = noteDlgMode === 'drawn' ? '繪製要素' : '編輯要素';\n  $('notecoord').textContent = coordStr || '—';\n  $('notetitle').value = name || '';\n  $('notedesc').value = desc || '';\n  $('noteerr').hidden = true;\n  $('notemask').hidden = false;\n  setTimeout(() => { try { $('notetitle').focus(); } catch(err){} }, 60);\n}", '3r-3')

# 3r-4) notesave 分流（edit/drawn 模式走 applyEditSave）
rep("""$('notesave').onclick = e => {
  e.stopPropagation();
  if (!noteDlgPt) { closeNoteDlg(); return; }""",
"""$('notesave').onclick = e => {
  e.stopPropagation();
  if (noteDlgMode === 'edit' || noteDlgMode === 'drawn'){ applyEditSave(); return; }
  if (!noteDlgPt) { closeNoteDlg(); return; }""", '3r-4')

# 3r-5) mount 恢復鏈：applyEdits + applyDrawn（先於 buildFeatureList——屬性覆寫在 build 時生效）
rep("""  applyFolds();
  applyNotes();
  buildFeatureList();""",
"""  applyFolds();
  applyNotes();
  applyEdits();
  applyDrawn();
  buildFeatureList();""", '3r-5')

# 3r-6) buildFeature 彈窗綁定套用屬性覆寫
rep("  fg.bindPopup(popupHtml(f.name, f.descHtml || ''), {maxWidth:360, autoPan:true});",
"""  /* R50/E1：側車屬性覆寫（editsCur 內容鍵，applyEdits 已在 mount 鏈先於此執行） */
  let _nm = f.name, _ds = f.descHtml || '';
  try { const ed = (editsCur || {})[featKeyOf(f)]; if (ed){ if (ed.name) _nm = ed.name; if (ed.desc != null) _ds = ed.desc; } } catch(err){}
  fg.bindPopup(popupHtml(_nm, _ds), {maxWidth:360, autoPan:true});
  /* R50：Leaflet 1.9 FeatureGroup.openPopup 會把 _source 重指為事件 target（子 layer）——
     反向引用供 popupopen 精確定位要素（.kc 複製座標/.ke 編輯） */
  fg.eachLayer(l => { l.__kmlensFeat = f; });""", '3r-6')

# 3q-2) CSS——非模態浮窗（position:absolute，無 mask），拖動標題欄
rep("""  #exttip{margin-top:8px;font-size:12px;color:#3fb950}""",
"""  #exttip{margin-top:8px;font-size:12px;color:#3fb950}
  /* R47 測量浮窗：非模態——無遮罩，地圖操作不被阻擋 */
  #mmeasdlg{position:absolute;top:64px;right:12px;width:min(88vw,400px);max-height:min(72vh,540px);
            overflow:auto;background:rgba(22,27,34,.96);border:1px solid #30363d;border-radius:10px;
            padding:12px;box-shadow:0 14px 40px rgba(0,0,0,.5);color:#c9d1d9;z-index:8600;display:none}
  #mmeasdlg.on{display:block}
  #mmeasdlg .mhd{display:flex;align-items:center;justify-content:space-between;font-size:14px;
                 color:#e6edf3;margin-bottom:8px;cursor:move;user-select:none;-webkit-user-select:none}
  #mmeasdlg #mx{width:24px;height:24px;border-radius:6px;border:1px solid #30363d;background:#21262d;
                color:#8b949e;cursor:pointer;font-size:12px;display:flex;align-items:center;justify-content:center;padding:0}
  #mmeasdlg #mx:hover{border-color:#3d7ef0;color:#fff}
  #mtabw{max-height:180px;overflow:auto;border:1px solid #30363d;border-radius:7px;margin-bottom:8px}
  #mtab{width:100%;border-collapse:collapse;font-size:12.5px}
  #mtab th{position:sticky;top:0;background:#21262d;color:#8b949e;text-align:left;padding:5px 9px;font-weight:600}
  #mtab td{padding:4px 9px;border-top:1px solid #21262d;color:#c9d1d9;white-space:nowrap}
  #mmeasdlg .mrow{display:flex;align-items:center;gap:8px;margin-bottom:8px;font-size:12.5px}
  #mmeasdlg .ml{flex:0 0 40px;color:#8b949e}
  #mtotal{font-size:15px;color:#3fb950}
  #mtotalu{color:#8b949e}
  #munit{flex:1;min-width:0;-webkit-appearance:none;appearance:none;
        background:#0d1117 url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='10' height='6'%3E%3Cpath d='M1 1l4 4 4-4' stroke='%238b949e' stroke-width='1.5' fill='none'/%3E%3C/svg%3E") no-repeat right 9px center;
        border:1px solid #30363d;border-radius:7px;color:#e6edf3;padding:6px 26px 6px 9px;font-size:12.5px;outline:none;cursor:pointer}
  #munit:focus{border-color:#3d7ef0}
  #mmeasdlg .mrd{display:flex;align-items:center;gap:4px;cursor:pointer}
  #minfo{font-size:11.5px;color:#8b949e;background:#0d1117;border:1px solid #30363d;border-radius:7px;padding:8px 10px;margin-bottom:8px;line-height:1.7}
  #mmeasdlg .mbtns{display:flex;justify-content:flex-end;gap:8px}
  #mmeasdlg .mbtns button{background:#21262d;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:6px 14px;cursor:pointer;font-size:12.5px}
  #mmeasdlg .mbtns button:hover{border-color:#3d7ef0;color:#fff}
  #mtip{margin-top:8px;font-size:12px;color:#3fb950}
  .mseglb{background:rgba(13,17,23,.85);border:1px solid #3fb950;border-radius:6px;color:#3fb950;
          font-size:11px;padding:1px 5px;white-space:nowrap;transform:translate(-50%,-50%)}""", '3q-2')

# 3q-3) 浮窗 HTML（緊跟 extmask 之後，body 直屬——不在 #map 內，地圖事件不受攔截）
rep("""  <div id="exttip" hidden></div>
</div></div>""",
"""  <div id="exttip" hidden></div>
</div></div>
<div id="mmeasdlg">
  <div class="mhd" id="mhd">測量<button id="mx" title="關閉並退出測量（Esc）" aria-label="關閉測量">✕</button></div>
  <div id="mtabw"><table id="mtab"><thead><tr><th>點</th><th>段長</th><th>累計</th></tr></thead><tbody id="mtabb"></tbody></table></div>
  <div class="mrow"><label class="ml">總計</label><b id="mtotal">0</b><b id="mtotalu">公里</b></div>
  <div class="mrow"><label class="ml">單位</label><select id="munit">
    <optgroup label="通用">
      <option>公里</option><option>公尺</option><option>英里</option><option>英尺</option>
      <option>碼</option><option>海浬</option><option>公分</option><option>毫米</option>
      <option>英寸</option><option>度</option><option>鍵（國際）</option><option>地圖單位</option>
    </optgroup>
    <optgroup label="明朝計量">
      <option>尺（明）</option><option>丈（明）</option><option>步（明）</option><option>里（明）</option>
    </optgroup>
  </select></div>
  <div class="mrow"><label class="ml">計算</label>
    <label class="mrd"><input type="radio" name="mmod" value="ellip" checked>橢球面</label>
    <label class="mrd"><input type="radio" name="mmod" value="cart">笛卡儿</label></div>
  <div id="minfo">計算基于：<br>* 橢球面：WGS 84 橢球測地線（GeographicLib · Karney 2013），座標 WGS 84（EPSG:7030）。<br>* 笛卡儿：經緯度平面（等距圓柱近似）歐氏距離。<br>* 距離以公尺計算，值從公尺轉換為 <span id="minfoU">公里</span>。</div>
  <div class="mbtns"><button id="mnew" type="button">新增</button><button id="mcopy" type="button">複製</button></div>
  <div id="mtip" hidden></div>
</div>""", '3q-3')

# 3q-4) 34 節：測量邏輯（追加在 ext 節之後、最後 script 塊尾）
rep("""  window.__kmlensExtFill = fill;   /* 探针入口 */
})();
</script>
</body>""",
"""  window.__kmlensExtFill = fill;   /* 探针入口 */
})();

/* ===================== 34. 測量（R47） ===================== */
(function(){
  /* 單位表：meters per unit（顯示值 = 公尺數 ÷ 係數）。明朝計量：1尺≈0.32m、1丈≈3.2m、
     1步≈1.6m、1里≈360步≈576m（用戶指定）。鍵（國際）= 國際鏈 chain = 66 ft = 20.1168 m；
     度/地圖單位取 111325 m/度（與 turf degrees 係數一致） */
  const MU = { '公里':1000, '公尺':1, '英里':1609.344, '英尺':0.3048, '碼':0.9144, '海浬':1852,
               '公分':0.01, '毫米':0.001, '英寸':0.0254, '度':111325, '鍵（國際）':20.1168, '地圖單位':111325,
               '尺（明）':0.32, '丈（明）':3.2, '步（明）':1.6, '里（明）':576 };
  let mOn = false, mPts = [], mLayer = null, drag = null;
  const dlg = $('mmeasdlg');
  if (!dlg) return;
  /* R47 坑：GeographicLib 與 map 均為 init() 異步鏈產物，parse 時不可捕獲/引用——
     geod 惰性解析；map 相關注冊全部延遲到 boot()（輪詢 map 就緒） */
  function geod(){ return (typeof GeographicLib !== 'undefined' && GeographicLib.Geodesic) ? GeographicLib.Geodesic.WGS84 : null; }

  function curUnit(){ return $('munit').value || '公里'; }
  function fmtDist(m){
    const u = curUnit(), v = m / MU[u];
    const dec = (u === '度' || u === '地圖單位') ? 6 : (v < 1 ? 4 : (v < 100 ? 3 : 2));
    return v.toFixed(dec);
  }
  function segM(a, b){
    if (document.querySelector('input[name="mmod"]:checked').value === 'ellip'){
      const g = geod();
      if (g) return g.Inverse(a.lat, a.lng, b.lat, b.lng).s12;
      /* 兜底球面近似——turf.distance 默認單位是公里，必須顯式 meters */
      if (typeof turf !== 'undefined' && turf.distance) return turf.distance([a.lng,a.lat],[b.lng,b.lat], {units:'meters'});
    }
    const k = Math.cos((a.lat + b.lat) / 2 * Math.PI / 180);
    return Math.hypot((b.lat - a.lat) * 111325, (b.lng - a.lng) * 111325 * k);
  }
  function cumAt(i){ let acc = 0; for (let j = 1; j <= i; j++) acc += segM(mPts[j-1], mPts[j]); return acc; }

  function render(){
    if (mLayer){ map.removeLayer(mLayer); }
    mLayer = L.layerGroup().addTo(map);
    if (mPts.length > 1)
      L.polyline(mPts, {color:'#3fb950', weight:3, dashArray:'6 6'}).addTo(mLayer);
    mPts.forEach((p, i) => {
      L.circleMarker(p, {radius:4, color:'#3fb950', fillColor:'#3fb950', fillOpacity:1, weight:2}).addTo(mLayer);
      if (i > 0){
        const a = mPts[i-1], mid = L.latLng((a.lat+p.lat)/2, (a.lng+p.lng)/2);
        L.marker(mid, {icon: L.divIcon({className:'mseglb', html: fmtDist(segM(a,p)), iconSize:null}), interactive:false}).addTo(mLayer);
      }
    });
    refreshDlg();
  }
  function refreshDlg(){
    const tb = $('mtabb'); tb.innerHTML = '';
    mPts.forEach((p, i) => {
      const tr = document.createElement('tr');
      /* 段長 = 該段自身距離；累計 = 起點至該點累加。總計 = Σ段長（= 末行累計，數學恆等） */
      tr.innerHTML = '<td>點' + (i+1) + '</td><td>' + (i ? fmtDist(segM(mPts[i-1], p)) : '—') + '</td><td>' + (i ? fmtDist(cumAt(i)) : '—') + '</td>';
      tb.appendChild(tr);
    });
    const n = mPts.length;
    $('mtotal').textContent = n > 1 ? fmtDist(cumAt(n-1)) : '0';
    $('mtotalu').textContent = curUnit();
    $('minfoU').textContent = curUnit();
  }
  function onMapClick(e){
    mPts.push(e.latlng);
    render();
    STATUS('測量：' + mPts.length + ' 點　總計 ' + (mPts.length > 1 ? fmtDist(cumAt(mPts.length-1)) + ' ' + curUnit() : '—'));
  }
  function start(){
    mOn = true; mPts = [];
    map.doubleClickZoom.disable();
    map.on('click', onMapClick);
    $('mtip').hidden = true;
    dlg.classList.add('on');
    render();
    STATUS('測量模式：地圖單擊取點，雙擊結束路徑；浮窗可拖動，Esc 退出');
  }
  function stop(){
    mOn = false;
    map.doubleClickZoom.enable();
    map.off('click', onMapClick);
    if (mLayer){ map.removeLayer(mLayer); mLayer = null; }
    mPts = [];
    dlg.classList.remove('on');
  }
  function boot(){
    if (typeof map === 'undefined' || !map){ setTimeout(boot, 60); return; }
    $('measurebtn').addEventListener('click', e => {
      e.stopPropagation();
      if (mOn) stop(); else start();
    });
    $('mx').addEventListener('click', stop);
    document.addEventListener('keydown', e => { if (e.key === 'Escape' && dlg.classList.contains('on')) stop(); });
    $('munit').addEventListener('change', () => { render(); });
    document.querySelectorAll('input[name="mmod"]').forEach(r => r.addEventListener('change', () => { render(); }));
    $('mnew').addEventListener('click', () => { mPts = []; render(); STATUS('測量：已清空，重新取點'); });
    $('mcopy').addEventListener('click', () => {
    const u = curUnit(); const lines = ['點,緯度,經度,段長(' + u + '),累計(' + u + ')'];
    mPts.forEach((p, i) => {
      lines.push((i+1) + ',' + p.lat.toFixed(6) + ',' + p.lng.toFixed(6) + ',' + (i ? fmtDist(segM(mPts[i-1], p)) : '0') + ',' + (i ? fmtDist(cumAt(i)) : '0'));
    });
      const n = mPts.length;
      lines.push('總計,,,' + (n > 1 ? fmtDist(cumAt(n-1)) : '0'));
      const s = lines.join('\\n');
      window.__kmlensMeasCsv = s;
      const done = () => { const t = $('mtip'); t.textContent = '已複製 ' + n + ' 點測量數據'; t.hidden = false; };
      const fallback = () => {
        const ta = document.createElement('textarea');
        ta.value = s; ta.style.position = 'fixed'; ta.style.opacity = '0';
        document.body.appendChild(ta); ta.select();
        try { document.execCommand('copy'); } catch(err){}
        document.body.removeChild(ta);
      };
      if (navigator.clipboard && navigator.clipboard.writeText)
        navigator.clipboard.writeText(s).then(done).catch(() => { fallback(); done(); });
      else { fallback(); done(); }
    });
    /* 雙擊結束路徑：dblclick 前的第二下 click 會推入重複點，剔除之 */
    map.on('dblclick', () => {
      if (!mOn) return;
      const n = mPts.length;
      if (n >= 2){
        const a = mPts[n-1], b = mPts[n-2];
        if (Math.abs(a.lat-b.lat) < 1e-9 && Math.abs(a.lng-b.lng) < 1e-9) mPts.pop();
      }
      render();
      STATUS('測量：路徑結束，可繼續取點或 Esc 退出');
    });
    /* 標題欄拖動（pointer 事件，桌麵/觸屏通用）；絕對定位錨定 body，不攔地圖事件 */
    $('mhd').addEventListener('mousedown', e => {
      if (e.target.closest('button')) return;
      const r = dlg.getBoundingClientRect();
      drag = { sx: e.clientX, sy: e.clientY, ox: r.left, oy: r.top };
      dlg.style.right = 'auto'; dlg.style.left = r.left + 'px'; dlg.style.top = r.top + 'px';
      e.preventDefault();
    });
    document.addEventListener('pointermove', e => {
      if (!drag) return;
      const r = dlg.getBoundingClientRect();
      const nx = Math.min(Math.max(0, drag.ox + e.clientX - drag.sx), Math.max(0, innerWidth - r.width));
      const ny = Math.min(Math.max(0, drag.oy + e.clientY - drag.sy), Math.max(0, innerHeight - 40));
      dlg.style.left = nx + 'px'; dlg.style.top = ny + 'px';
    });
    document.addEventListener('pointerup', () => { drag = null; });
  }
  boot();
  /* 探针入口：點數讀取（stop 後 mPts 重賦值，函數閉包取實時引用） */
  window.__kmlensMeasGet = () => mPts;
})();

/* ===================== 35. 編輯（R50/E1） ===================== */
/* 屬性覆寫（edits）+ 繪製要素（drawn）統一側車 <file>.edits.json（桌面專用：無 KmlensHost.saveEdits
   橋的環境（Android）僅內存/localStorage 生效，不持久化到磁盤——用戶拍板不與 Android 對齊）。
   內容鍵 featKeyOf：名稱|kind|代表點——跨重載穩定（f.key 序號鍵隨 parse 順序漂移不可用） */
let editsCur = null;   /* { key: {name, desc} } 內存權威 */
let drawnCur = null;   /* [ {id, kind:'point'|'line'|'polygon', coords:[[lat,lng]...], name, desc, ts} ] */
function editsListOf(docKey){
  try {
    const all = JSON.parse(localStorage.getItem('kmlens_edits_v1') || '{}');
    const o = all[docKey];
    return (o && typeof o === 'object') ? o : {};
  } catch(e){ return {}; }
}
function editsSaveList(docKey, obj){
  try {
    const all = JSON.parse(localStorage.getItem('kmlens_edits_v1') || '{}');
    all[docKey] = obj;
    localStorage.setItem('kmlens_edits_v1', JSON.stringify(all));
  } catch(e){}
}
function firstCoordOf(f){
  /* 代表點：KML pendingEl 首個 coordinates 的首對（lng,lat）；GeoJSON geometry.coordinates 首點 */
  try {
    const pe = f.pendingEl;
    if (pe && typeof pe.querySelector === 'function'){
      const c = pe.querySelector('coordinates');
      if (c){
        const m = (c.textContent || '').trim().match(/^\\s*([-+]?\\d+(?:\\.\\d+)?)[\\s,]+([-+]?\\d+(?:\\.\\d+)?)/);
        if (m) return { lat: parseFloat(m[2]), lng: parseFloat(m[1]) };
      }
    } else if (pe && Array.isArray(pe.coordinates)){
      let a = pe.coordinates;
      while (Array.isArray(a) && Array.isArray(a[0])) a = a[0];
      if (Array.isArray(a) && a.length >= 2 && typeof a[0] === 'number') return { lat: a[1], lng: a[0] };
    }
    if (f.fg && typeof f.fg.getLatLng === 'function') return f.fg.getLatLng();
  } catch(e){}
  return null;
}
function featKeyOf(f){
  try {
    const pt = firstCoordOf(f);
    return f.name + '|' + f.kind + '|' + (pt ? pt.lat.toFixed(6) + ',' + pt.lng.toFixed(6) : '?');
  } catch(e){ return f.name + '|' + f.kind + '|?'; }
}
function applyEdits(){
  /* R32/R33 同款權威語義：宿主鏈側車必注入（有=其內容，無={}），非宿主鏈回退 localStorage */
  if (typeof L === 'undefined') return;
  let obj = null;
  if (window.__kmlensHostFed){
    const se = window.__kmlensSidecarEdits;
    if (se && typeof se === 'object') obj = se;
    else if (window.__kmlensSidecarEditsLast && typeof window.__kmlensSidecarEditsLast === 'object') obj = window.__kmlensSidecarEditsLast;
    if (obj !== null) window.__kmlensSidecarEditsLast = obj;
  }
  if (obj === null) obj = editsListOf(window.__kmlensDocKey || '');
  editsCur = (obj.edits && typeof obj.edits === 'object') ? obj.edits : {};
  drawnCur = Array.isArray(obj.drawn) ? obj.drawn.slice() : [];
}
function persistEdits(){
  const docKey = window.__kmlensDocKey || 'notes';
  const obj = { version: 1, doc: docKey, edits: editsCur || {}, drawn: drawnCur || [] };
  editsSaveList(docKey, obj);
  window.__kmlensEditsSaved = true;
  if (window.KmlensHost && typeof window.KmlensHost.saveEdits === 'function') {
    try { window.KmlensHost.saveEdits(JSON.stringify(obj)); } catch(err){}
  }
}
function applyEditSave(){
  const t = $('notetitle').value.trim(), d = $('notedesc').value.trim();
  const key = editKey, mode = noteDlgMode;
  closeNoteDlg();
  if (!key) return;
  if (mode === 'drawn'){
    /* 繪製要素命名/編輯——drawPending 幾何在 drawFinish 預存，編輯時按 drawnId 改 item */
    if (!drawnCur) drawnCur = [];
    let it = drawnCur.find(x => x.id === key);
    if (it){
      it.name = t; it.desc = d;
    } else if (drawPending && drawPending.id === key){
      it = { id: key, kind: drawPending.kind, coords: drawPending.coords, name: t, desc: d, ts: Date.now() };
      drawnCur.push(it);
      drawPending = null;
    }
    if (it){ rebuildDrawn(); persistEdits(); STATUS('繪製要素已保存：' + (t || '（無名）')); }
    return;
  }
  /* E1b：Placemark 屬性覆寫 */
  if (!editsCur) editsCur = {};
  editsCur[key] = { name: t, desc: d };
  persistEdits();
  feats.forEach(f => { if (!f.drawn && featKeyOf(f) === key && f.fg){
    const ed = editsCur[key];
    const html = popupHtml(ed.name || f.name, ed.desc || '');
    /* setPopupContent 原位刷新（popup 開著即時更新）；無 _popup 時再走 unbind/bind */
    if (f.fg._popup && typeof f.fg.setPopupContent === 'function') f.fg.setPopupContent(html);
    else { f.fg.unbindPopup(); f.fg.bindPopup(html, {maxWidth:360, autoPan:true}); }
  }});
  STATUS('要素已編輯');
}
function __kmlensCopyText(s){
  const fallback = () => {
    const ta = document.createElement('textarea');
    ta.value = s; ta.style.position = 'fixed'; ta.style.opacity = '0';
    document.body.appendChild(ta); ta.select();
    try { document.execCommand('copy'); } catch(err){}
    document.body.removeChild(ta);
  };
  if (navigator.clipboard && navigator.clipboard.writeText)
    navigator.clipboard.writeText(s).catch(() => { fallback(); });
  else fallback();
}

/* ===================== 36. 繪製（R50/E2） ===================== */
/* 地圖新建點/線/面：✏️ 開選擇條 → 採點（點=單擊即成，線/面=雙擊結束）→ 命名對話框 →
   pseudo feat 注入 feats（tb/te=null 恆顯示；kind 跟隨 R46 類型過濾；fitAll 天然含），
   側車 drawn 數組持久化，重掛載 applyDrawn 重建 */
let drawnRoot = null;
let drawOn = false, drawKind = null, drawPts = [], drawLayer = null, drawPending = null;
function ensureDrawnRoot(){
  if (!drawnRoot || (typeof map !== 'undefined' && map && !map.hasLayer(drawnRoot)))
    drawnRoot = L.layerGroup().addTo(map);
  return drawnRoot;
}
function rebuildDrawn(){
  const rm = feats.filter(f => f.drawn);
  rm.forEach(f => { try { if (f.fg && f.folder && f.folder.group) f.folder.group.removeLayer(f.fg); } catch(e){} });
  feats = feats.filter(f => !f.drawn);
  const rootL = ensureDrawnRoot();
  rootL.clearLayers();
  (drawnCur || []).forEach(it => {
    const cs = (it.coords || []).map(c => [c[0], c[1]]);
    const parts = [];
    if (it.kind === 'point'){
      cs.forEach(c => parts.push(L.circleMarker(c, { radius: 7, color: '#f0b445', weight: 2, fillColor: '#f0b445', fillOpacity: .45 })));
    } else if (it.kind === 'line'){
      parts.push(L.polyline(cs, { color: '#f0b445', weight: 3 }));
    } else {
      parts.push(L.polygon(cs, { color: '#f0b445', weight: 2, fillColor: '#f0b445', fillOpacity: .25 }));
    }
    const fg = L.featureGroup(parts);
    fg.bindPopup(popupHtml(it.name || ('繪製' + (it.kind === 'point' ? '點' : it.kind === 'line' ? '線' : '面')), it.desc || ''), {maxWidth:360, autoPan:true});
    const f = { key: 'k' + feats.length, name: it.name || ('繪製' + it.kind), desc: it.desc || '', descHtml: it.desc || '',
                tb: null, te: null, fg: fg, folder: { group: rootL, checked: true }, shown: true,
                kind: it.kind, built: true, drawn: true, drawnId: it.id };
    fg.eachLayer(l => { l.__kmlensFeat = f; });
    feats.push(f);
    if (f.shown) rootL.addLayer(fg);
  });
}
function applyDrawn(){ rebuildDrawn(); }
function deleteDrawnItem(id){
  if (!drawnCur) drawnCur = [];
  const i = drawnCur.findIndex(x => x.id === id);
  if (i < 0) return;
  drawnCur.splice(i, 1);
  rebuildDrawn();
  persistEdits();
  STATUS('繪製要素已刪除');
}
function drawStart(kind){
  if (typeof mOn !== 'undefined' && mOn){ STATUS('請先退出測量模式（📏）'); return; }
  drawOn = true; drawKind = kind; drawPts = [];
  map.doubleClickZoom.disable();
  const db = $('drawbar'); if (db) db.classList.remove('on');
  STATUS(kind === 'point' ? '繪製點：單擊地圖放置' : '繪製' + (kind === 'line' ? '線' : '面') + '：單擊取點，雙擊結束，Esc 取消');
}
function drawCancel(){
  drawOn = false; drawPts = []; drawPending = null;
  if (drawLayer){ map.removeLayer(drawLayer); drawLayer = null; }
  map.doubleClickZoom.enable();
  STATUS('繪製已取消');
}
function drawFinish(){
  const pts = drawPts.slice();
  drawOn = false;
  if (drawLayer){ map.removeLayer(drawLayer); drawLayer = null; }
  map.doubleClickZoom.enable();
  if (drawKind === 'point' ? pts.length < 1 : pts.length < 2){ STATUS('繪製取消：點數不足'); return; }
  const id = 'd' + Date.now() + Math.random().toString(36).slice(2, 7);
  drawPending = { id: id, kind: drawKind, coords: pts };
  const coordStr = fmtDMS(pts[0][0], 'N', 'S') + ' ' + fmtDMS(pts[0][1], 'E', 'W') +
    '  （' + pts.length + ' 點' + (drawKind === 'polygon' ? '，自動閉合' : '') + '）';
  openEditDlg(id, '', '', coordStr, 'drawn');
}
(function drawBoot(){
  if (typeof map === 'undefined' || !map){ setTimeout(drawBoot, 60); return; }
  if (!document.getElementById('drawbar')){
    const db = document.createElement('div');
    db.id = 'drawbar';
    db.innerHTML = '繪製：<button data-dk="point">點</button><button data-dk="line">線</button><button data-dk="polygon">面</button><button data-dk="cancel">取消</button>';
    document.body.appendChild(db);
  }
  $('drawbtn').onclick = e => {
    e.stopPropagation();
    if (typeof mOn !== 'undefined' && mOn){ STATUS('請先退出測量模式（📏）'); return; }
    $('drawbar').classList.toggle('on');
  };
  document.querySelectorAll('#drawbar button').forEach(b => {
    b.onclick = () => {
      if (b.getAttribute('data-dk') === 'cancel'){ $('drawbar').classList.remove('on'); return; }
      drawStart(b.getAttribute('data-dk'));
    };
  });
  map.on('click', e => {
    if (!drawOn) return;
    const ll = [e.latlng.lat, e.latlng.lng];
    if (drawKind === 'point'){ drawPts = [ll]; drawFinish(); return; }
    drawPts.push(ll);
    if (drawLayer){ map.removeLayer(drawLayer); }
    drawLayer = drawKind === 'line'
      ? L.polyline(drawPts, { color: '#f0b445', weight: 3, dashArray: '4 5' }).addTo(map)
      : L.polygon(drawPts, { color: '#f0b445', weight: 2, fillOpacity: .2 }).addTo(map);
  });
  map.on('dblclick', () => {
    if (!drawOn || drawKind === 'point') return;
    /* 雙擊前的第二下 click 會推入重複點（測量 34 節同款），剔除 */
    const n = drawPts.length;
    if (n >= 2 && Math.abs(drawPts[n-1][0] - drawPts[n-2][0]) < 1e-9 && Math.abs(drawPts[n-1][1] - drawPts[n-2][1]) < 1e-9) drawPts.pop();
    drawFinish();
  });
  document.addEventListener('keydown', e => { if (e.key === 'Escape' && drawOn){ e.stopPropagation(); drawCancel(); } });
})();

/* ===================== 37. 彈窗複製座標 + 編輯接線（R50） ===================== */
/* popupopen：座標來源——點要素=標記自身（零偏移）；線/面=最近頂點（點擊處彈窗不一定是頂點）。
   .kc 複製座標、.ke 編輯（features→屬性覆寫；drawn→繪製要素編輯）、繪製要素 khd 注入 🗑 */
(function popBoot(){
  if (typeof map === 'undefined' || !map){ setTimeout(popBoot, 60); return; }
  map.on('popupopen', e => {
    try {
      const el = e.popup.getElement(); if (!el) return;
      const src = e.popup._source, cl = e.popup.getLatLng();
      let ll = cl;
      if (src && typeof src.getLatLng === 'function') ll = src.getLatLng();
      else if (src && typeof src.getLatLngs === 'function'){
        const flat = [];
        (function walk(a){ if (Array.isArray(a)) a.forEach(walk); else if (a && typeof a.lat === 'number') flat.push(a); })(src.getLatLngs());
        let bd = Infinity;
        flat.forEach(p => {
          const d = Math.pow(p.lat - cl.lat, 2) + Math.pow((p.lng - cl.lng) * Math.cos(cl.lat * Math.PI / 180), 2);
          if (d < bd){ bd = d; ll = p; }
        });
      }
      window.__kmlensPopCopy = { lat: ll.lat, lng: ll.lng };
      /* R50：FeatureGroup.openPopup 會把 _source 重指為子 layer——優先用子 layer 反向引用定位要素 */
      const feat = src && src.__kmlensFeat ? src.__kmlensFeat
        : (typeof feats !== 'undefined' && feats) ? feats.find(f => f.fg === src) : null;
      const kc = el.querySelector('.kc');
      if (kc) kc.onclick = () => {
        const s = fmtCoordQ(window.__kmlensPopCopy.lat, window.__kmlensPopCopy.lng);
        window.__kmlensPopCopyVal = s;
        __kmlensCopyText(s);
        kc.textContent = '✓';
        setTimeout(() => { try { kc.textContent = '📍'; } catch(err){} }, 1000);
        STATUS('已複製：' + s);
      };
      const khd = el.querySelector('.khd');
      const oldDel = el.querySelector('.kdr');
      if (oldDel) oldDel.remove();
      const ke = el.querySelector('.ke');
      if (feat && feat.drawn){
        if (khd && !oldDel){
          const db = document.createElement('button');
          db.className = 'kc kdr'; db.textContent = '🗑'; db.title = '刪除此繪製要素';
          db.setAttribute('data-did', feat.drawnId);
          db.onclick = () => { deleteDrawnItem(feat.drawnId); map.closePopup(); };
          khd.insertBefore(db, khd.querySelector('.kz'));
        }
      }
      if (ke){
        if (feat && !feat.drawn){
          ke.style.display = '';
          ke.onclick = () => {
            let ed = null;
            try { ed = (editsCur || {})[featKeyOf(feat)]; } catch(err){}
            const nm = ed && ed.name ? ed.name : feat.name;
            const ds = ed ? (ed.desc || '') : (feat.desc || '');
            const cs = fmtDMS(window.__kmlensPopCopy.lat, 'N', 'S') + ' ' + fmtDMS(window.__kmlensPopCopy.lng, 'E', 'W');
            openEditDlg(featKeyOf(feat), nm, ds, cs, 'edit');
          };
        } else if (feat && feat.drawn){
          ke.style.display = '';
          ke.onclick = () => {
            const it = (drawnCur || []).find(x => x.id === feat.drawnId);
            const cs = fmtDMS(window.__kmlensPopCopy.lat, 'N', 'S') + ' ' + fmtDMS(window.__kmlensPopCopy.lng, 'E', 'W');
            openEditDlg(feat.drawnId, it ? it.name : feat.name, it ? (it.desc || '') : '', cs, 'drawn');
          };
        } else ke.style.display = 'none';
      }
    } catch(err){}
  });
})();
</script>
</body>""", '3r-7')

# ===== R51：篩選下拉（3s，方案 B——面/線/點收進單一「篩選」按鈕下拉面板 + n/3 徽標）
#           + 測距單位選擇框美化（自繪深色面板替代原生 select 彈出）=====
# 3s-1) treebar：三個 gft 按鈕收進「篩選」下拉面板（checkbox 三行 + 全部顯示）
rep("""          <button id="gfpoly" class="gft" title="顯示/隱藏全部面（多邊形）要素（僅顯示過濾，不改勾選）">面</button>
          <button id="gfline" class="gft" title="顯示/隱藏全部線要素（僅顯示過濾，不改勾選）">線</button>
          <button id="gfpt" class="gft" title="顯示/隱藏全部點要素（僅顯示過濾，不改勾選）">點</button>""",
"""          <span id="gfwrap"><button id="gfsel" class="gft" title="按幾何類型篩選顯示（面/線/點，僅顯示過濾不改勾選；有隱藏類型時顯示 n/3 徽標）">篩選</button>
          <div id="gfpanel" hidden>
            <div class="gfr"><input type="checkbox" id="gfc-poly" checked><label for="gfc-poly">面（多邊形）</label></div>
            <div class="gfr"><input type="checkbox" id="gfc-line" checked><label for="gfc-line">線</label></div>
            <div class="gfr"><input type="checkbox" id="gfc-pt" checked><label for="gfc-pt">點</label></div>
            <div class="gfall" id="gfall">全部顯示</div>
          </div></span>""", '3s-1')

# 3s-2) 下拉面板 CSS（非模態 popover：hidden 屬性受全局 [hidden]!important 規則保護，點外/Esc 關閉）
rep("""  .treebar .gft.off{opacity:.35;border-style:dashed;text-decoration:line-through}""",
"""  .treebar .gft.off{opacity:.35;border-style:dashed;text-decoration:line-through}
  #gfwrap{position:relative;display:inline-flex}
  #gfsel.gft.part{border-color:#3d7ef0;color:#79b8ff;font-weight:600}
  #gfpanel{position:absolute;top:calc(100% + 6px);left:0;z-index:9200;min-width:150px;background:#161b22;
    border:1px solid #30363d;border-radius:9px;box-shadow:0 8px 24px rgba(0,0,0,.55);padding:6px}
  #gfpanel .gfr{display:flex;align-items:center;gap:8px;padding:7px 9px;border-radius:6px;cursor:pointer;
    font-size:12.5px;color:#c9d1d9;user-select:none;-webkit-user-select:none}
  #gfpanel .gfr:hover{background:rgba(255,255,255,.06)}
  #gfpanel input[type=checkbox]{accent-color:#3d7ef0;margin:0}
  #gfpanel label{cursor:pointer}
  #gfpanel .gfall{margin-top:4px;padding:7px 9px;border-top:1px solid #30363d;font-size:12.5px;color:#79b8ff;cursor:pointer}
  #gfpanel .gfall:hover{background:rgba(255,255,255,.06)}""", '3s-2')

# 3s-3) 31 節改綁：checkbox 行驅動 geomFilter（狀態機/applyTime 權威重估/R30 補建不變），徽標同步 + 開合交互
rep("""var geomFilter = { polygon: true, line: true, point: true };
function bindGeomFilter(id, kind){
  const b = document.getElementById(id);
  if (!b) return;
  b.onclick = () => {
    geomFilter[kind] = !geomFilter[kind];
    b.classList.toggle('off', !geomFilter[kind]);
    applyTime(year);   /* 單點權威重估 shown；重開過濾時未建層要素由 R30 補建路徑重建 */
  };
}
bindGeomFilter('gfpoly', 'polygon');
bindGeomFilter('gfline', 'line');
bindGeomFilter('gfpt', 'point');""",
"""var geomFilter = { polygon: true, line: true, point: true };
const GFK = [['gfc-poly', 'polygon'], ['gfc-line', 'line'], ['gfc-pt', 'point']];
function gfSync(){
  const b = document.getElementById('gfsel');
  if (!b) return;
  const off = GFK.filter(x => !geomFilter[x[1]]).length;
  b.textContent = off ? '篩選 ' + off + '/3' : '篩選';
  b.classList.toggle('part', off > 0);
}
function gfApply(){
  applyTime(year);   /* 單點權威重估 shown；重開過濾時未建層要素由 R30 補建路徑重建 */
  gfSync();
}
GFK.forEach(x => {
  const cb = document.getElementById(x[0]);
  if (cb) cb.onchange = () => { geomFilter[x[1]] = cb.checked; gfApply(); };
});
(function(){
  const sel = document.getElementById('gfsel'), pan = document.getElementById('gfpanel');
  if (!sel || !pan) return;
  sel.onclick = (e) => { e.stopPropagation(); pan.hidden = !pan.hidden; };
  document.addEventListener('click', (e) => { if (!pan.hidden && !pan.contains(e.target)) pan.hidden = true; });
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape') pan.hidden = true; });
  const all = document.getElementById('gfall');
  if (all) all.onclick = () => {
    GFK.forEach(x => { geomFilter[x[1]] = true; const c = document.getElementById(x[0]); if (c) c.checked = true; });
    gfApply();
    pan.hidden = true;
  };
})();
gfSync();""", '3s-3')

# 3s-4) 測距單位：原生 select 降為隱藏狀態Holder（KMLENS_MEAS 探针 mu.value 鏈路不變），
#        新增自繪按鈕 + 深色分組面板（WebView 原生 select 彈出無法樣式化，Android 真機白底刺眼）
rep("""  <div class="mrow"><label class="ml">單位</label><select id="munit">
    <optgroup label="通用">
      <option>公里</option><option>公尺</option><option>英里</option><option>英尺</option>
      <option>碼</option><option>海浬</option><option>公分</option><option>毫米</option>
      <option>英寸</option><option>度</option><option>鍵（國際）</option><option>地圖單位</option>
    </optgroup>
    <optgroup label="明朝計量">
      <option>尺（明）</option><option>丈（明）</option><option>步（明）</option><option>里（明）</option>
    </optgroup>
  </select></div>""",
"""  <div class="mrow"><label class="ml">單位</label>
    <span id="muwrap"><button type="button" id="munitbtn" title="選擇距離單位"></button>
    <div id="mupanel" hidden></div></span>
    <select id="munit" hidden>
      <optgroup label="通用">
        <option>公里</option><option>公尺</option><option>英里</option><option>英尺</option>
        <option>碼</option><option>海浬</option><option>公分</option><option>毫米</option>
        <option>英寸</option><option>度</option><option>鍵（國際）</option><option>地圖單位</option>
      </optgroup>
      <optgroup label="明朝計量">
        <option>尺（明）</option><option>丈（明）</option><option>步（明）</option><option>里（明）</option>
      </optgroup>
    </select></div>""", '3s-4')

# 3s-5) 單位面板 CSS（沿用 #munit 视觉語言：深色/藍色 hover/勾選行 ✓ 標記）
rep("""  #munit:focus{border-color:#3d7ef0}""",
"""  #munit:focus{border-color:#3d7ef0}
  #muwrap{flex:1;min-width:0;position:relative;display:flex}
  #munitbtn{flex:1;min-width:0;text-align:left;-webkit-appearance:none;appearance:none;
    background:#0d1117 url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='10' height='6'%3E%3Cpath d='M1 1l4 4 4-4' stroke='%238b949e' stroke-width='1.5' fill='none'/%3E%3C/svg%3E") no-repeat right 9px center;
    border:1px solid #30363d;border-radius:7px;color:#e6edf3;padding:6px 26px 6px 9px;font-size:12.5px;outline:none;cursor:pointer}
  #munitbtn:hover{border-color:#3d7ef0}
  #mupanel{position:absolute;top:calc(100% + 6px);left:0;right:0;z-index:9300;max-height:230px;overflow:auto;
    background:#161b22;border:1px solid #30363d;border-radius:9px;box-shadow:0 8px 24px rgba(0,0,0,.55);padding:5px}
  #mupanel .mugr{font-size:11px;color:#8b949e;padding:6px 9px 3px;letter-spacing:.5px}
  #mupanel .muropt{padding:7px 9px;border-radius:6px;font-size:12.5px;color:#c9d1d9;cursor:pointer}
  #mupanel .muropt:hover{background:rgba(255,255,255,.06)}
  #mupanel .muropt.on{color:#79b8ff;font-weight:600}
  #mupanel .muropt.on::after{content:'✓';float:right;color:#3fb950;font-weight:400}""", '3s-5')

# 3s-6) 單位面板接線——從隱藏 select 的 optgroup 生成行（單位表單一來源不重抄），
#        選中走 sel.value + dispatch change（既有 render() 監聽零改動）
rep("""    $('munit').addEventListener('change', () => { render(); });""",
"""    $('munit').addEventListener('change', () => { render(); });
    (function(){
      const sel = $('munit'), btn = $('munitbtn'), pan = $('mupanel');
      if (!sel || !btn || !pan) return;
      function syncOn(){
        btn.textContent = sel.value || '公里';
        pan.querySelectorAll('.muropt').forEach(r => r.classList.toggle('on', r.textContent === sel.value));
      }
      function build(){
        if (pan.childElementCount) return;
        sel.querySelectorAll('optgroup').forEach(g => {
          const gh = document.createElement('div'); gh.className = 'mugr'; gh.textContent = g.label || ''; pan.appendChild(gh);
          g.querySelectorAll('option').forEach(o => {
            const r = document.createElement('div'); r.className = 'muropt'; r.textContent = o.textContent; pan.appendChild(r);
          });
        });
      }
      btn.onclick = (e) => { e.stopPropagation(); build(); syncOn(); pan.hidden = !pan.hidden; };
      pan.addEventListener('click', (e) => {
        const r = e.target.closest('.muropt');
        if (!r) return;
        sel.value = r.textContent;
        sel.dispatchEvent(new Event('change'));   /* 復用既有 render() 監聽 */
        syncOn();
        pan.hidden = true;
      });
      document.addEventListener('click', (e) => { if (!pan.hidden && !pan.contains(e.target)) pan.hidden = true; });
      document.addEventListener('keydown', (e) => { if (e.key === 'Escape') pan.hidden = true; });
      syncOn();
    })();""", '3s-6')
# 3t-1/3t-2) R53：側欄放寬 288→336——treebar 六按鈕（全開/全關/反選/全折/全展/篩選）
# 一行需 ~270px，288 扣內邊距僅 ~264px 致按鈕折行；336 內容區 ~312px 一行放下有餘量。
# 小屏斷點 max-width 同步 320→336。
rep('#side{position:absolute;top:12px;right:12px;bottom:12px;width:288px;',
    '#side{position:absolute;top:12px;right:12px;bottom:12px;width:336px;', '3t-1')
rep('#side{width:82vw;max-width:320px}',
    '#side{width:82vw;max-width:336px}', '3t-2')
# 3u-1/3u-2) R54：drawbar（繪製選擇條）頂部對齊右列 − 按鈕 + 防折行。
# 根因：top:8px 未加 --kmlens-top，Android edge-to-edge 下鑽進狀態欄；
# 對齊目標：zoombox top(12) + ＋鈕(30) + gap(5) = 47px（edge 下 calc 隨 inset 下移，桌面 var 回退 0）。
# 折行：容器與按鈕補 white-space:nowrap；padding/gap 放寬（按鈕 6px14→6px16、gap 8→10）。
rep('  #drawbar{position:absolute;top:8px;left:50%;transform:translateX(-50%);z-index:8600;background:#161b22;border:1px solid #30363d;border-radius:10px;padding:8px 12px;display:none;gap:8px;align-items:center;box-shadow:0 8px 28px rgba(0,0,0,.5);font-size:12.5px;color:#8b949e}',
    '  #drawbar{position:absolute;top:calc(47px + var(--kmlens-top,0px));left:50%;transform:translateX(-50%);z-index:8600;background:#161b22;border:1px solid #30363d;border-radius:10px;padding:8px 14px;display:none;gap:10px;align-items:center;box-shadow:0 8px 28px rgba(0,0,0,.5);font-size:12.5px;color:#8b949e;white-space:nowrap}', '3u-1')
rep('  #drawbar button{background:#21262d;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:6px 14px;cursor:pointer;font-size:12.5px}',
    '  #drawbar button{background:#21262d;border:1px solid #30363d;border-radius:7px;color:#c9d1d9;padding:6px 16px;cursor:pointer;font-size:12.5px;white-space:nowrap}', '3u-2')
# 3v-1) R55：手機無 Esc——繪製中 drawbar 不收起，轉態「完成／取消」控制條。
# drawStart：remove('on') → drawbarCtl(kind)；STATUS 文案同步（Esc 保留為桌面路徑）。
rep("""  map.doubleClickZoom.disable();
  const db = $('drawbar'); if (db) db.classList.remove('on');
  STATUS(kind === 'point' ? '繪製點：單擊地圖放置' : '繪製' + (kind === 'line' ? '線' : '面') + '：單擊取點，雙擊結束，Esc 取消');""",
"""  map.doubleClickZoom.disable();
  drawbarCtl(kind);
  STATUS(kind === 'point' ? '繪製點：單擊地圖放置' : '繪製' + (kind === 'line' ? '線' : '面') + '：單擊取點，雙擊結束（完成／取消可退出）');""", '3v-1')
# 3v-2) drawCancel：恢復類型選擇條
rep("""  if (drawLayer){ map.removeLayer(drawLayer); drawLayer = null; }
  map.doubleClickZoom.enable();
  STATUS('繪製已取消');""",
"""  if (drawLayer){ map.removeLayer(drawLayer); drawLayer = null; }
  map.doubleClickZoom.enable();
  drawbarSel();
  STATUS('繪製已取消');""", '3v-2')
# 3v-3) drawFinish：點數不足回選擇條；成功路徑收起（命名對話框接管）
rep("""  if (drawKind === 'point' ? pts.length < 1 : pts.length < 2){ STATUS('繪製取消：點數不足'); return; }""",
"""  if (drawKind === 'point' ? pts.length < 1 : pts.length < 2){ drawbarSel(); STATUS('繪製取消：點數不足'); return; }""", '3v-3')
rep("""  const id = 'd' + Date.now() + Math.random().toString(36).slice(2, 7);""",
"""  drawbarSel(true);
  const id = 'd' + Date.now() + Math.random().toString(36).slice(2, 7);""", '3v-4')
# 3v-5) drawBoot：注入 drawbarSel/drawbarCtl + 事件委托（繪製態分流 完成/取消，選擇態分流 類型/收起）
rep("""  if (!document.getElementById('drawbar')){
    const db = document.createElement('div');
    db.id = 'drawbar';
    db.innerHTML = '繪製：<button data-dk="point">點</button><button data-dk="line">線</button><button data-dk="polygon">面</button><button data-dk="cancel">取消</button>';
    document.body.appendChild(db);
  }""",
"""  if (!document.getElementById('drawbar')){
    const db = document.createElement('div');
    db.id = 'drawbar';
    document.body.appendChild(db);
  }
  window.drawbarSel = function(hide){ const db = document.getElementById('drawbar'); if (!db) return;
    db.innerHTML = '繪製：<button data-dk="point">點</button><button data-dk="line">線</button><button data-dk="polygon">面</button><button data-dk="cancel">取消</button>';
    if (hide) db.classList.remove('on'); };
  window.drawbarCtl = function(kind){ const db = document.getElementById('drawbar'); if (!db) return;
    db.innerHTML = '繪製' + (kind === 'line' ? '線' : kind === 'polygon' ? '面' : '點') + '：<button data-dk="finish"' + (kind === 'point' ? ' disabled' : '') + '>完成</button><button data-dk="cancel">取消</button>';
    db.classList.add('on'); };
  drawbarSel();""",
'3v-5')
rep("""  document.querySelectorAll('#drawbar button').forEach(b => {
    b.onclick = () => {
      if (b.getAttribute('data-dk') === 'cancel'){ $('drawbar').classList.remove('on'); return; }
      drawStart(b.getAttribute('data-dk'));
    };
  });""",
"""  $('drawbar').addEventListener('click', e => {
    const b = e.target.closest('button[data-dk]'); if (!b || b.disabled) return;
    const dk = b.getAttribute('data-dk');
    if (drawOn){ if (dk === 'cancel') drawCancel(); else if (dk === 'finish') drawFinish(); return; }
    if (dk === 'cancel'){ $('drawbar').classList.remove('on'); return; }
    drawStart(dk);
  });""", '3v-6')
# 3w-1~3w-3) R56：桌面篩選下拉被側欄 overflow:hidden（.pane 同）截斷——
# #gfpanel 改 position:fixed 脫離裁剪上下文，展開時 getBoundingClientRect 按鈕定位（left 對齊按鈕、top=按鈕底+6）；
# label「面（多邊形）」精簡為「面」。
rep('<label for="gfc-poly">面（多邊形）</label>', '<label for="gfc-poly">面</label>', '3w-1')
rep('  #gfpanel{position:absolute;top:calc(100% + 6px);left:0;z-index:9200;min-width:150px;background:#161b22;',
    '  #gfpanel{position:fixed;z-index:9200;min-width:150px;background:#161b22;', '3w-2')
rep("""  sel.onclick = (e) => { e.stopPropagation(); pan.hidden = !pan.hidden; };""",
"""  sel.onclick = (e) => {
    e.stopPropagation();
    if (pan.hidden){ const r = sel.getBoundingClientRect(); pan.hidden = false; const w = pan.offsetWidth || 150; pan.style.left = Math.max(8, Math.min(r.left, window.innerWidth - w - 8)) + 'px'; pan.style.top = (r.bottom + 6) + 'px'; }
    else pan.hidden = true;
  };""", '3w-3')
# 3x-1) R58：3w fixed 面板在桌面失效——#side 有 backdrop-filter:blur(14px)（且 .hide 態帶 transform），
# 兩者均創建 containing block，position:fixed 退化為相對 #side 定位；JS 寫入的 getBoundingClientRect 視口坐標
# 與該基準疊加（側欄在右側 x≈932）→ 面板飛出屏幕右側不可見 = 用戶所見「點擊失效」。探针只斷言 hidden 屬性故假陰性。
# 正解：初始化時把面板移掛 document.body——真正脫離包含塊與 overflow 裁剪，fixed 相對視口，坐標精確；
# click-away（pan.contains）與 Esc 監聽引用同一節點，移掛後照常工作。
rep("""  const sel = document.getElementById('gfsel'), pan = document.getElementById('gfpanel');
  if (!sel || !pan) return;""",
"""  const sel = document.getElementById('gfsel'), pan = document.getElementById('gfpanel');
  if (!sel || !pan) return;
  document.body.appendChild(pan);""", '3x-1')
# 3y-1~3y-4) R59：folder 描述與來源路徑——樹行 hover tooltip
# A) KML Folder/Document 自帶 <description> 此前被 walk() 丟棄（只存 name）→ 解析進 n.desc；
# B) 殼層打開文件的完整路徑（含 QGZ 每層 datasource）此前從未進內核 → 殼層掛載後調
#    __kmlensSetSrc(name, path)，srcMap 按節點名匹配寫 n.desc 並即時刷 title；
#    未命中（KML 內層名≠文檔顯示名）落到根節點兜底。buildTreeUI 重建時 title 從
#    n.desc || srcMap[n.name] 取，緩存重掛載路徑不丟。
rep("""function newNode(name, parent){
  const n = {
    name: name || '未命名',""",
"""function newNode(name, parent, desc){
  const n = {
    name: name || '未命名',
    desc: desc || '',""", '3y-1')
rep("""        const nm = K.txt(c, 'name') || (ln === 'Document' ? '文件' : '未命名資料夾');
        const child = newNode(nm, node);
        if (K.txt(c, 'open') === '0') child.open = false;""",
"""        const nm = K.txt(c, 'name') || (ln === 'Document' ? '文件' : '未命名資料夾');
        const child = newNode(nm, node, (K.txt(c, 'description') || '').replace(/<[^>]+>/g, ' ').trim().slice(0, 200));
        if (K.txt(c, 'open') === '0') child.open = false;""", '3y-2')
rep("""     <span class="tname" title="${esc(n.name)}">${esc(n.name)}</span>
     <span class="tct"></span>`;""",
"""     <span class="tname" title="${esc(n.desc || srcMap[n.name] || n.name)}">${esc(n.name)}</span>
     <span class="tct"></span>`;""", '3y-3')
rep("""function mount(parsed){
  /* 3o：薄殼——單文檔走 mountDocs（與舊掛載等價，零行為變化） */""",
"""/* 3y（R59）：來源路徑登記——殼層掛載後注入；name 匹配節點寫 desc+刷 title；
   未命中（KML 內層名≠文檔顯示名）落樹頂第一行（root.children[0]，root 有子時 root.el=null 不渲染行）；
   title 拼接保留 KML 自帶 description（換行分隔）不覆蓋 */
var srcMap = {};
function srcApply(n, path){
  n.desc = (n.desc && n.desc !== path) ? n.desc + '\\n' + path : path;
  if (n.el){ const t = n.el.querySelector('.tname'); if (t) t.title = n.desc; }
}
window.__kmlensSetSrc = function(name, path){
  if (!path) return;
  srcMap[name] = path;
  let hit = false;
  nodes.forEach(n => {
    if (!hit && n.name === name){ srcApply(n, path); hit = true; }
  });
  if (!hit && root) srcApply(root.children[0] || root, path);
};

function mount(parsed){
  /* 3o：薄殼——單文檔走 mountDocs（與舊掛載等價，零行為變化） */""", '3y-4')

# ============ R61：3z 雙窗口視口同步 ============
# 3z-1：⚙ 設置菜單加「新窗口」「視口同步」兩項（openSetMenu 動態 items，label 實時反映同步態）
rep("""  if (typeof host.toggleDecorated === 'function')
    items.push({ label: '無邊框模式' + (host.getDecorated && !host.getDecorated() ? '  ✓' : ''), fn: () => { host.toggleDecorated(); /* R76：宿主不回推，本地同步鏡像修 ✓ 恆陳舊 */ if (host.getDecorated) window.__kmlensDecorated = !window.__kmlensDecorated; } });""",
"""  if (typeof host.toggleDecorated === 'function')
    items.push({ label: '無邊框模式' + (host.getDecorated && !host.getDecorated() ? '  ✓' : ''), fn: () => { host.toggleDecorated(); /* R76：宿主不回推，本地同步鏡像修 ✓ 恆陳舊 */ if (host.getDecorated) window.__kmlensDecorated = !window.__kmlensDecorated; } });
  /* R62 fix：分屏對比排在「新窗口」之前（用戶要求） */
  if (typeof host.newSplit === 'function')
    items.push({ label: '分屏對比（左右）', fn: () => host.newSplit() });
  /* 3z（R61）：雙窗口對比——新窗口入口 + 視口同步開關（主從：拖動窗為源，宿主中繼） */
  if (typeof host.newWindow === 'function')
    items.push({ label: '新窗口（雙窗對比）', fn: () => host.newWindow() });
  if (typeof host.syncSet === 'function')
    items.push({ label: '視口同步' + (window.__kmlensSync ? '  ✓' : ''), fn: () => host.syncSet(!window.__kmlensSync) });
  /* R62 fix：退出分屏（僅分屏態有效，宿主側幂等） */
  if (typeof host.exitSplit === 'function')
    items.push({ label: '退出分屏', fn: () => host.exitSplit() });""", '3z-1')

# 3z-2：38 節——同步態 + 視口應用 + moveend 上報（ksyncBoot 輪詢 map 就緒，R34/R47 時序坑同款規避）
rep('</script>\n</body>',
"""/* ===================== 38. 視口同步（R61） ===================== */
window.__kmlensSync = false;
window.__kmlensSyncApply = function(v){
  if (typeof map === 'undefined' || !map) return;
  try {
    /* R62 fix：跟隨窗套用時抑制自身 moveend 回傳（避免反馈环/焦点判定失效） */
    window.__kmlensSyncMuting = true;
    map.setView([v.lat, v.lng], v.z, {animate:false});
    if (typeof map.setBearing === 'function') map.setBearing(v.b || 0);
    setTimeout(function(){ window.__kmlensSyncMuting = false; }, 300);
  } catch(e){}
};
function ksyncRep(){
  if (!window.__kmlensSync) return;
  if (window.__kmlensSyncMuting) return;
  if (typeof map === 'undefined' || !map || typeof KmlensHost === 'undefined') return;
  var c = map.getCenter();
  KmlensHost.syncView(c.lat, c.lng, map.getZoom(), (typeof map.getBearing === 'function') ? map.getBearing() : 0);
}
window.__kmlensSyncRep = ksyncRep;
(function ksyncBoot(){
  if (typeof map === 'undefined' || !map){ setTimeout(ksyncBoot, 60); return; }
  map.on('moveend', ksyncRep);
})();

</script>
</body>""", '3z-2')

# ============ R62：40 分屏 pane 模式 ============
# 40a-1：CSS——html.kpane-b（右視窗）收纳 chrome（#side 侧栏/树栏 + #shotbox 工具列），只留地图 + 悬浮 📂
rep('  .treebar{display:flex;flex-wrap:wrap;gap:6px;align-items:center}',
"""  .treebar{display:flex;flex-wrap:wrap;gap:6px;align-items:center}
  /* R62 fix：pane B 保留側欄（#zoombox 的 ☰ 可展開），只隱工具列 #shotbox */
  html.kpane-b #shotbox { display:none !important; }
  html.kpane-b .leaflet-control-attribution { font-size:9px; }
  #panefile { display:none; position:fixed; top:8px; left:8px; z-index:1000;
    background:rgba(255,255,255,.05); border:1px solid #30363d; color:#9aa4b2;
    border-radius:4px; padding:2px 8px; font-size:14px; cursor:pointer; }
  html.kpane-b #panefile { display:block; }
  #panefile:hover { color:#e6edf7; border-color:#3d7ef0; }""", '40a-1')

# 40a-2：39 節——pane=b 检测（双保险，与 shim DocumentStart class 一致）+ 悬浮 📂 + ResizeObserver（拖分隔条不触发 window resize，Leaflet 尺寸感知失效必须补）
rep('</script>\n</body>',
"""/* ===================== 39. 分屏 pane 模式（R62） ===================== */
if (location.search.indexOf('pane=b') > -1){
  document.documentElement.classList.add('kpane-b');
  /* R62 fix：側欄默認收起（半屏不遮地圖），☰ 可展開／再點收起 */
  var sd = document.getElementById('side');
  if (sd) { sd.classList.add('hide'); document.body.classList.remove('side-open'); }
  var pf = document.createElement('button');
  pf.id = 'panefile'; pf.title = '開啟檔案（分屏右視窗）'; pf.textContent = '📂';
  pf.addEventListener('click', function(){ if (typeof KmlensHost !== 'undefined' && KmlensHost.pickFile) KmlensHost.pickFile(); });
  document.body.appendChild(pf);
}
(function(){
  var m = document.getElementById('map');
  if (!m || typeof ResizeObserver === 'undefined') return;
  var ro = new ResizeObserver(function(){
    if (typeof map !== 'undefined' && map) { try { map.invalidateSize(); } catch(e){} }
  });
  ro.observe(m);
})();

</script>
</body>""", '40a-2')

# 40a-3（R62 fix）：菜单项已合併入 3z-1（分屏對比→新窗口→視口同步→退出分屏 順序），此处不再追加

# ============ 41（R67）：資料全距無視時標全顯（拍板 1-2 初始維持現狀 / 2-1 拖動退出並取消高亮） ============

# 41-1) 狀態位
rep("""let curPreset = 'late';""",
"""let curPreset = 'late';
let timeBypass = false;   /* 41 節：資料全距激活時無視時標全顯 */""", '41-1')

# 41-2) applyTime 條件旁路（排在 3p-3 之後：其改寫後的錨文本）
rep("""    const on = (!hasTime || f.tb == null
      || (f.tb <= y && y <= (f.te == null ? f.tb : f.te)))""",
"""    const on = (!hasTime || f.tb == null || timeBypass   /* 41：資料全距無視時標 */
      || (f.tb <= y && y <= (f.te == null ? f.tb : f.te)))""", '41-2')

# 41-3) STATUS 文案
rep("""  STATUS(`顯示 ${shown} / ${feats.length} 項　${domain.label} ${lo}–${domain.max}`);""",
"""  STATUS(`顯示 ${shown} / ${feats.length} 項　${domain.label} ${lo}–${domain.max}${timeBypass ? '（全部顯示）' : ''}`);""", '41-3')

# 41-4) 要素列表跳轉：全顯模式下不遷移年份（否則 setYear 非 silent 會誤退出全顯）
rep("""  if (hasTime && f.tb != null){
    const e = f.te == null ? f.tb : f.te;""",
"""  if (hasTime && f.tb != null && !timeBypass){   /* 41：全顯模式不遷移年份不退出 */
    const e = f.te == null ? f.tb : f.te;""", '41-4')

# 41-5) setYear 非 silent（軸上拖動/跳轉框）退出全顯；clearTimeBypass 函數聲明提升，initSlider 可用
rep("""function setYear(y, opt = {}){
  const next = Math.max(domain.min, Math.min(domain.max, Math.round(y)));""",
"""function clearTimeBypass(){   /* 41 節：用戶時間交互退出全顯（2-1 拍板） */
  if (!timeBypass) return;
  timeBypass = false;
  curPreset = null;
  markPresetActive(null);
}
function setYear(y, opt = {}){
  if (!opt.silent) clearTimeBypass();
  const next = Math.max(domain.min, Math.min(domain.max, Math.round(y)));""", '41-5')

# 41-6) 滑桿用戶回調退出全顯（noUi update 與原生 oninput 均走 silent，須在回調內清）
# 坑（R67 實證）：noUiSlider.on('update') 綁定即同步觸發一次 update（源碼 X 函數：
# "update"===t.split(".")[0] && l.forEach(...I("update",e))），綁定期間 syncing=false
# 會誤觸 clearTimeBypass 清掉剛置位的 bypass——綁定前後用既有 syncing 標志抑制，
# 用戶拖動（syncing=false）不受影響。
rep("""      sliderEl.noUiSlider.on('update', vals => {
        if (syncing) return;
        const y = Number(vals[0]);
        if (Number.isFinite(y)) setYear(y, {silent:true});
      });""",
"""      syncing = true;   /* 41：抑制 on('update') 綁定即觸發（誤清 bypass） */
      sliderEl.noUiSlider.on('update', vals => {
        if (syncing) return;
        clearTimeBypass();   /* 41：用戶拖動退出全顯 */
        const y = Number(vals[0]);
        if (Number.isFinite(y)) setYear(y, {silent:true});
      });
      syncing = false;""", '41-6')
rep("""  inp.oninput = () => setYear(Number(inp.value), {silent:true});""",
"""  inp.oninput = () => { clearTimeBypass(); setYear(Number(inp.value), {silent:true}); };   /* 41：用戶拖動退出全顯 */""", '41-6b')

# 41-7) 預設點擊：資料全距置 bypass，其它預設清（掛載默認高亮不改變行為——41-1 初值 false，1-2 拍板）
rep("""    domain = {...p};
    curPreset = btn.dataset.preset;
    markPresetActive(curPreset);""",
"""    domain = {...p};
    curPreset = btn.dataset.preset;
    timeBypass = (btn.dataset.preset === 'data');   /* 41：資料全距=無視時標全顯 */
    markPresetActive(curPreset);""", '41-7')

# 41-8)（R68，用戶改拍板 1-1）初始即全顯——mount hasTime 分支置 bypass（初始不再只顯最末年代元素）
rep("""    domain = {...PRESETS.data};
    curPreset = 'data';
    markPresetActive('data');""",
"""    domain = {...PRESETS.data};
    curPreset = 'data';
    timeBypass = true;   /* 41：初始即全顯（R68 改拍板） */
    markPresetActive('data');""", '41-8')

# ==================== 42 節（R69）：要素常顯名稱標籤 ====================
# 拍板 1-1 全類型（點/線/面）/ 2-1 默認關手動開 / 3-1 localStorage 持久化。
# 標籤來源復用 featName 命名啟發式（R9）+ R50 側車改名覆寫；搜索藍點 popup 與標註釘子不受影響。
# 42-1) treebar「標題」按鈕（篩選下拉之後）
rep("""          </div></span>
        </div>
        <input id="tf" type="search\"""",
"""          </div></span>
          <button id="lblbtn" class="gft" title="地圖要素常顯名稱標籤（點/線/面全類型；開關狀態記憶）">標題</button>
        </div>
        <input id="tf" type="search\"""", '42-1')

# 42-2) 標籤樣式（Leaflet tooltip 默認白底+箭頭，改深色小字無箭頭）
rep("""  .treebar .gft.off{opacity:.35;border-style:dashed;text-decoration:line-through}""",
"""  .treebar .gft.off{opacity:.35;border-style:dashed;text-decoration:line-through}
  .kmlbl{background:rgba(20,26,34,.85);color:#e6edf7;border:1px solid #3d7ef0;border-radius:4px;
    font-size:11px;line-height:1.3;padding:1px 6px;box-shadow:0 1px 4px rgba(0,0,0,.4);white-space:nowrap}
  .kmlbl::before{display:none}""", '42-2')

# 42-3) 狀態 + helper（labelNameOf 復刻 R50 側車改名覆寫；applyLabels 全量重綁用於 toggle）
rep("""function applyTime(y){""",
"""/* 42 節：要素常顯名稱標籤（permanent tooltip） */
let labelOn = false;
try { labelOn = localStorage.getItem('kmlens_label_v1') === '1'; } catch(err){}
function labelNameOf(f){
  try { const ed = (editsCur || {})[featKeyOf(f)]; if (ed && ed.name) return ed.name; } catch(err){}
  return f.name;
}
function labelBind(fg, nm){
  if (labelOn && fg && nm) fg.bindTooltip(String(nm), {permanent:true, direction:'top', className:'kmlbl', offset:[0,-6]});
  return fg;
}
function applyLabels(){
  feats.forEach(f => {
    if (!f.fg) return;
    /* 坑（R69 实证）：unbindTooltip 只清 _tooltip 引用，不关闭已 open 的 permanent
       tooltip——DOM 残留 tooltip pane（tips 累积 6→12→18）；hover 场景由 mouseout 关闭，
       permanent 必须显式 closeTooltip() 先于 unbindTooltip() */
    if (f.fg.getTooltip && f.fg.getTooltip()) { try { f.fg.closeTooltip(); } catch(err){} }
    f.fg.unbindTooltip();
    if (labelOn) labelBind(f.fg, labelNameOf(f));
  });
}
function applyTime(y){""", '42-3')

# 42-4) GeoJSON 路徑創建點綁定
rep("""    fg.bindPopup(popupHtml(nm, [p.desc, p.note].filter(Boolean).join(' · ') + propsTable(p)), {maxWidth:360, autoPan:true});""",
"""    fg.bindPopup(popupHtml(nm, [p.desc, p.note].filter(Boolean).join(' · ') + propsTable(p)), {maxWidth:360, autoPan:true});
    labelBind(fg, nm);   /* 42：常顯名稱標籤 */""", '42-4')

# 42-5) KML buildFeature 創建點綁定（_nm 已含 R50 側車覆寫）
rep("""  fg.bindPopup(popupHtml(_nm, _ds), {maxWidth:360, autoPan:true});""",
"""  fg.bindPopup(popupHtml(_nm, _ds), {maxWidth:360, autoPan:true});
  labelBind(fg, _nm);   /* 42：常顯名稱標籤 */""", '42-5')

# 42-6) 繪製要素創建點綁定
rep("""    const f = { key: 'k' + feats.length, name: it.name || ('繪製' + it.kind), desc: it.desc || '', descHtml: it.desc || '',
                tb: null, te: null, fg: fg, folder: { group: rootL, checked: true }, shown: true,
                kind: it.kind, built: true, drawn: true, drawnId: it.id };""",
"""    const f = { key: 'k' + feats.length, name: it.name || ('繪製' + it.kind), desc: it.desc || '', descHtml: it.desc || '',
                tb: null, te: null, fg: fg, folder: { group: rootL, checked: true }, shown: true,
                kind: it.kind, built: true, drawn: true, drawnId: it.id };
    labelBind(fg, f.name);   /* 42：常顯名稱標籤 */""", '42-6')

# 42-7) toggle handler + 初始渲染（gfsel 交互塊之後）
rep("""})();
gfSync();""",
"""})();
/* 42 節：標題標籤開關（默認關，localStorage 記憶 kmlens_label_v1） */
(function(){
  const lb = document.getElementById('lblbtn');
  if (!lb) return;
  lb.classList.toggle('off', !labelOn);
  if (labelOn) applyLabels();   /* 記憶為開：掛載前已建 fg 由創建點 labelBind 覆蓋；此處兜底重綁 */
  lb.addEventListener('click', () => {
    labelOn = !labelOn;
    try { localStorage.setItem('kmlens_label_v1', labelOn ? '1' : '0'); } catch(err){}
    lb.classList.toggle('off', !labelOn);
    applyLabels();
  });
})();
gfSync();""", '42-7')

# ==================== 43 節（R70）：取消「篩選」下拉，面/線/點/全顯/標題 平鋪第二行 ====================
# 拍板：桌面端特有改造——第一行 全開/全關/反選/全折/全展，第二行 面/線/點/全顯/標題（treebar2）。
# 43-1) HTML：gfwrap 下拉結構**整個 span**替換為平鋪按鈕行（3s-1 產物全文 + 42-1 lblbtn 行；R69 實證：
# 只錨尾標籤會把 span 開頭留在原地——殘留 gfsel/gfpanel 未閉合結構）
rep("""          <span id="gfwrap"><button id="gfsel" class="gft" title="按幾何類型篩選顯示（面/線/點，僅顯示過濾不改勾選；有隱藏類型時顯示 n/3 徽標）">篩選</button>
          <div id="gfpanel" hidden>
            <div class="gfr"><input type="checkbox" id="gfc-poly" checked><label for="gfc-poly">面</label></div>
            <div class="gfr"><input type="checkbox" id="gfc-line" checked><label for="gfc-line">線</label></div>
            <div class="gfr"><input type="checkbox" id="gfc-pt" checked><label for="gfc-pt">點</label></div>
            <div class="gfall" id="gfall">全部顯示</div>
          </div></span>
          <button id="lblbtn" class="gft" title="地圖要素常顯名稱標籤（點/線/面全類型；開關狀態記憶）">標題</button>
        </div>
        <input id="tf" type="search\"""",
"""        </div>
        <div class="treebar" id="treebar2">
          <button id="gfpoly" class="gft" title="顯示/隱藏全部面（多邊形）要素（僅顯示過濾，不改勾選）">面</button>
          <button id="gfline" class="gft" title="顯示/隱藏全部線要素（僅顯示過濾，不改勾選）">線</button>
          <button id="gfpt" class="gft" title="顯示/隱藏全部點要素（僅顯示過濾，不改勾選）">點</button>
          <button id="gfall" class="gft" title="面/線/點三類型全部顯示">全顯</button>
          <button id="lblbtn" class="gft" title="地圖要素常顯名稱標籤（點/線/面全類型；開關狀態記憶）">標題</button>
        </div>
        <input id="tf" type="search\"""", '43-1')

# 43-2) CSS：刪 #gfwrap/#gfsel.part/#gfpanel 下拉面板系列（42-2 的 .kmlbl 行位於其前，錨按產物順序）
rep("""  .kmlbl::before{display:none}
  #gfwrap{position:relative;display:inline-flex}
  #gfsel.gft.part{border-color:#3d7ef0;color:#79b8ff;font-weight:600}
  #gfpanel{position:fixed;z-index:9200;min-width:150px;background:#161b22;
    border:1px solid #30363d;border-radius:9px;box-shadow:0 8px 24px rgba(0,0,0,.55);padding:6px}
  #gfpanel .gfr{display:flex;align-items:center;gap:8px;padding:7px 9px;border-radius:6px;cursor:pointer;
    font-size:12.5px;color:#c9d1d9;user-select:none;-webkit-user-select:none}
  #gfpanel .gfr:hover{background:rgba(255,255,255,.06)}
  #gfpanel input[type=checkbox]{accent-color:#3d7ef0;margin:0}
  #gfpanel label{cursor:pointer}
  #gfpanel .gfall{margin-top:4px;padding:7px 9px;border-top:1px solid #30363d;font-size:12.5px;color:#79b8ff;cursor:pointer}
  #gfpanel .gfall:hover{background:rgba(255,255,255,.06)}""",
"""  .kmlbl::before{display:none}
  #treebar2{padding-top:2px}""", '43-2')

# 43-3) JS：GFK 改按鈕 id；gfSync 徽標改按鈕 off 態
rep("""const GFK = [['gfc-poly', 'polygon'], ['gfc-line', 'line'], ['gfc-pt', 'point']];
function gfSync(){
  const b = document.getElementById('gfsel');
  if (!b) return;
  const off = GFK.filter(x => !geomFilter[x[1]]).length;
  b.textContent = off ? '篩選 ' + off + '/3' : '篩選';
  b.classList.toggle('part', off > 0);
}""",
"""const GFK = [['gfpoly', 'polygon'], ['gfline', 'line'], ['gfpt', 'point']];
function gfSync(){
  GFK.forEach(x => {
    const b = document.getElementById(x[0]);
    if (b) b.classList.toggle('off', !geomFilter[x[1]]);
  });
}""", '43-3')

# 43-4) JS：checkbox onchange → 按鈕 onclick
rep("""GFK.forEach(x => {
  const cb = document.getElementById(x[0]);
  if (cb) cb.onchange = () => { geomFilter[x[1]] = cb.checked; gfApply(); };
});""",
"""GFK.forEach(x => {
  const b = document.getElementById(x[0]);
  if (b) b.onclick = () => { geomFilter[x[1]] = !geomFilter[x[1]]; gfApply(); };
});""", '43-4')

# 43-5) JS：下拉交互塊（gfsel 開合/click-away/Esc/移掛 body）刪除，gfall 改按鈕綁定
rep("""(function(){
  const sel = document.getElementById('gfsel'), pan = document.getElementById('gfpanel');
  if (!sel || !pan) return;
  document.body.appendChild(pan);
  sel.onclick = (e) => {
    e.stopPropagation();
    if (pan.hidden){ const r = sel.getBoundingClientRect(); pan.hidden = false; const w = pan.offsetWidth || 150; pan.style.left = Math.max(8, Math.min(r.left, window.innerWidth - w - 8)) + 'px'; pan.style.top = (r.bottom + 6) + 'px'; }
    else pan.hidden = true;
  };
  document.addEventListener('click', (e) => { if (!pan.hidden && !pan.contains(e.target)) pan.hidden = true; });
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape') pan.hidden = true; });
  const all = document.getElementById('gfall');
  if (all) all.onclick = () => {
    GFK.forEach(x => { geomFilter[x[1]] = true; const c = document.getElementById(x[0]); if (c) c.checked = true; });
    gfApply();
    pan.hidden = true;
  };
})();""",
"""const gfallBtn = document.getElementById('gfall');
if (gfallBtn) gfallBtn.onclick = () => { GFK.forEach(x => { geomFilter[x[1]] = true; }); gfApply(); };""", '43-5')

# ===================== 44 節（R71）：視口內常顯標籤上限 =====================
# 缺陷（用戶報告）：千級元素 KML 拖動底圖後標題消失；開標題+篩選後拖動元素和標題一起消失。
# 實證（LBLPAN 探针）：pan 後 DOM/canvas 像素層全健康（tips1000 全在、nz 隨視野變化）——
# 消失發生在渲染合成層，與 R31b WebKitGTK 3D 合成缺陷同源：千級 permanent tooltip DOM
# 掛滿 tooltipPane，拖動重柵格化時丟層。根因 R69 標籤無上限。
# 修法：moveend/applyTime 同步——僅視口內（pad 0.2）且離中心最近的前 LABEL_MAX 個開標籤，
# 其餘 closeTooltip（不清綁定，回到視口即 openTooltip 恢復）。
rep("""    f.fg.unbindTooltip();
    if (labelOn) labelBind(f.fg, labelNameOf(f));
  });
}
function applyTime(y){""",
"""    f.fg.unbindTooltip();
    if (labelOn) labelBind(f.fg, labelNameOf(f));
  });
}
/* 44 節：視口內標籤上限（WebKitGTK 千級 tooltip 合成壓力致拖動後標籤/要素丟層） */
const LABEL_MAX = 120;
function labelSync(){
  if (!labelOn || typeof map === 'undefined' || !map) return;
  const c = map.getCenter();
  const b = map.getBounds().pad(0.2);
  const cand = [];
  feats.forEach(f => {
    const fg = f.fg;
    if (!fg || !fg._map || !fg.getTooltip || !fg.getTooltip()) return;
    const ll = fg.getTooltip().getLatLng ? fg.getTooltip().getLatLng() : null;
    if (ll && b.contains(ll)){
      const dx = ll.lat - c.lat, dy = (ll.lng - c.lng) * 0.6;
      cand.push([dx*dx + dy*dy, fg]);
    }
  });
  cand.sort((x, y) => x[0] - y[0]);
  const keep = new Set();
  for (let i = 0; i < cand.length && i < LABEL_MAX; i++) keep.add(cand[i][1]);
  feats.forEach(f => {
    const fg = f.fg;
    if (!fg || !fg.getTooltip || !fg.getTooltip()) return;
    const open = fg.isTooltipOpen && fg.isTooltipOpen();
    const want = keep.has(fg);
    if (want && !open){ try { fg.openTooltip(); } catch(err){} }
    else if (!want && open){ try { fg.closeTooltip(); } catch(err){} }
  });
}
(function lbBoot(){
  if (typeof map === 'undefined' || !map){ setTimeout(lbBoot, 60); return; }
  map.on('moveend', labelSync);
})();
function applyTime(y){""", '44-1')

# 44-2) applyTime 尾部同步標籤（時間軸/類型過濾/補建後 fg 增刪會使 open 數超限或不足）
rep("""  refreshAll();
  return shown;
}""",
"""  refreshAll();
  labelSync();   /* 44：視口標籤上限同步 */
  return shown;
}""", '44-2')

# 44-3) 標題開關 handler：記憶開啟/點擊切換後都做視口同步
rep("""  lb.classList.toggle('off', !labelOn);
  if (labelOn) applyLabels();   /* 記憶為開：掛載前已建 fg 由創建點 labelBind 覆蓋；此處兜底重綁 */
  lb.addEventListener('click', () => {
    labelOn = !labelOn;
    try { localStorage.setItem('kmlens_label_v1', labelOn ? '1' : '0'); } catch(err){}
    lb.classList.toggle('off', !labelOn);
    applyLabels();
  });""",
"""  lb.classList.toggle('off', !labelOn);
  if (labelOn) applyLabels();   /* 記憶為開：掛載前已建 fg 由創建點 labelBind 覆蓋；此處兜底重綁 */
  lb.addEventListener('click', () => {
    labelOn = !labelOn;
    try { localStorage.setItem('kmlens_label_v1', labelOn ? '1' : '0'); } catch(err){}
    lb.classList.toggle('off', !labelOn);
    applyLabels();
    labelSync();   /* 44：開啟後立即收斂到視口上限 */
  });""", '44-3')

# ===== R73→R80：街景服務（45 節，桌面專屬——Android 無 setSvKeys 橋，入口不註冊）=====
# R80：百度街景整體移除（R79 拍板）；新增 Google 街景——免 Key，maps/embed?pb iframe
#（官方「分享→嵌入地圖」產品，Google 用內部 key 加載 init_embed.js 渲染；空 pano id + 坐標
# 吸附最近全景，WGS84 直傳免轉換；跨域 iframe 無法探知載入成敗，svcredit 承載提示）。
# Provider 抽象：google = iframe 免 Key（WGS84）；
# mapillary = mapillary-js v4 UMD（本地 vendor 資產，WebGL）+ Graph API 檢索最近影像（WGS84）。
# Mapillary Token 雙寫 localStorage kmlens_svkeys（同窗即時）與 KmlensHost.setSvKeys（settings.json 跨重啟），
# 宿主啟動注入 __kmlensSvKeys；右鍵兩行入口：Mapillary 街景（無 Token 先彈 Key 設置）與 Google 街景（免 Key 直開）。
# 45-1) CSS：街景面板（大模態，交互全景需要大畫幅）與 Key 設置彈框
rep("""  #proxydlg button.ghost:hover{border-color:#3d7ef0;color:#fff}""",
"""  #proxydlg button.ghost:hover{border-color:#3d7ef0;color:#fff}
  /* 45（R73）：街景面板與 Key 設置彈框 */
  #svmask{position:fixed;inset:0;z-index:10000;display:flex;align-items:center;justify-content:center;
    background:rgba(1,4,9,.72);backdrop-filter:blur(3px);-webkit-backdrop-filter:blur(3px)}
  #svmask[hidden]{display:none}
  #svdlg{width:min(920px,94vw);height:min(640px,88vh);display:flex;flex-direction:column;
    background:linear-gradient(180deg,#161b22,#11161d);border:1px solid #30363d;border-radius:14px;
    box-shadow:0 18px 50px rgba(0,0,0,.55), inset 0 1px 0 rgba(255,255,255,.04);overflow:hidden}
  #svhead{display:flex;align-items:center;gap:10px;padding:12px 14px;border-bottom:1px solid #21262d}
  #svhead h3{margin:0;font-size:15px;color:#e6edf3;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  #svlat{font-size:12px;color:#8b949e;font-weight:400}
  #svtabs{flex:1;display:flex;gap:6px;justify-content:flex-end}
  #svtabs button{background:none;border:0;color:#c9d1d9;padding:4px 8px;border-radius:6px;cursor:pointer;
    font-size:12px;font-family:inherit}
  #svtabs button:hover{background:#21262d}
  #svx{background:none;border:1px solid #30363d;border-radius:8px;color:#c9d1d9;width:30px;height:30px;
    cursor:pointer;font-size:13px;font-family:inherit;flex:none}
  #svx:hover{border-color:#f85149;color:#f85149}
  #svbody{flex:1;position:relative;background:#0d1117}
  #svcontent{position:absolute;inset:0}
  #svcontent>div{width:100%;height:100%}
  #sverr{position:absolute;left:14px;top:12px;right:14px;margin:0;font-size:13px;color:#f85149;
    background:rgba(13,17,23,.92);border:1px solid rgba(248,81,73,.4);border-radius:8px;padding:10px 12px;z-index:5}
  #sverr[hidden]{display:none}
  #svcredit{position:absolute;left:14px;bottom:10px;margin:0;font-size:11px;color:#8b949e;z-index:5}
  #svcredit[hidden]{display:none}
  /* 45（R80）：面板底部工具行——跳轉網頁版（Maps URLs API 免 Key 直開瀏覽器街景） */
  /* 45（R80）：標題欄中部「跳轉網頁版」——Maps URLs API 免 Key 直開瀏覽器街景（膠囊 ghost 樣式） */
  #svmid{flex:1;display:flex;justify-content:center;min-width:0}
  #svjump{background:rgba(240,180,69,.08);color:#c9d1d9;font-weight:600;
    border:1px solid #30363d;border-radius:999px;padding:5px 16px;font-size:12px;cursor:pointer;
    font-family:inherit;white-space:nowrap}
  #svjump:hover{border-color:#f0b445;color:#f0b445;background:rgba(240,180,69,.16)}
  #svtabs{flex:none;display:flex;gap:6px}
  #svkeymask{position:fixed;inset:0;z-index:10100;display:flex;align-items:center;justify-content:center;
    background:rgba(1,4,9,.62);backdrop-filter:blur(3px);-webkit-backdrop-filter:blur(3px)}
  #svkeymask[hidden]{display:none}
  #svkeydlg{width:min(430px,92vw);background:linear-gradient(180deg,#161b22,#11161d);
    border:1px solid #30363d;border-radius:14px;padding:18px;
    box-shadow:0 18px 50px rgba(0,0,0,.55), inset 0 1px 0 rgba(255,255,255,.04)}
  #svkeydlg h3{margin:0 0 6px;font-size:15px;color:#e6edf3}
  #svkeydlg .svhint{margin:0 0 12px;font-size:12px;color:#8b949e;line-height:1.7;white-space:pre-line}
  #svkeydlg input{width:100%;box-sizing:border-box;background:#0d1117;border:1px solid #30363d;border-radius:8px;
    color:#e6edf3;font-size:13px;padding:8px 10px;outline:none;margin-bottom:8px;font-family:inherit}
  #svkeydlg input:focus{border-color:#3d7ef0;box-shadow:0 0 0 3px rgba(61,126,240,.22)}
  #svkeyerr{margin:0 0 8px;font-size:12px;color:#f85149}
  #svkeyerr[hidden]{display:none}
  #svkeydlg .btnrow{display:flex;gap:10px}
  #svkeysave{flex:1;background:linear-gradient(180deg,#f0b445,#d29922);color:#1b1206;font-weight:600;
    border:none;border-radius:8px;padding:9px 0;font-size:13px;cursor:pointer;font-family:inherit}
  #svkeysave:hover{filter:brightness(1.06)}
  #svkeydlg button.ghost{flex:1;background:transparent;color:#c9d1d9;border:1px solid #30363d;
    border-radius:8px;padding:9px 0;font-size:13px;cursor:pointer}
  #svkeydlg button.ghost:hover{border-color:#3d7ef0;color:#fff}
  /* 45（R84）：窄屏（Android 豎屏）標題欄兩行重排——避免坐標/跳轉/tabs/關閉擠一行溢出。
     桌面寬窗口不命中 media query，維持原單行居中樣式（R80 視覺檔不受影響）。 */
  #svhead h3{min-width:0}
  @media (max-width:640px){
    #svdlg{width:96vw}
    /* 用戶參考截圖（R85）：第一行「街景坐標 + 跳轉網頁版 + 關閉」，第二行 tab 靠左 */
    #svhead{display:grid;grid-template-columns:1fr auto auto;grid-template-areas:'ttl mid x' 'tabs tabs tabs';
      gap:8px 10px;padding:10px 12px}
    #svttl{grid-area:ttl;font-size:14px}
    #svmid{grid-area:mid;justify-content:flex-end}
    #svx{grid-area:x;border-radius:50%}
    #svtabs{grid-area:tabs;justify-content:flex-start}
    #svjump{padding:5px 14px;font-size:12px}
    #svtabs button{padding:4px 7px;font-size:12px}
    #sverr{font-size:12px;left:10px;right:10px;top:8px;padding:8px 10px}
    #svcredit{font-size:10px;left:10px;bottom:8px}
  }""", '45-1')

# 45-2) 面板與 Key 設置彈框 HTML（插在 proxymask 前）
rep("""<div id="proxymask" hidden>
  <div id="proxydlg" role="dialog" aria-modal="true" aria-labelledby="proxyttl">
    <h3 id="proxyttl">使用代理</h3>""",
"""<div id="svmask" hidden>
  <div id="svdlg" role="dialog" aria-modal="true" aria-labelledby="svttl">
    <div id="svhead">
      <h3 id="svttl">街景 <span id="svlat"></span></h3>
      <div id="svmid"><button id="svjump" type="button" title="在系統瀏覽器打開此坐標的 Google 街景網頁版">跳轉網頁版</button></div>
      <div id="svtabs"></div>
      <button id="svx" title="關閉街景">✕</button>
    </div>
    <div id="svbody">
      <div id="svcontent"></div>
      <p id="sverr" hidden></p>
      <p id="svcredit" hidden></p>
    </div>
  </div>
</div>

<div id="svkeymask" hidden>
  <div id="svkeydlg" role="dialog" aria-modal="true" aria-labelledby="svkeyttl">
    <h3 id="svkeyttl">街景服務 Key</h3>
    <p class="svhint">Mapillary：mapillary.com 開發者頁註冊應用取得 Access Token。
Google 街景免 Key 直連。Token 僅存本機 settings.json，請求直連服務方；無覆蓋或無權限時面板內提示。</p>
    <input id="svmtk" type="text" placeholder="Mapillary Access Token（留空停用）" autocomplete="off" spellcheck="false">
    <p id="svkeyerr" hidden></p>
    <div class="btnrow">
      <button id="svkeysave" type="button">保存</button>
      <button id="svkeyno" type="button" class="ghost">關閉</button>
    </div>
  </div>
</div>

<div id="proxymask" hidden>
  <div id="proxydlg" role="dialog" aria-modal="true" aria-labelledby="proxyttl">
    <h3 id="proxyttl">使用代理</h3>""", '45-2')

# 45-3) 設置菜單項合併入 45-3b（必須按橋存在性門控，Android 無橋不註冊）
# 45-3b) 橋存在性門控（Android 無 setSvKeys 橋 → 設置項不註冊）
rep("""  if (typeof host.setProxy === 'function')
    items.push({ label: '使用代理…', fn: openProxy });""",
"""  if (typeof host.setProxy === 'function')
    items.push({ label: '使用代理…', fn: openProxy });
  if (typeof host.setSvKeys === 'function')
    items.push({ label: '街景服務 Key…', fn: openSvKey });""", '45-3b')

# 45-4) 右鍵坐標菜單加「街景…」入口（桌面橋存在才註冊；R23 2z + R29 3e-3 之後）
rep("""  noteRow.onclick = ev => { ev.stopPropagation(); closeCoordMenu(); openNoteDlg(lat, lng); };
  menu.appendChild(noteRow);
  mask.addEventListener('click', closeCoordMenu);""",
"""  noteRow.onclick = ev => { ev.stopPropagation(); closeCoordMenu(); openNoteDlg(lat, lng); };
  menu.appendChild(noteRow);
  /* 45（R80）：街景入口兩行——Mapillary 街景 / Google 街景（桌面專屬——宿主橋存在才註冊） */
  if (window.KmlensHost && typeof KmlensHost.setSvKeys === 'function'){
    ['Mapillary 街景|mly', 'Google 街景|google'].forEach(function(item){
      var parts = item.split('|');
      var svRow = document.createElement('button');
      svRow.textContent = parts[0];
      svRow.style.cssText = 'display:block;width:100%;text-align:left;background:none;border:0;color:#8ec2f2;'+
        'padding:6px 8px;border-radius:6px;cursor:pointer;font-size:12px;font-family:inherit';
      svRow.onmouseenter = () => { svRow.style.background = '#21262d'; svRow.style.color = '#fff'; };
      svRow.onmouseleave = () => { svRow.style.background = 'none'; svRow.style.color = '#8ec2f2'; };
      svRow.onclick = ev => { ev.stopPropagation(); closeCoordMenu(); openStreetView(lat, lng, parts[1]); };
      menu.appendChild(svRow);
    });
  }
  mask.addEventListener('click', closeCoordMenu);""", '45-4')

# 45-4b) 菜單高度估計補行（R29 標註行 130→170，R73 街景行 170→205，R80 街景兩行 205→240，鏈上直接 170→240）
rep("  const mw = 220, mh = 170;",
    "  const mw = 220, mh = 240;", '45-4b')

# 45-5) 45 節主 JS（轉換/loader/provider/面板/Key 彈框；錨 40a-2 尾）
rep("""  ro.observe(m);
})();

</script>
</body>""",
"""  ro.observe(m);
})();

/* ===================== 45. 街景服務（R73→R80，桌面專屬） ===================== */
/* R80：百度移除，Google 街景免 Key iframe（maps/embed?pb 空pano 坐標吸附）+ Mapillary。
   Mapillary Token 由宿主注入 __kmlensSvKeys（settings.json 跨重啟），設置菜單與右鍵入口均按橋存在性門控；
   保存雙寫 localStorage（kmlens_svkeys）與 KmlensHost.setSvKeys。 */
function svKeysGet(){
  /* R75 修保留：注入鍵為空（未配置）時必須回退 localStorage——空對象 truthy 會遮蔽本地持久值 */
  try {
    var lk = JSON.parse(localStorage.getItem('kmlens_svkeys') || '{}') || {};
    var im = (window.__kmlensSvKeys && typeof window.__kmlensSvKeys === 'object') ? (window.__kmlensSvKeys.mapillary || '') : '';
    if (im) return { mapillary: im };
    return { mapillary: lk.mapillary || '' };
  } catch(e){ return { mapillary: '' }; }
}
/* 45-2：腳本惰性載入器——readyCheck 命中（全局已存在，探针樁亦走此路）則零網絡直返 */
function loadSvScript(src, readyCheck, cb){
  if (readyCheck && readyCheck()) { cb(null); return; }
  var s = document.createElement('script');
  var done = false;
  var to = setTimeout(function(){ if (!done){ done = true; cb(new Error('腳本載入超時（15s）')); } }, 15000);
  s.onload = function(){ if (!done){ done = true; clearTimeout(to); cb(null); } };
  s.onerror = function(){ if (!done){ done = true; clearTimeout(to); cb(new Error('腳本載入失敗（網絡或地址無效）')); } };
  s.src = src;
  document.head.appendChild(s);
}
var svCur = null, svMly = null, svTab = null;
function svContentReset(){
  var c = document.getElementById('svcontent');
  if (c) c.innerHTML = '';
  try { if (svMly && typeof svMly.remove === 'function') svMly.remove(); } catch(e){}
  svMly = null;
  var er = document.getElementById('sverr');
  if (er) er.hidden = true;
  var cr = document.getElementById('svcredit');
  if (cr) cr.hidden = true;
}
function svTabMark(k){
  var tabs = document.getElementById('svtabs');
  if (!tabs) return;
  for (var i = 0; i < tabs.children.length; i++){
    var on = tabs.children[i].id === 'svtab-' + k;
    tabs.children[i].style.color = on ? '#f0b445' : '#c9d1d9';
    tabs.children[i].style.fontWeight = on ? '600' : '400';
  }
}
function svSwitch(k, keys){
  svTab = k;
  svContentReset();
  svTabMark(k);
  var c = document.getElementById('svcontent');
  var box = document.createElement('div');
  box.id = 'svbox';
  c.appendChild(box);
  var done = function(err, info){
    if (err){
      var er = document.getElementById('sverr');
      er.textContent = '街景載入失敗：' + (err.message || err);
      er.hidden = false;
    } else if (info && info.credit){
      var cr = document.getElementById('svcredit');
      cr.textContent = info.credit;
      cr.hidden = false;
    }
  };
  if (k === 'google') svOpenGoogle(box, svCur.lat, svCur.lng, done);
  else svOpenMly(box, svCur.lat, svCur.lng, keys.mapillary, done);
}
function openStreetView(lat, lng, pre){
  /* 桌面專屬門控：宿主橋不存在（Android）直接返回 */
  if (!(window.KmlensHost && typeof KmlensHost.setSvKeys === 'function')) return;
  var keys = svKeysGet();
  if (pre === 'mly' && !keys.mapillary){
    STATUS('Mapillary 未配置 Token——請在「設置 → 街景服務 Key…」填入');
    openSvKey();
    return;
  }
  svCur = { lat: lat, lng: lng };
  document.getElementById('svlat').textContent = '(' + lat.toFixed(6) + ', ' + lng.toFixed(6) + ')';
  /* R80：tab 序 = 入口 provider 優先；Mapillary 無 Token 時不出 tab */
  var av = pre === 'mly' ? ['mly', 'google'] : ['google', 'mly'];
  if (!keys.mapillary) av = ['google'];
  var tabs = document.getElementById('svtabs');
  tabs.innerHTML = '';
  av.forEach(function(k){
    var b = document.createElement('button');
    b.id = 'svtab-' + k;
    b.textContent = (k === 'mly' ? 'Mapillary' : 'Google 街景');
    b.onclick = function(){ svSwitch(k, keys); };
    tabs.appendChild(b);
  });
  document.getElementById('svmask').hidden = false;
  svSwitch(av[0], keys);
}
function svClose(){
  document.getElementById('svmask').hidden = true;
  svContentReset();
}
/* 45-3：Google 街景（R81：免 Key iframe——坐標檢索 pb 變體）。
   R80 用「pano 嵌入」格式 !6m8!1m7!1s<id>… 且 id 留空——實測該格式空 id **不觸發坐標檢索**，
   即使該點有全景也解析不到任何元數據（無地址卡片，版權欄「Image may be subject to copyright」）。
   R81 改用 output=svembed 301 重定向到的坐標檢索格式 !6m6!1m5!2m2!1d<lat>!2d<lng>!4f0!5f1，
   無頭 Firefox 對照實證：基多/時代廣場/深圳三點均能解析出地址卡片與全景作者，坐標吸附生效。
   WGS84 直傳免轉換；跨域 iframe 無法探知圖塊載入成敗，不做虚假成敗推斷（R77 教訓），
   svcredit 承載「無畫面」提示文案。 */
function svOpenGoogle(box, lat, lng, done){
  try {
    var f = document.createElement('iframe');
    f.style.cssText = 'width:100%;height:100%;border:0;display:block';
    f.setAttribute('allowfullscreen', '');
    f.src = 'https://www.google.com/maps/embed?origin=mfe&pb=!3m1!1sen!5m1!1sen!6m6!1m5!2m2!1d'
      + lat.toFixed(6) + '!2d' + lng.toFixed(6) + '!4f-0!5f1';
    box.appendChild(f);
    done(null, { credit: 'Google 街景 · 若長時間無畫面 = 該點無覆蓋或網絡不可達' });
  } catch(e) { done(e); }
}
/* 45-4：Mapillary 交互影像（本地 vendor UMD + Graph API 檢索 ±300m 最近影像） */
function svOpenMly(box, lat, lng, token, done){
  loadSvScript('./vendor/mapillary/mapillary.js',
    function(){ return typeof window.mapillary !== 'undefined' && window.mapillary.Viewer; },
    function(err){
      if (err) { done(err); return; }
      try {
        if (!document.getElementById('mlycss')){
          var l = document.createElement('link');
          l.id = 'mlycss'; l.rel = 'stylesheet'; l.href = './vendor/mapillary/mapillary.css';
          document.head.appendChild(l);
        }
        var dLat = 0.0027, dLng = 0.0033 / Math.max(Math.cos(lat * Math.PI / 180), 0.2);
        var bbox = (lng - dLng).toFixed(6) + ',' + (lat - dLat).toFixed(6) + ','
                 + (lng + dLng).toFixed(6) + ',' + (lat + dLat).toFixed(6);
        var url = 'https://graph.mapillary.com/images?access_token=' + encodeURIComponent(token)
          + '&bbox=' + bbox + '&fields=id,computed_geometry';
        fetch(url).then(function(r){ return r.json(); }).then(function(j){
          try {
            var best = null, bd2 = Infinity;
            (j.data || []).forEach(function(im){
              var g = im.computed_geometry || im.geometry;
              if (!g || !g.coordinates) return;
              var dy = g.coordinates[1] - lat;
              var dx = (g.coordinates[0] - lng) * Math.cos(lat * Math.PI / 180);
              var d2 = dy * dy + dx * dx;
              if (d2 < bd2) { bd2 = d2; best = im; }
            });
            if (!best) { done(new Error('±300 米內無 Mapillary 影像')); return; }
            svMly = new window.mapillary.Viewer({ accessToken: token, container: box, imageId: best.id });
            done(null, { credit: '影像 © Mapillary 貢獻者（CC BY-SA 4.0）' });
          } catch(e2) { done(e2); }
        }).catch(function(e){ done(e); });
      } catch(e) { done(e); }
    });
}
/* 45-5：Key 設置彈框（雙寫 localStorage + 宿主橋） */
function openSvKey(){
  document.getElementById('svmtk').value = svKeysGet().mapillary;
  document.getElementById('svkeyerr').hidden = true;
  document.getElementById('svkeymask').hidden = false;
}
function closeSvKey(){
  document.getElementById('svkeymask').hidden = true;
}
function saveSvKeys(){
  var obj = { mapillary: document.getElementById('svmtk').value.trim() };
  try { localStorage.setItem('kmlens_svkeys', JSON.stringify(obj)); } catch(e){}
  window.__kmlensSvKeys = obj;
  if (window.KmlensHost && typeof KmlensHost.setSvKeys === 'function')
    KmlensHost.setSvKeys(JSON.stringify(obj));
  closeSvKey();
  STATUS(obj.mapillary ? '街景 Key 已保存' : '街景 Key 已清空');
}
/* 45-6：跳轉網頁版（R80：Maps URLs API 免 Key——pano 模式按坐標吸附街景，系統默認瀏覽器打開） */
function svJumpWeb(){
  if (!(window.KmlensHost && typeof KmlensHost.openExternal === 'function')){
    STATUS('跳轉網頁版需桌面版宿主支持');
    return;
  }
  if (!svCur) return;
  KmlensHost.openExternal('https://www.google.com/maps/@?api=1&map_action=pano&viewpoint='
    + svCur.lat.toFixed(6) + ',' + svCur.lng.toFixed(6));
}
(function svBoot(){
  var sx = document.getElementById('svx');
  if (sx) sx.onclick = svClose;
  var jb = document.getElementById('svjump');
  if (jb) jb.onclick = svJumpWeb;
  var ks = document.getElementById('svkeysave');
  if (ks) ks.onclick = saveSvKeys;
  var kn = document.getElementById('svkeyno');
  if (kn) kn.onclick = closeSvKey;
  var sm = document.getElementById('svmask');
  if (sm) sm.addEventListener('click', function(e){ if (e.target === sm) svClose(); });
  var km = document.getElementById('svkeymask');
  if (km) km.addEventListener('click', function(e){ if (e.target === km) closeSvKey(); });
  document.addEventListener('keydown', function(e){
    if (e.key === 'Escape'){
      var a = document.getElementById('svkeymask'), b = document.getElementById('svmask');
      if (a && !a.hidden) closeSvKey();
      else if (b && !b.hidden) svClose();
    }
  });
})();

</script>
</body>""", '45-5')

# 46（R83）：Android 長按坐標菜單——獨立節，錨 45-5 尾（map 已定義）。
# Leaflet tapHold 僅 Safari mobile 生效，Android WebView 長按不觸發 contextmenu，
# 補 touch 長按（480ms）走同一 openCoordMenu；桌面鼠標不產生 touch 事件零影響。
rep("</script>\n</body>", """/* 46（R83）：Android 長按坐標菜單——Leaflet tapHold 僅 Safari mobile 生效，
   Android WebView 長按不觸發 contextmenu，此處補 touch 長按（480ms）走同一 openCoordMenu。
   桌面鼠標不產生 touch 事件，零影響；長按後 preventDefault 抑制合成 click（避免立即關菜單/開 popup）。 */
(function touchCoordMenu(){
  /* R88 修復：map 由異步 init() 賦值，本 IIFE 同步執行時 map 仍為 null；
     直接 map.getContainer() 拋 TypeError 會中斷其後全部頂層語句（含 47 節氣溫綁定 IIFE），
     致氣溫彈框 x/框外/查看詳細全部失效。改為輪詢等待 map 就緒再綁定。 */
  function bindTouch(){
    if (!(typeof map !== 'undefined' && map && typeof map.getContainer === 'function')){
      return setTimeout(bindTouch, 100);
    }
    var mapEl = map.getContainer();
    var sx = 0, sy = 0, lat = 0, lng = 0, timer = null, fired = false;
  mapEl.addEventListener('touchstart', function(e){
    if (e.touches.length !== 1) return;
    var t = e.touches[0];
    sx = t.clientX; sy = t.clientY; fired = false;
    var r = mapEl.getBoundingClientRect();
    var ll = map.containerPointToLatLng([t.clientX - r.left, t.clientY - r.top]);
    lat = ll.lat; lng = ll.lng;
    timer = setTimeout(function(){ fired = true; if (navigator.vibrate) navigator.vibrate(12); }, 480);
  }, { capture: true, passive: true });
  mapEl.addEventListener('touchmove', function(e){
    if (timer && e.touches[0] &&
        (Math.abs(e.touches[0].clientX - sx) > 12 || Math.abs(e.touches[0].clientY - sy) > 12)) {
      clearTimeout(timer); timer = null;
    }
  }, { capture: true, passive: true });
  mapEl.addEventListener('touchend', function(e){
    if (timer) { clearTimeout(timer); timer = null; }
    if (fired) {
      fired = false;
      if (e.cancelable) e.preventDefault();
      openCoordMenu(lat, lng, sx, sy);
    }
  }, { capture: true, passive: false });
    mapEl.addEventListener('touchcancel', function(){
      clearTimeout(timer); timer = null; fired = false;
    }, { capture: true, passive: true });
  }
  bindTouch();
})();
</script>
</body>""", '46')

# ===== R87：氣溫（47 節，桌面專屬——Open-Meteo 免 Key，current + 未來 3 天）=====
# 47-1) CSS：氣溫彈框——復用 svkeydlg 彈框視覺語言（漸變/圓角/陰影/ghost 膠囊按鈕）
rep("""  #svkeydlg button.ghost:hover{border-color:#3d7ef0;color:#fff}
  /* 45（R84）：窄屏（Android 豎屏）標題欄兩行重排——避免坐標/跳轉/tabs/關閉擠一行溢出。""",
"""  #svkeydlg button.ghost:hover{border-color:#3d7ef0;color:#fff}
  /* 47（R87）：氣溫彈框——復用 svkeydlg 彈框視覺語言（漸變/圓角/陰影/ghost 按鈕） */
  #wxmask{position:fixed;inset:0;z-index:10150;display:flex;align-items:center;justify-content:center;
    background:rgba(1,4,9,.62);backdrop-filter:blur(3px);-webkit-backdrop-filter:blur(3px)}
  #wxmask[hidden]{display:none}
  #wxdlg{width:min(470px,92vw);background:linear-gradient(180deg,#161b22,#11161d);
    border:1px solid #30363d;border-radius:14px;padding:18px;
    box-shadow:0 18px 50px rgba(0,0,0,.55), inset 0 1px 0 rgba(255,255,255,.04)}
  #wxhead{display:flex;align-items:center;gap:10px;margin-bottom:10px}
  #wxhead h3{margin:0;font-size:15px;color:#e6edf3;flex:1;min-width:0}
  #wxcoord{font-size:12px;color:#8b949e;font-weight:400}
  #wxjump{background:rgba(126,231,135,.08);color:#c9d1d9;border:1px solid #30363d;
    border-radius:999px;padding:5px 14px;font-size:12px;cursor:pointer;font-family:inherit;white-space:nowrap}
  #wxjump:hover{border-color:#7ee787;color:#7ee787;background:rgba(126,231,135,.16)}
  #wxx{background:none;border:1px solid #30363d;border-radius:8px;color:#c9d1d9;width:30px;height:30px;
    cursor:pointer;font-size:13px;font-family:inherit;flex:none}
  #wxx:hover{border-color:#f85149;color:#f85149}
  #wxnow{font-size:13px;color:#c9d1d9;margin:6px 0;line-height:1.8}
  #wxnow b{font-size:26px;color:#7ee787;font-weight:600;margin-right:6px}
  #wxnow small{font-size:12px;color:#8b949e}
  #wxdays{display:flex;gap:8px;margin-top:10px}
  /* 47（R88）：卡片行佈局——左圖標、右數值（日期/天氣/溫度竪排） */
  #wxdays .wxday{flex:1;min-width:0;background:#0d1117;border:1px solid #30363d;
    border-radius:8px;padding:8px 10px;font-size:12px;color:#c9d1d9;
    display:flex;align-items:center;gap:8px;text-align:left}
  /* 47（R90）：圖標放大占卡片約 1/3——flex 固定 34% 寬 + 大號 emoji */
  #wxdays .wxico{flex:0 0 34%;font-size:38px;line-height:1;display:flex;
    align-items:center;justify-content:center}
  #wxdays .wxinfo{flex:1;min-width:0}
  #wxdays .wxday b{display:block;color:#e6edf3;font-size:12px;margin-bottom:2px}
  #wxdays .wxtxt{display:block;color:#8b949e;font-size:11px;margin-bottom:2px}
  #wxdays .wxtem{display:block;color:#c9d1d9;font-size:12px}
  #wxnow .wxico{font-size:20px;vertical-align:middle;margin-right:4px}
  /* 47（R91）：Android 專屬佈局——WebView UA 含 Android 時由內核給 html 加 kmlens-and 類，
     桌面 WebKitGTK UA 不含 Android、不命中，零影響。①卡片竪排（圖標上、數據下）
     ②當前溫度圖標放大 ③體感後小字第二行（wxsub 由 desktop inline→block） */
  html.kmlens-and #wxnow .wxico{font-size:34px;vertical-align:middle;margin-right:8px}
  html.kmlens-and #wxnow .wxsub{display:block;font-size:12px}
  html.kmlens-and #wxdays .wxday{flex-direction:column;align-items:stretch;text-align:center;gap:4px}
  html.kmlens-and #wxdays .wxico{flex:none;width:100%;font-size:46px}
  html.kmlens-and #wxdays .wxinfo{flex:none;width:100%}
  #wxerr{margin:0 0 8px;font-size:12px;color:#f85149}
  #wxerr[hidden]{display:none}
  #wxcredit{margin:12px 0 0;font-size:11px;color:#8b949e}
  /* 45（R84）：窄屏（Android 豎屏）標題欄兩行重排——避免坐標/跳轉/tabs/關閉擠一行溢出。""", '47-1')

# 47-2) 氣溫彈框 HTML（插在 proxymask 前，與街景/Key 彈框同層級）
rep("""<div id="proxymask" hidden>
  <div id="proxydlg" role="dialog" aria-modal="true" aria-labelledby="proxyttl">""",
"""<div id="wxmask" hidden>
  <div id="wxdlg" role="dialog" aria-modal="true" aria-labelledby="wxttl">
    <div id="wxhead">
      <h3 id="wxttl">氣溫 <span id="wxcoord"></span></h3>
      <button id="wxjump" type="button" title="在系統瀏覽器打開 Windy 天氣詳情">查看詳細</button>
      <button id="wxx" title="關閉氣溫">✕</button>
    </div>
    <p id="wxerr" hidden></p>
    <div id="wxnow">載入中…</div>
    <div id="wxdays"></div>
    <p id="wxcredit">氣象數據 © Open-Meteo · CC BY 4.0</p>
  </div>
</div>

<div id="proxymask" hidden>
  <div id="proxydlg" role="dialog" aria-modal="true" aria-labelledby="proxyttl">""", '47-2')

# 47-3) 右鍵坐標菜單加「查看氣溫」行（桌面橋 openExternal 存在才註冊；Android 無橋零副作用）
rep("""  menu.appendChild(noteRow);
  /* 45（R80）：街景入口兩行——Mapillary 街景 / Google 街景（桌面專屬——宿主橋存在才註冊） */""",
"""  menu.appendChild(noteRow);
  /* 47（R90）：氣溫入口上移到新增標註下、街景之前（桌面橋 openExternal 存在才註冊） */
  if (window.KmlensHost && typeof KmlensHost.openExternal === 'function'){
    var wxRow = document.createElement('button');
    wxRow.textContent = '查看氣溫';
    wxRow.style.cssText = 'display:block;width:100%;text-align:left;background:none;border:0;color:#7ee787;'+
      'padding:6px 8px;border-radius:6px;cursor:pointer;font-size:12px;font-family:inherit';
    wxRow.onmouseenter = () => { wxRow.style.background = '#21262d'; wxRow.style.color = '#fff'; };
    wxRow.onmouseleave = () => { wxRow.style.background = 'none'; wxRow.style.color = '#7ee787'; };
    wxRow.onclick = ev => { ev.stopPropagation(); closeCoordMenu(); wxOpen(lat, lng); };
    menu.appendChild(wxRow);
  }
  /* 45（R80）：街景入口兩行——Mapillary 街景 / Google 街景（桌面專屬——宿主橋存在才註冊） */""", '47-3')

# 47-4) 菜單高度估計補行（R87 氣溫行 240→275）
rep("  const mw = 220, mh = 240;", "  const mw = 220, mh = 275;", '47-4')

# 47-5) 氣溫主 JS（錨 46 節尾——map 已定義）
rep("</script>\n</body>", """/* ===================== 47. 氣溫（R87，桌面專屬——Open-Meteo 免 Key） ===================== */
/* Open-Meteo Forecast API：current（約 15 分鐘更新，模型值）+ daily（未來 3 天最高/最低），
   CC BY 4.0 數據署名在彈框底部；跨域 CORS 原生支持，桌面代理全局生效（apply_proxy）。 */
var wxCur = null;
function wxCode(c){
  var m = {0:'晴',1:'大致晴',2:'局部多雲',3:'陰',45:'霧',48:'霧凇',51:'細雨',53:'細雨',55:'細雨',
    56:'凍雨',57:'凍雨',61:'小雨',63:'中雨',65:'大雨',66:'凍雨',67:'凍雨',71:'小雪',73:'中雪',75:'大雪',
    77:'米雪',80:'陣雨',81:'陣雨',82:'強陣雨',85:'陣雪',86:'陣雪',95:'雷暴',96:'雷暴伴冰雹',99:'雷暴伴冰雹'};
  return m[c] !== undefined ? m[c] : ('代碼' + c);
}
/* WMO 天氣代碼 → emoji 圖像（離線可用，無外部資源；與 wxCode 文案一一對應） */
function wxIcon(c){
  var m = {0:'☀️',1:'🌤️',2:'⛅',3:'☁️',45:'🌫️',48:'🌫️',51:'🌦️',53:'🌦️',55:'🌦️',
    56:'🌧️',57:'🌧️',61:'🌧️',63:'🌧️',65:'🌧️',66:'🌧️',67:'🌧️',71:'🌨️',73:'🌨️',75:'🌨️',
    77:'🌨️',80:'🌦️',81:'🌦️',82:'🌧️',85:'🌨️',86:'🌨️',95:'⛈️',96:'⛈️',99:'⛈️'};
  return m[c] || '🌡️';
}
function wxClose(){ var m = document.getElementById('wxmask'); if (m) m.hidden = true; }
function wxJump(){
  if (!wxCur) return;
  if (!(window.KmlensHost && typeof KmlensHost.openExternal === 'function')){
    STATUS('跳轉詳情需桌面版宿主支持'); return;
  }
  /* R89：跳 Windy 坐標詳情頁——open-meteo.com 首頁不認 lat/lon 參數（只顯示寫死示例），
     Windy 支持 /<lat>/<lon> 直達該點天氣詳情（圖形化預報/逐時/多圖層）。 */
  var la = wxCur.lat.toFixed(4), lo = wxCur.lng.toFixed(4);
  KmlensHost.openExternal('https://www.windy.com/' + la + '/' + lo + '?' + la + ',' + lo + ',8');
}
/* 47（R91）：Android 端識別——WebView UA 含 Android、桌面 WebKitGTK 不含；
   加 html.kmlens-and 類啟用 Android 專屬天氣佈局（47-1 CSS 覆蓋塊）。 */
if (/Android/i.test(navigator.userAgent)) document.documentElement.classList.add('kmlens-and');
function wxOpen(lat, lng){
  if (!(window.KmlensHost && typeof KmlensHost.openExternal === 'function')) return;
  var mask = document.getElementById('wxmask');
  if (!mask) return;
  wxCur = { lat: lat, lng: lng };
  document.getElementById('wxcoord').textContent = lat.toFixed(4) + ', ' + lng.toFixed(4);
  var er = document.getElementById('wxerr'); er.hidden = true; er.textContent = '';
  document.getElementById('wxnow').textContent = '載入中…';
  document.getElementById('wxdays').innerHTML = '';
  mask.hidden = false;
  var url = 'https://api.open-meteo.com/v1/forecast?latitude=' + lat.toFixed(4)
    + '&longitude=' + lng.toFixed(4)
    + '&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m'
    + '&daily=weather_code,temperature_2m_max,temperature_2m_min'
    + '&forecast_days=3&timezone=auto';
  fetch(url).then(function(r){
    if (!r.ok) throw new Error('HTTP ' + r.status);
    return r.json();
  }).then(function(j){
    var c = j.current || {}, d = j.daily || {};
    var now = document.getElementById('wxnow');
    if (typeof c.temperature_2m === 'number'){
      now.innerHTML = '<span class="wxico">' + wxIcon(c.weather_code) + '</span><b>' + c.temperature_2m + '°C</b> <small>' + wxCode(c.weather_code)
        + ' · 體感 ' + c.apparent_temperature + '°C<span class="wxsub"> · 濕度 ' + c.relative_humidity_2m
        + '% · 風速 ' + c.wind_speed_10m + ' km/h · ' + String(c.time || '').slice(11,16) + '</span></small>';
    } else {
      now.textContent = '暫無氣象數據';
    }
    var box = document.getElementById('wxdays');
    (d.time || []).slice(0, 3).forEach(function(day, i){
      var row = document.createElement('div');
      row.className = 'wxday';
      var code = d.weather_code && d.weather_code[i];
      row.innerHTML = '<span class="wxico">' + wxIcon(code) + '</span>'
        + '<span class="wxinfo"><b>' + day.slice(5) + '</b>'
        + '<span class="wxtxt">' + wxCode(code) + '</span>'
        + '<span class="wxtem">' + Math.round(d.temperature_2m_max[i]) + '° / '
        + Math.round(d.temperature_2m_min[i]) + '°</span></span>';
      box.appendChild(row);
    });
    window.__kmlensWxDone = true;
  }).catch(function(e){
    document.getElementById('wxnow').textContent = '載入失敗';
    var er2 = document.getElementById('wxerr');
    er2.textContent = '網絡不可達或服務不可用——可點「查看詳細」在瀏覽器查看';
    er2.hidden = false;
    window.__kmlensWxDone = true;
  });
}
(function(){
  var m = document.getElementById('wxmask'); if (!m) return;
  document.getElementById('wxx').onclick = wxClose;
  document.getElementById('wxjump').onclick = wxJump;
  m.addEventListener('click', function(e){ if (e.target === m) wxClose(); });
  /* 47（R88）：ESC 關閉氣溫彈框（街景/Key 彈框優先——同 svBoot 語義） */
  document.addEventListener('keydown', function(e){
    if (e.key === 'Escape'){
      var a = document.getElementById('svkeymask'), b = document.getElementById('svmask');
      if (a && !a.hidden) return;
      if (b && !b.hidden) return;
      var w = document.getElementById('wxmask');
      if (w && !w.hidden) wxClose();
    }
  });
})();
</script>
</body>""", '47-5')

# ==================== R92：48/49 節——多 KML 疊加（桌面先行，單 canvas） ====================
# 拍板：開關式追加（apecolla 風格，2-1）＋保留單 canvas（3-1）＋圖層面板僅顯隱/移除（4-2）
#       ＋docKey 不改、疊加檔案共用一套標註/摺疊（5-2）＋Android 不對齊（共享內核自然生效，無專門適配）
# 48-1) CSS：treebar2 疊加/圖層按鈕 on 態 + 圖層管理面板（復用 svkeydlg 視覺語言）
rep("  #treebar2{padding-top:2px}",
"""  #treebar2{padding-top:2px}
  .treebar .gft.on{border-color:#3d7ef0;color:#79b8ff;font-weight:600;background:rgba(61,126,240,.12)}
  #ovlpanel{position:fixed;z-index:9180;right:14px;top:52px;min-width:210px;max-width:300px;
    background:#161b22;border:1px solid #30363d;border-radius:9px;box-shadow:0 8px 24px rgba(0,0,0,.55);padding:8px}
  #ovlpanel[hidden]{display:none}
  #ovlpanel .ovlh{display:flex;align-items:center;gap:8px;margin-bottom:6px;font-size:12.5px;color:#e6edf3}
  #ovlpanel .ovlh b{flex:1}
  #ovlpanel .ovlh button{background:none;border:none;color:#8b949e;cursor:pointer;font-size:14px;font-family:inherit}
  #ovlpanel .ovlrow{display:flex;align-items:center;gap:6px;padding:6px 4px;border-radius:6px;font-size:12px;color:#c9d1d9}
  #ovlpanel .ovlrow:hover{background:rgba(255,255,255,.06)}
  #ovlpanel .ovlrow .ovleye,#ovlpanel .ovlrow .ovlrm{background:none;border:1px solid #30363d;border-radius:6px;
    color:#9aa4b2;cursor:pointer;font-size:11px;padding:1px 6px;font-family:inherit;flex:none}
  #ovlpanel .ovlrow .ovleye.off{opacity:.4}
  #ovlpanel .ovlrow .ovlrm:hover{border-color:#f85149;color:#f85149}
  #ovlpanel .ovlnm{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  #ovlpanel .ovlempty{font-size:12px;color:#8b949e;padding:8px 4px}""", '48-1')

# 48-2) treebar2 追加「疊加」開關 + 「圖層」面板按鈕（錨 43-1 的 lblbtn 尾 + </div>）
rep("""          <button id="lblbtn" class="gft" title="地圖要素常顯名稱標籤（點/線/面全類型；開關狀態記憶）">標題</button>
        </div>""",
"""          <button id="lblbtn" class="gft" title="地圖要素常顯名稱標籤（點/線/面全類型；開關狀態記憶）">標題</button>
          <button id="lyrbtn" class="gft" title="圖層管理：疊加圖層的顯隱與移除">圖層</button>
        </div>""", '48-2')

# 48-2b) 疊加開關移至底欄 #bar：錨 count 尾插、attr 前——「最近」按鈕運行時 insertBefore(attr)，
#        最終排序 …count, ⧉, 最近, attr（⧉ 緊挨「最近」，對齊 apecolla recentbtn/tool-overlap 相鄰佈局）；
#        不帶 gft 類——on 態走 #bar button.on 既有規則
rep("""  <span id="count">—</span>""",
"""  <span id="count">—</span>
  <button id="ovlbtn" title="疊加圖層：開啟後載入新 KML 保留已有圖層（開關狀態記憶）">⧉</button>""", '48-2b')

# 48-3) 圖層面板 HTML（插在 proxymask 前，與氣溫/街景/Key 彈框同層級）
rep("""<div id="proxymask" hidden>
  <div id="proxydlg" role="dialog" aria-modal="true" aria-labelledby="proxyttl">""",
"""<div id="ovlpanel" hidden>
  <div class="ovlh"><b>疊加圖層</b><button id="ovlx" title="關閉">✕</button></div>
  <div id="ovllist"></div>
</div>

<div id="proxymask" hidden>
  <div id="proxydlg" role="dialog" aria-modal="true" aria-labelledby="proxyttl">""", '48-3')

# 48-4) __onKmlensFile 喂入分支：疊加開且已有文檔 → push + ovlRemountAll；否則清空並常規掛載
rep("""    const parsed = parseData(text, name);
    mount(parsed);
    toggleSide(true);""",
"""    const parsed = parseData(text, name);
    if (ovlOn && window.__ovlDocs && window.__ovlDocs.length){
      window.__ovlDocs.push({name: name, text: text, checked: true});
      ovlRemountAll();
    } else {
      window.__ovlDocs = [{name: name, text: text, checked: true}];
      mount(parsed);
    }
    toggleSide(true);""", '48-4')

# 48-5) __onKmlensMulti（QGZ 工程）喂入分支：同樣接入疊加註冊表
rep("    mountDocs(ds, projName || (ds.length === 1 ? ds[0].root.name : '工程'));",
"""    if (ovlOn && window.__ovlDocs && window.__ovlDocs.length){
      docs.forEach(function(d){ window.__ovlDocs.push({name: d.name, text: d.text, checked: d.checked !== false}); });
      ovlRemountAll();
    } else {
      window.__ovlDocs = docs.map(function(d){ return {name: d.name, text: d.text, checked: d.checked !== false}; });
      mountDocs(ds, projName || (ds.length === 1 ? ds[0].root.name : '工程'));
    }""", '48-5')

# 49) 主 JS（錨尾 </script></body>——47 節之後追加；map/root 為 init 異步產物，僅在函數內引用）
rep("</script>\n</body>", """/* ===================== 48/49. 多 KML 疊加（R92，開關式 + 圖層面板） ===================== */
/* apecolla 風格開關：開時載入新 KML 保留已有圖層；關時常規取代。單 canvas（preferCanvas）天然
   規避 apecolla 多 pane 的事件攔截，故不為每檔建 pane/renderer，無逐檔透明度（3-1 拍板）。
   側車 docKey 保持單鍵（5-2 拍板）：疊加檔案共用一套標註/摺疊/繪製。 */
var OVL_KEY = 'kmlens_overlay_v1';
var ovlOn = false;
try { ovlOn = localStorage.getItem(OVL_KEY) === '1'; } catch(e){}
window.__ovlDocs = [];   /* [{name, text, checked}]——註冊表，追加/顯隱/移除的唯一權威 */

/* 全量重建：把註冊表逐檔 parseData 後交 mountDocs 一次性合併掛載（虛擬根 + 一次建樹/時間軸/fitAll）。
   checked=false 的文檔經 d.root.checked → f.folder.checked 語義天然跳過建層（R30）。 */
function ovlRemountAll(){
  var ds = window.__ovlDocs.map(function(d){
    var p = parseData(d.text, d.name);   /* 注意：不寫 __kmlensLastFeed 之外的全域 */
    return {root: p.root, feats: p.feats, hasTime: p.hasTime, checked: d.checked !== false};
  });
  if (!ds.length){ clearAll(); setName('—'); return; }
  mountDocs(ds, (window.__ovlDocs[0] && window.__ovlDocs[0].name) || '疊加');
}

/* 顯隱（4-2）：只切該文檔頂層節點 checked + syncFolders，不重建其它文獻；
   單文檔時頂層就是 root（無虛擬根），需直接 add/remove root.group。 */
function ovlSetVisible(i, on){
  var d = window.__ovlDocs[i]; if (!d) return;
  d.checked = on;
  var n = (window.__ovlDocs.length === 1) ? root : (root && root.children ? root.children[i] : null);
  if (n){
    n.checked = on;
    if (n === root){
      if (map){ if (on){ if (!map.hasLayer(n.group)) map.addLayer(n.group); buildCheckedFolders(); }
                else { map.removeLayer(n.group); } }
    } else { syncFolders(); if (on) buildCheckedFolders(); }
    refreshTree(); refreshAll();
  }
  ovlPanelRender();
}
function ovlRemove(i){
  if (i < 0 || i >= window.__ovlDocs.length) return;
  window.__ovlDocs.splice(i, 1);
  if (!window.__ovlDocs.length){ clearAll(); setName('—'); }
  else ovlRemountAll();
  ovlPanelRender();
}
function ovlPanelRender(){
  var box = document.getElementById('ovllist'); if (!box) return;
  box.innerHTML = '';
  if (!window.__ovlDocs.length){ box.innerHTML = '<div class="ovlempty">尚無疊加圖層</div>'; return; }
  window.__ovlDocs.forEach(function(d, i){
    var row = document.createElement('div'); row.className = 'ovlrow';
    var eye = document.createElement('button');
    eye.className = 'ovleye' + (d.checked === false ? ' off' : '');
    eye.textContent = d.checked === false ? '🚫' : '👁'; eye.title = '顯示/隱藏此圖層';
    eye.onclick = function(ev){ ev.stopPropagation(); ovlSetVisible(i, d.checked === false); };
    var nm = document.createElement('span'); nm.className = 'ovlnm'; nm.textContent = d.name; nm.title = d.name;
    var x = document.createElement('button'); x.className = 'ovlrm'; x.textContent = '✕'; x.title = '移除此圖層';
    x.onclick = function(ev){ ev.stopPropagation(); ovlRemove(i); };
    row.appendChild(eye); row.appendChild(nm); row.appendChild(x);
    box.appendChild(row);
  });
}
function ovlSyncBtn(){
  var b = document.getElementById('ovlbtn'); if (!b) return;
  b.classList.toggle('on', ovlOn);
  b.title = ovlOn ? '疊加圖層：已開啟——載入新 KML 保留已有圖層（點擊關閉）'
                  : '疊加圖層：已關閉——載入新 KML 取代舊圖層（點擊開啟）';
}
(function ovlBoot(){
  ovlSyncBtn();
  var ob = document.getElementById('ovlbtn');
  if (ob) ob.addEventListener('click', function(){
    ovlOn = !ovlOn;
    try { localStorage.setItem(OVL_KEY, ovlOn ? '1' : '0'); } catch(e){}
    ovlSyncBtn();
    STATUS(ovlOn ? '疊加圖層已開啟：載入新檔保留已有圖層' : '疊加圖層已關閉：載入新檔將取代舊圖層');
  });
  var lb = document.getElementById('lyrbtn'), p = document.getElementById('ovlpanel');
  if (lb) lb.addEventListener('click', function(){ p.hidden = !p.hidden; if (!p.hidden) ovlPanelRender(); });
  var x = document.getElementById('ovlx');
  if (x) x.addEventListener('click', function(){ p.hidden = true; });
})();
</script>
</body>""", '49')

# R43（3n）断言：解析器不得改写全局 feats/nodes——裸 `feats = [];` 全文僅剩
# clearAll 與 3o mountDocs 兩處（R44 起為 2）
bare_feats = re.findall(r'^\s*feats = \[\];', t, re.M)
if len(bare_feats) != 2:
    raise SystemExit('3n/3o：全局 feats 裸赋值应为 2 处（clearAll+mountDocs），实际 %d' % len(bare_feats))
if 'function mountDocs' not in t:
    raise SystemExit('3o：mountDocs 定義缺失')
if '__onKmlensMulti' not in t:
    raise SystemExit('3o：__onKmlensMulti 定義缺失')
if not re.search(r'function mount\(parsed\)\{\s*\n\s*/\* 3o：薄殼', t):
    raise SystemExit('3o：mount 未改為薄殼')
if re.search(r'nodes\.push\(n\);\s*\n\s*return n;', t):
    raise SystemExit('3n：newNode 仍在推全局 nodes')
if 'function collectTreeNodes' not in t:
    raise SystemExit('3n：collectTreeNodes 定义缺失')
leftover = re.findall(r"https://(?:unpkg\.com|cdn\.jsdelivr\.net|cdnjs\.cloudflare\.com)/[^'\"]*\.(?:js|css)", t)
if leftover:
    raise SystemExit('仍有 %d 处 CDN js/css 引用未替换' % len(leftover))
for pat in [r'\./leaflet/leaflet\.js', r'data/sample\.kml', r'__onKmlensFile',
            r'recentsbtn', r'KmlensHost\.pickFile', r'KmlensHost\.clearRecents',
            r"'name_ch'"]:
    if not re.search(pat, t): raise SystemExit('替换未生效或桥接补丁缺失: ' + pat)
missing = [m for m in ['buildCheckedFolders','buildNodeFeats','placemarkKind','turf\\.min\\.js','shp\\.min\\.js',
                       'loadZipShapefile','startReplay','playbtn','getCenter\\(\\), z,']
           if not re.search(m, t)]
if missing: raise SystemExit('R3 懒渲染/回放补丁缺失: ' + ', '.join(missing))
# R30：折叠不再隐藏要素——旧条件必须清零，新语义四处落位
if re.search(r'n\.open && n\.checked', t): raise SystemExit('R30 旧折叠隐藏条件残留（n.open && n.checked）')
if 'buildOpenFolders' in t: raise SystemExit('R30 buildOpenFolders 未更名为 buildCheckedFolders')
if re.search(r'f\.folder\.open\)\{', t): raise SystemExit('R30 applyTime 折叠隐藏残留（f.folder.open）')
if not re.search(r'f\.folder\.checked\)\{[\s\S]*?buildFeature\(f\);', t): raise SystemExit('R30 applyTime 可见性修正缺失')
if not re.search(r'if \(cb\.checked\) buildNodeFeats\(n\);', t): raise SystemExit('R30 勾选补建缺失')
if not re.search(r"buildFeature\(f\); \}\);   /\* R30：補建未構建要素 \*/", t): raise SystemExit('R30 反选补建缺失')
# R32：標註側車 JSON——內存權威列表、側車優先恢復、宿主 saveNotes 橋必須齊全
missing32 = [m for m in [r'let notesCur = null', r'notesCur = arr\.slice\(\);',
                         r'notesCur === null \? noteListOf\(docKey\) : notesCur',
                         r'notesCur = arr;',
                         r"Array\.isArray\(window\.__kmlensSidecarNotes\)",
                         r'KmlensHost\.saveNotes\(JSON\.stringify\(\{ version: 1, doc: docKey, notes: arr \}\)\)']
             if not re.search(m, t)]
if missing32: raise SystemExit('R32 標註側車補丁缺失: ' + ', '.join(missing32))
if re.search(r"const arr = noteListOf\(docKey\);\s*\n\s*arr\.push\(n\);", t):
    raise SystemExit('R32：notesave 仍按 localStorage 舊路徑保存（側車恢復後會覆蓋丟數據）')
# R33：側車權威化 + 刪除標註——hostFed 門控、空數組權威、🗑 按鈕與 deleteNote 委託必須齊全
missing33 = [m for m in [r'window\.__kmlensHostFed\)',
                         r'Array\.isArray\(window\.__kmlensSidecarLast\)',
                         r'window\.__kmlensSidecarLast = arr;',
                         r'function deleteNote\(id\)',
                         r'notesCur\.splice\(i, 1\);',
                         r"l\.options\.noteId === id",
                         r'data-knid="\' \+ esc\(n\.id',
                         r"e\.target\.closest\('\.kdel'\)"]
             if not re.search(m, t)]
if missing33: raise SystemExit('R33 側車權威化/刪除標註補丁缺失: ' + ', '.join(missing33))
if re.search(r'noteId: n\.id', t) is None: raise SystemExit('R33：noteMarker 缺 noteId option')
# R31/R31b：旋转/伪3D——插件加载、map 选项、🧭 按钮、31 节接线必须齐全
missing31 = [m for m in ['rotate/leaflet-rotate\\.js', r"rotate:true, bearing:0, pitch:0, rotateControl:false, pitchDrag:false, shiftKeyRotate:false",
                         r'id="northbtn"', r'resetNorthPitch', r'正北復位與姿態',
                         r'__kmlensShiftDown', r'#zoombox button\.off']
             if not re.search(m, t)]
if missing31: raise SystemExit('R31 旋转/伪3D 补丁缺失: ' + ', '.join(missing31))
if re.search(r'pitchDrag:true|shiftKeyRotate:true', t): raise SystemExit('R31b：插件 pitch/Shift 滾輪未關閉（3D 缺陷+GTK 軸向問題，自管）')
# R34：左列圖標/WMS/MBTiles/雙指旋轉——UI、對話框、入口函數、手勢必須齊全
missing34 = [m for m in [r'id="leftbar"', r'id="wmsbtn"', r'id="mbtbtn"', r'id="wmsmask"',
                         r'__kmlensMbtiles', r'L\.tileLayer\.wms',
                         r'#leftbar\{position:absolute;left:10px;top:50%',
                         r'32\. WMS 圖層與 MBTiles', r'33\. 觸屏雙指旋轉',
                         r'__kmlensHostFed = true']
             if not re.search(m, t)]
if missing34: raise SystemExit('R34 左列/WMS/MBTiles/旋轉補丁缺失: ' + ', '.join(missing34))

# R35：edge-to-edge insets 補償（樁+接管各一份，CSS 補償規則齊備）
missing35 = [m for m in [r'__kmlensSetInset', r'__kmlensSetInsetArgs', r'kmlens-edge',
                         r'--kmlens-top', r'--kmlens-bottom',
                         r'html\.kmlens-edge #side\{top:calc\(12px',
                         r'html\.kmlens-edge #zoombox\{top:calc\(12px',
                         r'html\.kmlens-edge #bmwrap\{top:calc\(12px',
                         r'html\.kmlens-edge #leftbar\{top:calc\(50%',
                         r'html\.kmlens-edge body\{padding-bottom'] if re.search(m, t) is None]
if missing35: raise SystemExit('R35/R36 edge-to-edge 補丁缺失: ' + ', '.join(missing35))
if re.search(r'html\.kmlens-edge \.sidehd\{padding-top', t):
    raise SystemExit('R36：側欄標頭 padding-top 補償應已移除（側欄改為整體避讓狀態欄）')
if re.search(r'html\.kmlens-edge #attr\{', t):
    raise SystemExit('R38：#attr 不應有 edge 專用 CSS（右下內聯沿用桌面樣式，文本由 JS 精簡）')

# R38：Android 版權精簡——trim 代碼恰一份、R36 獨佔行 CSS 已移除、桌面長版權 HTML 原樣
if len(re.findall(r"R38.*?Android 版權精簡", t, re.S)) != 1:
    raise SystemExit('R38：#attr 版權精簡代碼應恰一份')
if len(re.findall(r'Source: Esri, Maxar', t)) != 2:
    raise SystemExit('R38：桌面長版權應原樣保留（恰兩份：#attr HTML + ESRI_ATTR_HTML 常量）')

# R39：「年份 xxxx」重複文本應已移除（#year 元素與 setYear 更新行），跳轉框保留
if re.search(r'id="year"', t) or re.search(r"\$\('year'\)", t) or re.search(r"<b id=.year.", t):
    raise SystemExit('R39：#year 文本應已全部移除')
if re.search(r'id="jump"', t) is None or re.search(r"\$\('jump'\)\.value = year", t) is None:
    raise SystemExit('R39：#jump 跳轉框及其同步更新應保留')

# R67 41：資料全距無視時標全顯——狀態位/條件旁路/退出函數/滑桿回調/預設置位五處必須齊全
missing41 = [m for m in [r'let timeBypass = false',
                         r'f\.tb == null \|\| timeBypass',
                         r'function clearTimeBypass',
                         r'if \(!opt\.silent\) clearTimeBypass\(\);',
                         r"clearTimeBypass\(\);\s*/\* 41：用戶拖動退出全顯 \*/",
                         r"syncing = true;\s*/\* 41：抑制 on\('update'\) 綁定即觸發",
                         r"inp\.oninput = \(\) => \{ clearTimeBypass\(\); setYear",
                         r'timeBypass = \(btn\.dataset\.preset === \'data\'\);',
                         r'timeBypass = true;   /\* 41：初始即全顯（R68 改拍板） \*/',
                         r"timeBypass \? '（全部顯示）'",
                         r'f\.tb != null && !timeBypass']
             if not re.search(m, t)]
if missing41: raise SystemExit('R67 41 資料全距全顯補丁缺失: ' + ', '.join(missing41))

# R69 42 節：要素常顯名稱標籤（全類型/默認關/持久化）
missing42lbl = [m for m in [r'id="lblbtn"',
                            r"localStorage\.getItem\('kmlens_label_v1'\)",
                            r'function labelNameOf',
                            r'function labelBind',
                            r'function applyLabels',
                            r"labelBind\(fg, nm\);",
                            r"labelBind\(fg, _nm\);",
                            r"labelBind\(fg, f\.name\);",
                            r"className:'kmlbl'",
                            r"lb\.classList\.toggle\('off', !labelOn\)"]
              if not re.search(m, t)]
if missing42lbl: raise SystemExit('R69 42 標題標籤補丁缺失: ' + ', '.join(missing42lbl))

# R42：視窗四至——按鈕/對話框/33 節填充與複製必須齊全
missing42 = [m for m in [r'id="extbtn"', r'id="extmask"', r'id="extcopyn"', r'id="extcopyc"',
                         r'__kmlensExtCsvC', r'containerPointToLatLng',
                         r"e\.key === 'Escape' && !\$\('extmask'\)\.hidden"]
             if not re.search(m, t)]
if missing42: raise SystemExit('R42 視窗四至補丁缺失: ' + ', '.join(missing42))
# 彈窗紀律（知識庫 android-webview.md）：全局 [hidden] 規則必須在位——display:flex 類 mask
# 沒有它會默認打開且關不掉；新建 mask 元素禁止繞過此規則
if re.search(r'\[hidden\]\{display:none!important\}', t) is None:
    raise SystemExit('彈窗紀律：全局 [hidden]{display:none!important} 規則缺失（mask 類彈窗將默認打開且關不掉）')

# R37：「全期」固定預設應已整體移除（按鈕 + PRESETS.all，兩端共享）
if re.search(r'data-preset="all"', t) or re.search(r"all\s*:\s*\{min:-2000", t) or '全期' in t:
    raise SystemExit('R37：「全期」預設（按鈕/PRESETS.all/標籤）應已全部移除')
if re.search(r'data-preset="data"', t) is None or re.search(r"PRESETS\.data\s*=", t) is None:
    raise SystemExit('R37：「資料全距」預設應保留')
if len(re.findall(r'window\.__kmlensSetInset = function', t)) != 2:
    raise SystemExit('R35：__kmlensSetInset 樁+接管應恰好各一份')
if len(re.findall(r'__kmlensHostFed = true', t)) != 3:
    raise SystemExit('R34/3o：hostFed 計數異常（應為 3：__onKmlensFile + __kmlensMbtiles + __onKmlensMulti）')
if re.search(r'touchmove', t) and not re.search(r"\{passive:true\}", t):
    raise SystemExit('R34：觸屏手勢未用 passive 監聽（會攔截捏合縮放）')
if not re.search(r'buildCheckedFolders\(\);\s*\n\s*fitAll\(\);', t): raise SystemExit('R30 mount 构建调用缺失')
if not re.search(r'buildFeature\(f\);\s*if \(!sidePinned\) toggleSide\(false\);', t):
    raise SystemExit('R5 pickItem 收回图层侧栏补丁未生效（R18 钉住守卫）')
if not re.search(r"fg\.on\('click', \(\) => \{ if \(!sidePinned\) toggleSide\(false\); \}\);", t):
    raise SystemExit('R5 buildFeature 点击收回补丁未生效（R18 钉住守卫）')
if not re.search(r"map\.on\('click', \(\) => \{ if \(typeof toggleSide === 'function' && !sidePinned\) toggleSide\(false\); \}\);", t):
    raise SystemExit('R8 空白点击关闭侧栏补丁未生效（R18 钉住守卫）')
# R18：UI 重排补丁校验（底图横排 / 侧栏钉住）/ R21：按钮列固定右缘（面板让位）
for pat in [r'kmlens_sidepin', r'let sidePinned',
            r'function applySideOpen', r'id="sidepin"', r'#bmbtn\{display:none\}',
            r"sp\.classList\.toggle\('on', sidePinned\)", r"\$\('bmm'\)\.hidden = false",
            r'body\.side-open #side\{right:50px\}',
            r'transition:transform \.22s cubic-bezier\(\.2,\.7,\.3,1\), opacity \.18s ease, right \.22s']:
    if not re.search(pat, t): raise SystemExit('R18/R21 UI 补丁缺失: ' + pat)
if re.search(r'body\.side-open #zoombox', t):
    raise SystemExit('R21：按钮列仍残留随侧栏让位规则（应固定右缘）')
if re.search(r'min\(82vw,320px\) \+ 24px', t):
    raise SystemExit('R21：窄屏让位断言残留（应改为 #side 让位）')
if re.search(r'setBasemap\(BASEMAPS\.findIndex[^)]*\)\);\s*closeBasemapMenu\(\)', t):
    raise SystemExit('R18b：底图切换后 closeBasemapMenu 遗留调用未清除')
# R19：设置与自定义底图补丁校验
for pat in [r'id="setbtn"', r'id="setmask"', r'kmlens_bmmode', r'kmlens_custom_bms',
            r'function applyBmMode', r'function loadCustomBms', r'function delCustomBm',
            r'body\.bm-dropdown #bmm\{position:absolute', r"lopts\.subdomains = 'abc'",
            r"bm\.attr \|\| ESRI_ATTR_HTML", r'wireSettings\(\);']:
    if not re.search(pat, t): raise SystemExit('R19 设置/自订底图补丁缺失: ' + pat)
if "m.addEventListener('click'" in t.split('function buildBasemapMenu')[1].split('function ')[0]:
    raise SystemExit('R19：buildBasemapMenu 仍用 addEventListener（重渲染会叠加监听）')
if re.search(r"applyBmMode\(\);\s*$", t, re.M) is None:
    raise SystemExit('R19：applyBmMode 未接线')
# R20：设置菜单/代理/钉住图标校验
for pat in [r'function openSetMenu', r'function setBmMode', r'function saveProxy', r'id="proxymask"',
            r"kmlens_proxy", r'host\.toggleFullscreen', r'host\.toggleDecorated', r'host\.setProxy',
            r"window\.__kmlensSyncApply", r'ksyncRep', r'新窗口（雙窗對比）', r"KmlensHost\.syncView",
            r"map\.on\('moveend', ksyncRep\)",
            r'html\.kpane-b #shotbox', r"id = 'panefile'", r'ResizeObserver', r'分屏對比（左右）',
            r"host\.newSplit", r"indexOf\('pane=b'\)", r"host\.exitSplit", r'退出分屏',
            r'__kmlensSyncMuting', r"items\.push\(\{ label: '分屏對比（左右）'",
            r'#sidepin\{opacity:\.45\}', r"sp\.title = sidePinned", r"<button id=\"setbtn\"",
            r"style\.display = 'flex'"]:
    if not re.search(pat, t): raise SystemExit('R20 设置菜单/代理补丁缺失: ' + pat)
if re.search(r'<button id="sidetoggle"[^>]*>☰</button>\s*\n\s*<button id="setbtn"', t):
    raise SystemExit('R20：setbtn 仍残留在缩放列')
if re.search(r'data-bmmode="tile"', t):
    raise SystemExit('R20：设置对话框仍残留底图形态区块（应移入菜单）')
# R21：应用内截图校验
for pat in [r'id="shotbox"', r'id="shotbtn"', r'#shotbox\{position:absolute;right:12px;bottom:12px',
            r"typeof window\.KmlensHost\.exportSnapshot === 'function'",
            r'shotbtn\'\)\.onclick', r'e\.stopPropagation\(\);\n      try \{ window\.KmlensHost\.exportSnapshot\(\)']:
    if not re.search(pat, t): raise SystemExit('R21 截图补丁缺失: ' + pat)
# R22：⚙ 移右下角截图列校验（原"setbtn 紧邻 bmbtn"断言作废）
if re.search(r'<button id="setbtn"[^>]*>⚙</button>\s*\n\s*<button id="bmbtn"', t):
    raise SystemExit('R22：setbtn 仍残留在底图行')
if re.search(r'<div id="shotbox"><button id="measurebtn"[^>]*>📏</button><button id="drawbtn"[^>]*>✏️</button><button id="extbtn"[^>]*>⛶</button><button id="northbtn"[^>]*>🧭</button><button id="reloadbtn"[^>]*>🔄</button><button id="searchbtn"[^>]*>🔍</button><button id="shotbtn"[^>]*>📷</button><button id="setbtn"[^>]*>⚙</button></div>', t) is None:
    raise SystemExit('R22/R24/R27/R42/R47/R50：右下角按钮列（📏✏️⛶🧭🔄🔍📷⚙）缺失')
if re.search(r'position:fixed;right:12px;bottom:52px', t) is None:
    raise SystemExit('R22：设置菜单锚点未改为右下角向上展开')
if re.search(r"left:12px;top:52px", t):
    raise SystemExit('R22：设置菜单仍残留左上角锚点')
if re.search(r"\$\('setbtn'\)\.onclick = openSettings;", t):
    raise SystemExit('R22：wireSettings 仍重复接线 setbtn')
if re.search(r"#shotbtn\{display:none\}", t) is None or re.search(r"\$\('shotbtn'\)\.style\.display = 'flex'", t) is None:
    raise SystemExit('R22：📷 显隐逻辑未改为按钮级')
# R23：右键坐标菜单校验
for pat in [r"map\.on\('contextmenu', e => \{", r'e\.originalEvent\.preventDefault\(\)',
            r'function fmtDMS', r'function kmlCopyText', r'function legacyCopy',
            r'function openCoordMenu', r'function closeCoordMenu',
            r"KmlensHost\.copyText\(t\)", r'POINT\(', r'coordMenu\) closeCoordMenu\(\); else closeSetMenu',
            r"['\"]複製座標['\"]", r"['\"]複製 WKT['\"]", r"['\"]複製度分秒['\"]"]:
    if not re.search(pat, t): raise SystemExit('R23 坐标菜单补丁缺失: ' + pat)
# R24：搜尋補丁校驗
if re.search(r'#searchmask\{[^}]*display:flex', t) and '#searchmask[hidden]{display:none}' not in t:
    raise SystemExit('R24：#searchmask 缺 [hidden] 反覆盖（display:flex 会压掉 hidden 属性导致浮层常显）')
for pat in [r'id="searchbtn"', r'function parseCoordQuery', r'function geocodeNominatim',
            r'function geocodeTdt', r'function addSearchRow', r'async function doSearch',
            r'function openSearch', r'function closeSearch',
            r'let searchMarks = null', r'function ensureSearchMarks',
            r'nominatim\.openstreetmap\.org/search', r'tianditu\.gov\.cn/geocoder',
            r"\$\(\'searchgo\'\)\.onclick = doSearch",
            r"e\.key === 'Escape' && !\$\('searchmask'\)\.hidden\) closeSearch",
            r'\$\(\'searchx\'\)\.onclick', r'e\.ctrlKey \|\| e\.metaKey',
            r'margin-top:52px']:
    if not re.search(pat, t): raise SystemExit('R24/R25 搜尋補丁缺失: ' + pat)
# R48：搜尋座標規整 + 天地圖截流修復校驗
for pat in [r'\\uFF01-\\uFF5E', r'\\u2212', r'座標無法解析', r'離線底圖模式無法搜尋地名',
            r'geocodeNominatim\(q\)\.catch', r'if \(cjk\) tasks\.push\(geocodeTdt']:
    if not re.search(pat, t): raise SystemExit('R48 搜尋修復補丁缺失: ' + pat)
# 修復前形態必須消失：無條件雙源並聯（天地圖恒首位截流）
if re.search(r'geocodeTdt\(q\)\.catch\(\(\) => \[\]\)\]\)\);|const rs = await Promise\.all\(\[\s*geocodeNominatim', t):
    raise SystemExit('R48：天地圖無條件並聯調用殘留（非中文查詢必須走 Nominatim 單源）')
# R49：搜索藍點信息框校驗
for pat in [r'class="spop"', r'data-act="copy"', r'data-act="note"', r'__kmlensSearchCopy',
            r'\.spop \.spc\{', r'popupopen', r'openNoteDlg\(it\.lat, it\.lng\)']:
    if not re.search(pat, t): raise SystemExit('R49 藍點信息框補丁缺失: ' + pat)
# R49 斷言精確化（R69）：bindTooltip 僅允許 42 節常顯名稱標籤（kmlbl）使用；
# 搜索藍點仍為 bindPopup（R49 語義）。全文 finditer('bindTooltip') 會誤配 unbindTooltip
# 與註釋文本（R69 實證 1/3/2 假報），改為：全文獨立 bind 恰 1 處（labelBind 內）+
# applyLabels 函數塊內關鍵語句齊全（close 先於 unbind 的 DOM 殘留修法）
if len(re.findall(r'\bbindTooltip\b', t)) != 1:
    raise SystemExit('R69：全文獨立 bindTooltip 應恰 1 處（labelBind）')
m_lab = re.search(r'function applyLabels\(\)\{.*?\n\}', t, re.S)
if not m_lab: raise SystemExit('R69：applyLabels 定義缺失')
blk = m_lab.group(0)
for pat in [r'getTooltip', r'closeTooltip\(\)', r'unbindTooltip\(\)',
            r'labelBind\(f\.fg, labelNameOf\(f\)\)']:
    if not re.search(pat, blk): raise SystemExit('R69 applyLabels 缺語句: ' + pat)
for pat in [r"className:'kmlbl'", r'permanent:true']:
    if not re.search(pat, t): raise SystemExit('R69 42 標籤參數缺失: ' + pat)
# R71 44 節：視口內標籤上限（千級 tooltip 合成壓力致拖動丟層）
for pat in [r'const LABEL_MAX = 120', r'function labelSync\(\)', r"map\.on\('moveend', labelSync\)",
            r'fg\.isTooltipOpen', r'fg\.openTooltip\(\)', r'fg\.closeTooltip\(\)',
            r'labelSync\(\);   /\* 44：視口標籤上限同步 \*/',
            r'labelSync\(\);   /\* 44：開啟後立即收斂到視口上限 \*/']:
    if not re.search(pat, t): raise SystemExit('R71 44 視口標籤上限補丁缺失: ' + pat)
# 27 节顶层禁止裸 L 引用（顶层执行时 Leaflet 尚未加载，R24b 教训）
m27 = re.search(r'/\* ===================== 27\..*?(?=<\/script>)', t, re.S)
if m27:
    sec27 = m27.group(0)
    if 'function ensureSearchMarks' not in sec27 or 'L.layerGroup().addTo(map)' not in sec27 \
            or re.search(r'^(const|let|var)\s+\w+\s*=\s*L\.', sec27, re.M) or re.search(r'^L\.', sec27, re.M):
        raise SystemExit('R24b：27 节存在顶层 L 引用或 ensureSearchMarks 惰性化被破坏')
    # R64：clearAll 后 searchMarks 失联修复断言（不可退回仅 !searchMarks 判断）
    if '!searchMarks || !map.hasLayer(searchMarks)' not in sec27:
        raise SystemExit('R64：ensureSearchMarks 缺 clearAll 后重挂判断（蓝标隐形回归）')
if re.search(r'tianditu\.gov\.cn/geocoder', t) and 'keyWord' not in t:
    raise SystemExit('R24：天地图 geocoder ds 参数缺失')
# R26：彈窗放大/縮小補丁校驗
for pat in [r'function popupHtml', r'class="kz"', r'\.kpop \.khd', r'\.leaflet-popup-content\.kpop-lg',
            r"map\.on\('popupopen'", r'kmlens_poplg', r'function popApplyLg', r'function popLgOn',
            r'\.leaflet-popup-content\{max-height:46vh;overflow:auto\}']:
    if not re.search(pat, t): raise SystemExit('R26 彈窗放大縮小補丁缺失: ' + pat)
if re.search(r'<div class="kpop"><span class="kttl">', t):
    raise SystemExit('R26：popupHtml 未改造（kttl 未包入 khd 標題行）')
# popApplyLg/popLgOn 必須落在 init 函數作用域（Leaflet 已就緒），且不得洩入 27 節頂層（裸 L/map 禁區）
_pos_poplg = t.find('function popApplyLg')
if _pos_poplg < 0 or _pos_poplg > t.find('/* ===================== 27.'):
    raise SystemExit('R26：popApplyLg 未落在 27 節之前的 init 函數作用域內')
if m27 and 'popApplyLg' in m27.group(0):
    raise SystemExit('R26：27 節出現 popApplyLg（頂層 L/map 禁區）')
# R27：重新載入 + 彈窗標題釘頂校驗
for pat in [r'id="reloadbtn"', r'function __kmlensRemount', r'__kmlensLastFeed',
            r'window\.__kmlensHostFed = true', r'__kmlensHostFed = false',
            r"KmlensHost\.reload\(\)", r"\$\('reloadbtn'\)\.onclick",
            r'\.kpop \.khd\{position:sticky', r'padding:1px 16px 3px 0']:
    if not re.search(pat, t): raise SystemExit('R27 重新載入/釘頂補丁缺失: ' + pat)
if len(re.findall(r'__kmlensHostFed = true', t)) != 3 or len(re.findall(r'__kmlensHostFed = false', t)) != 2:
    # R34：true 计数 = __onKmlensFile + __kmlensMbtiles + __onKmlensMulti（3o，R44 起）
    raise SystemExit('R27：hostFed 置點數量異常（true 應 3 處、false 應 2 處：loadFile + drop）')
# 28 節頂層（reloadbtn 接線）禁裸 L 引用（與 27 節同紀律）
m28 = re.search(r'/\* ===================== 28\..*?(?=<\/script>)', t, re.S)
if m28 and (re.search(r'^(const|let|var)\s+\w+\s*=\s*L\.', m28.group(0), re.M) or re.search(r'^L\.', m28.group(0), re.M)):
    raise SystemExit('R27：28 節存在頂層 L 引用')
# R28：圖層折疊 + 折疊狀態持久化校驗
for pat in [r'id="tfold"', r'id="tunfold"', r'function foldPath', r'function saveFolds',
            r'function applyFolds', r'kmlens_fold_v1', r"parts\.join\('\\u0001'\)",
            r'__kmlensDocKey = docName \|\| \'—\'', r'applyFolds\(\);', r"saveFolds\(\);",
            r'if \(parsed && !window\.__kmlensHostFed\)\{',
            r'function parseData\(txt, name, cache\)', r'parseData\(t, u, false\)',
            r'return \{parsed, log, txt: t, name: u\};',
            r'res\.txt != null', r'res\.txt, n: res\.name']:
    if not re.search(pat, t): raise SystemExit('R28 折疊補丁缺失: ' + pat)
# R29：標註 + gscratchpad 同步校驗
for pat in [r'id="notemask"', r'id="notedlg"', r'id="notesave"', r'id="notetitle"',
            r'id="notedesc"', r'id="notecoord"', r'function openNoteDlg', r'function applyNotes',
            r'function ensureAnnots', r'function noteKeyOf', r'function noteMdText',
            r'function noteMarker', r"kmlens_notes_v1", r'KmlensHost\.captureNote\(',
            r'新增標註', r'capture-mode|captureNote']:
    if not re.search(pat, t): raise SystemExit('R29 標註補丁缺失: ' + pat)
m30 = re.search(r'/\* ===================== 30\..*?(?=<\/script>)', t, re.S)
if not m30:
    raise SystemExit('R29：30 節缺失')
if re.search(r'^(const|let|var)\s+\w+\s*=\s*L\.', m30.group(0), re.M) or re.search(r'^L\.', m30.group(0), re.M):
    raise SystemExit('R29：30 節存在頂層 L 引用')
if t.count('applyNotes();') != 1:
    raise SystemExit('R29：applyNotes 應恰在 mount 內調用 1 處')
if not re.search(r'mh = 275', t):
    raise SystemExit('R29/R73/R80/R87：右鍵菜單高度未調整（標註行+街景兩行+氣溫行溢出）')
m29 = re.search(r'/\* ===================== 29\..*?(?=<\/script>)', t, re.S)
if not m29:
    raise SystemExit('R28：29 節缺失')
if re.search(r'^(const|let|var)\s+\w+\s*=\s*L\.', m29.group(0), re.M) or re.search(r'^L\.', m29.group(0), re.M):
    raise SystemExit('R28：29 節存在頂層 L 引用')
if not re.search(r"applyFolds\(\);\n  applyNotes\(\);\n  applyEdits\(\);\n  applyDrawn\(\);\n  buildFeatureList\(\);", t) or t.count('applyFolds();') != 1:
    raise SystemExit('R28/R50：applyFolds 應恰在 mount 的 buildTreeUI 後調用 1 處（恢復鏈含 applyEdits/applyDrawn）')
# R46→R70（43 節）：類型過濾平鋪第二行（面/線/點/全顯/標題，treebar2）——下拉形態已廢除
for pat in [r'id="treebar2"', r'id="gfpoly"', r'id="gfline"', r'id="gfpt"',
            r'id="gfall"', r'id="lblbtn"', r'function gfSync', r'function gfApply', r'const GFK = ',
            r"getElementById\('gfall'\)"]:
    if not re.search(pat, t): raise SystemExit('R70 43 篩選平鋪補丁缺失: ' + pat)
for pat in [r'id="gfsel"', r'id="gfpanel"', r'id="gfc-poly"', r'function bindGeomFilter',
            r'document\.body\.appendChild\(pan\)']:
    if re.search(pat, t): raise SystemExit('R70：舊下拉形態殘留未清除: ' + pat)
for pat in [r'var geomFilter = \{ polygon: true, line: true, point: true \}',
            r"geomFilter\[f\.kind\] !== false"]:
    if not re.search(pat, t): raise SystemExit('R46→R51 類型過濾狀態機缺失: ' + pat)
if not re.search(r'31\. 類型過濾', t): raise SystemExit('R46：31 節缺失')
# R51（3s）：測距單位面板（select 降為隱藏 Holder，自繪按鈕+分組面板）
for pat in [r'id="munitbtn"', r'id="mupanel"', r'<select id="munit" hidden',
            r"sel\.dispatchEvent\(new Event\('change'\)\)", r'muropt', r'mugr']:
    if not re.search(pat, t): raise SystemExit('R51 3s 單位面板補丁缺失: ' + pat)
# R58（3x）：篩選面板移掛 body（containing block 退化修復）——R70 平鋪化後面板不存在，斷言廢除
# R59（3y）：folder 描述/來源路徑 tooltip
for pat in [r'function newNode\(name, parent, desc\)',
            r"newNode\(nm, node, \(K\.txt\(c, 'description'\)",
            r'window\.__kmlensSetSrc = function',
            r'var srcMap = \{\}',
            r'esc\(n\.desc \|\| srcMap\[n\.name\] \|\| n\.name\)']:
    if not re.search(pat, t): raise SystemExit('R59 3y folder 描述/來源路徑補丁缺失: ' + pat)
# R50（3r）：彈窗複製座標 + 編輯（E1）+ 繪製（E2）
for pat in [r'class="kc"', r'class="ke"', r'draggable: true', r'function notePopupHtml',
            r'function featKeyOf', r'function applyEdits', r'function persistEdits',
            r'function applyEditSave', r'__kmlensEditsSaved', r'KmlensHost\.saveEdits',
            r'function applyDrawn', r'function rebuildDrawn', r'function drawStart',
            r'id="drawbtn"', r"db\.id = 'drawbar'", r'data-dk="polygon"', r'__kmlensPopCopy',
            r'35\. 編輯', r'36\. 繪製', r'37\. 彈窗複製座標', r'最近頂點',
            r'edits\.json|saveEdits']:
    if not re.search(pat, t): raise SystemExit('R50 3r 編輯/繪製補丁缺失: ' + pat)
if not re.search(r'window\.__kmlensSidecarEdits', t):
    raise SystemExit('R50：宿主 edits 側車注入點缺失（__kmlensSidecarEdits）')
if not re.search(r'function openEditDlg', t) or not re.search(r"noteDlgMode === 'edit'", t):
    raise SystemExit('R50：openEditDlg 模式復用缺失')
if re.search(r'30\. 類型過濾', t): raise SystemExit('R46：節號 30 與 R29 標註衝突')
# R47（3q）：測量浮窗四件套 + 非模態紀律（無 mask、絕對定位、可拖動）
for pat in [r'id="measurebtn"', r'\./geographiclib/geographiclib\.min\.js',
            r'id="mmeasdlg"', r'id="munit"', r'function segM', r'window\.__kmlensMeasGet',
            r"className:'mseglb'", r'里（明）', r'鍵（國際）', r'value="ellip"', r'value="cart"']:
    if not re.search(pat, t): raise SystemExit('R47 3q 測量補丁缺失: ' + pat)
if "'公里':1000" not in t: raise SystemExit('R47：MU 係數方向錯誤（須 meters per unit，公里=1000）')
if not re.search(r'34\. 測量', t): raise SystemExit('R47：34 節缺失')
if re.search(r'#mmeas\{', t): raise SystemExit('R47：測量不得使用 mask（非模態浮窗紀律）')
if not re.search(r'#mmeasdlg\{position:absolute', t):
    raise SystemExit('R47：測量浮窗必須 position:absolute（非模態，不擋地圖）')
if 'cursor:move' not in t: raise SystemExit('R47：測量浮窗拖動標題欄缺失')
# R47 時序紀律：map/GeographicLib 均為 init() 異步鏈產物——34 節必須 boot() 輪詢 + geod 惰性
if not re.search(r'34\. 測量（R47）[\s\S]*?function boot\(\)\{\s*\n\s*if \(typeof map', t):
    raise SystemExit('R47：34 節 map 相关注册未延迟到 boot()（parse 期 map 为 null，R34 3j-0 同款坑）')
if "turf.distance([a.lng,a.lat],[b.lng,b.lat], {units:'meters'})" not in t:
    raise SystemExit('R47：turf 兜底必须显式 meters（默认公里）')
# R9：格式扩展补丁校验
for pat in [r'parseGeoJsonSeq', r'__onKmlensShapefile', r'gxTrack', r'propsTable',
            r'extendedData', r'iconHref', r'stroke: st\.outline !== false']:
    if not re.search(pat, t): raise SystemExit('R9 格式扩展补丁缺失: ' + pat)
if 'geojsonl|ndjson|jsonl' not in t or 'parseGeoJsonSeq(s, name)' not in t:
    raise SystemExit('R9 GeoJSONSeq 派发补丁未生效')
if 'featName(p, i)' not in t or 'function featName(' not in t:
    raise SystemExit('R9 要素命名启发式补丁未生效')
# R11：底图扩展补丁校验
for pat in ['kmlens_tdt_tk', 'buildGraticule', 'tdtmask', 'tdtLayer', 'ne110m_land',
            "tdt:\\['img_w','cia_w'\\]", "id:'offline', label:'離線'"]:
    if not re.search(pat, t): raise SystemExit('R11/R12 底图扩展补丁缺失: ' + pat)
if "label:'天地图'" not in t or 'tianditu.gov.cn/DataServer' not in t:
    raise SystemExit('R11/R12 天地图条目/瓦片模板缺失')
# R13：WKT/年代启发式补丁校验
for pat in [r'function featTime\(', r'featTime\(p\)', r'tb: ft\.b, te: ft\.e']:
    if not re.search(pat, t): raise SystemExit('R13 featTime 补丁缺失: ' + pat)

# R73（45）：街景服務——provider/轉換/面板/Key 雙寫/桌面橋門控必須齊全
for pat in [r'function openStreetView\(', r'function svOpenGoogle\(',
            r'function svOpenMly\(', r'function loadSvScript\(', r'function svKeysGet\(',
            r'function openSvKey\(', r"KmlensHost\.setSvKeys",
            r"typeof KmlensHost\.setSvKeys === 'function'",
            r'id="svmask"', r'id="svkeymask"', r"id = 'svtab-'",
            # R81：Google 免 Key iframe 坐標檢索 pb 變體（R80 空 pano id 格式不檢索，已證偽）
            r'google\.com/maps/embed\?origin=mfe&pb=', r'!6m6!1m5!2m2!1d', r'!4f-0!5f1', r"createElement\('iframe'\)",
            r'__kmlensProxy = \{ on: on', r'window\.__kmlensDecorated = !window\.__kmlensDecorated',
            # R77：無邊框模式 ✓ 語義——__kmlensDecorated 存 decorated（true=常規窗口），標籤是「無邊框模式」故顯勾須取反
            r"無邊框模式' \+ \(host\.getDecorated && !host\.getDecorated\(\)",
            r'graph\.mapillary\.com/images',
            # R75：持久化修復斷言保留——openProxy 直收對象；svKeysGet 回退 localStorage（鍵縮為 mapillary）
            r"typeof raw === 'object'", r'getProxy 返回的是對象', r'回退 localStorage',
            r'\./vendor/mapillary/mapillary\.js', r'45\. 街景服務',
            r'Mapillary 街景', r"'Google 街景'", r"kmlens_svkeys",
            r"pre === 'mly' && !keys\.mapillary",
            # R80：跳轉網頁版按鈕 + openExternal 橋（僅 http/https，Maps URLs API pano 模式）
            r'id="svjump"', r'function svJumpWeb\(', r'map_action=pano&viewpoint=', r'openExternal']:
    if not re.search(pat, t): raise SystemExit('R80 45 節街景補丁缺失: ' + pat)
if not re.search(r"function openStreetView\(lat, lng, pre\)\{\s*\n\s*/\* 桌面專屬門控", t):
    raise SystemExit('R73：openStreetView 缺桌面專屬門控（Android 無橋必須零副作用）')
# R80：百度街景整體移除——內核產物不得殘留 svOpenBaidu/wgs2bd/inCN/BMap/getscript 任何痕跡
if re.search(r'api\.map\.baidu\.com', t) or 'wgs2bd' in t or 'BMap' in t \
        or re.search(r'svOpenBaidu|inCN|svPano|svbak', t):
    raise SystemExit('R80：百度街景殘留（svOpenBaidu/wgs2bd/inCN/BMap/getscript/svPano/svbak）')
# R81：禁止退回 R80 的 pano 嵌入格式（空 id 不觸發坐標檢索，已實證黑屏）
if re.search(r'!6m8!1m7!1s!2m2!1d', t):
    raise SystemExit('R81：Google embed 退回空 pano id 格式（必須用坐標檢索 pb）')
# R83（46）：Android 長按坐標菜單必須存在，且走同一 openCoordMenu（不得另起爐灶）
for pat in [r'46（R83）', r'function touchCoordMenu', r"addEventListener\('touchstart'",
            r"addEventListener\('touchend'", r'openCoordMenu\(lat, lng, sx, sy\)',
            r'480\);', r'passive: false']:
    if not re.search(pat, t): raise SystemExit('R83 46 節長按菜單補丁缺失: ' + pat)
# R88（46）：touchCoordMenu 不得在 map 就緒前直接 map.getContainer()（會拋錯中斷其後全部頂層語句）
if not re.search(r'function bindTouch\(\)', t):
    raise SystemExit('R88：touchCoordMenu 缺少 bindTouch 輪詢（map 未就緒會中斷氣溫綁定）')
if re.search(r'\(function touchCoordMenu\(\)\{\s*var mapEl = map\.getContainer\(\)', t):
    raise SystemExit('R88：touchCoordMenu 不得同步直接 map.getContainer()（map 由異步 init 賦值）')
# R84：窄屏標題欄兩行重排必須存在（防止坐標溢出壓到跳轉/tabs——真機截圖实证）
for pat in [r'45（R84）', r'@media \(max-width:640px\)', r"grid-template-areas:'ttl mid x' 'tabs tabs tabs'",
            r'#svhead h3\{min-width:0\}', r'#svmid\{grid-area:mid;justify-content:flex-end\}',
            r'#svtabs\{grid-area:tabs;justify-content:flex-start\}']:
    if not re.search(pat, t): raise SystemExit('R84/R85 窄屏街景標題欄補丁缺失: ' + pat)
# R87（47）：氣溫彈框補丁必須存在（Open-Meteo 免 Key，current + 3 日，跳轉官網，CC BY 4.0 署名）
for pat in [r'47（R87）', r'id="wxmask"', r'id="wxdlg"', r'id="wxnow"', r'id="wxdays"',
            r'id="wxjump"', r'id="wxcredit"', r'function wxOpen\(', r'function wxClose\(',
            r'function wxJump\(', r'function wxIcon\(', r'wxico', r'wxinfo', r'wxtxt', r'wxtem',
            r'api\.open-meteo\.com/v1/forecast', r'forecast_days=3',
            r'daily=weather_code,temperature_2m_max,temperature_2m_min',
            r'windy\.com/', r'CC BY 4\.0', r'查看氣溫', r'mh = 275']:
    if not re.search(pat, t): raise SystemExit('R87 47 節氣溫補丁缺失: ' + pat)
# R87 反斷言：氣溫服務不得引入需 Key 或境內備源（开工定案：只用 Open-Meteo）
if re.search(r'api\.openweathermap\.org|weather\.cma\.cn|wttr\.in', t):
    raise SystemExit('R87：氣溫服務不得引入需 Key 或備源')
# ============ 50（R93）：Android 底欄專項——按鈕防壓縮截字 + 全距短標籤 + 聲明單行條 ============
# 實證（真機 720px 截圖 3x 放大）：#presetdata 文字本含年份（資料全距（290–2020）），但
# Chromium flex 把按鈕壓縮到內容寬以下、居中文字兩側溢出截斷只剩「料全距」——年份不可見。
# 全部改動 kmlens-and 門控（R91 前例：Android 專項不對齊桌面，桌面零行為變化）。

# 50-1) CSS：底欄按鈕 flex:none 禁壓縮 + #attr 獨立單行條（錨 47-1 kmlens-and 覆蓋塊尾）
rep("""  html.kmlens-and #wxdays .wxinfo{flex:none;width:100%}
  #wxerr{""",
"""  html.kmlens-and #wxdays .wxinfo{flex:none;width:100%}
  /* 50：底欄按鈕禁止 flex 壓縮截字（放不下整按鈕就換行，不裁字） */
  html.kmlens-and #bar button,html.kmlens-and #bar input{flex:none;white-space:nowrap}
  /* 50：底圖聲明單行條——獨立一行、不換行、點按展開（見 50-5） */
  html.kmlens-and #attr{max-width:100%;flex:1 1 100%;margin-left:0;text-align:left;
    font-size:10px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;
    border-top:0.5px solid #2a3140;padding-top:5px;cursor:pointer}
  #wxerr{""", '50-1')

# 50-2) 全距短標籤：Android 純「全距」二字（用戶拍板：不顯示年份），桌面全量「資料全距（290–2020）」不動
rep("""    $('presetdata').textContent = `資料全距（${fmtY(min)}–${fmtY(max)}）`;""",
"""    /* 50：Android 純短標籤「全距」（不帶年份，配 50-1 flex:none 不再截字） */
    $('presetdata').textContent = document.documentElement.classList.contains('kmlens-and')
      ? '全距'
      : `資料全距（${fmtY(min)}–${fmtY(max)}）`;""", '50-2')

# 50-3) switchBase 聲明門控：Android 恆短版（修 R38 setInset 短版被切底圖長版覆蓋的競態）；
#       bm.attr 為用戶自訂底圖自帶歸屬，保持原樣
rep("""    $('attr').innerHTML = bm.attr || ESRI_ATTR_HTML;""",
"""    $('attr').innerHTML = bm.attr || (document.documentElement.classList.contains('kmlens-and')
      ? '底圖 © Esri' : ESRI_ATTR_HTML);""", '50-3')

# 50-4) R38 setInset 短版去鏈接——與 50-5 點按展開配套（短版帶 <a> 會攔截點按外跳 Esri 官網）
rep("""        at.innerHTML = '底圖 © <a href="https://www.esri.com/" target="_blank" rel="noopener">Esri</a>';""",
"""        at.innerHTML = '底圖 © Esri';""", '50-4')

# 50-5) 點按展開/收起全量來源（Esri 署名可見性義務：短版常駐 + 一鍵展開全文）
rep("""  $('mbtbtn').onclick = e => {""",
"""  /* 50：Android 底圖聲明點按展開/收起（桌面無 kmlens-and 不註冊行為） */
  $('attr').addEventListener('click', () => {
    const el = $('attr');
    if (!document.documentElement.classList.contains('kmlens-and')) return;
    if (!el.textContent.startsWith('底圖 © Esri')) return;
    el.innerHTML = el.textContent.indexOf('點按收起') >= 0
      ? '底圖 © Esri'
      : ESRI_ATTR_HTML + '（點按收起）';
  });
  /* 50：Android 全距+回放綁定同組同row——運行時包進 flex:none 組容器，
     換行時作為整體單元（桌面不改 DOM 佈局） */
  if (document.documentElement.classList.contains('kmlens-and')) {
    const pd = $('presetdata'), pb = $('playbtn'), grp = document.createElement('span');
    grp.style.cssText = 'display:flex;gap:8px;flex:none;align-items:center;white-space:nowrap';
    pd.parentNode.insertBefore(grp, pd);
    grp.appendChild(pd);
    grp.appendChild(pb);
  }
  $('mbtbtn').onclick = e => {""", '50-5')

# R93（50 節）永久斷言：底欄適配/短標籤/聲明單行條缺一即攔
for pat in [r'html\.kmlens-and #bar button,html\.kmlens-and #bar input\{flex:none',
            r'html\.kmlens-and #attr\{max-width:100%;flex:1 1 100%',
            r"\? '全距'",
            r"bm\.attr \|\| \(document\.documentElement\.classList\.contains\('kmlens-and'\)",
            r"el\.textContent\.indexOf\('點按收起'\)",
            r"at\.innerHTML = '底圖 © Esri';",
            r'grp\.appendChild\(pd\);\s*\n\s*grp\.appendChild\(pb\);']:
    if not re.search(pat, t): raise SystemExit('R93 50 節 Android 底欄補丁缺失: ' + pat)
# R93 反斷言：桌面全量標籤與長聲明路徑必須保留（kmlens-and 門控不得改桌面基準）
if not re.search(r': `資料全距（\$\{fmtY\(min\)\}–\$\{fmtY\(max\)\}）`', t):
    raise SystemExit('R93：桌面「資料全距（…）」全標籤分支被改動')
if re.search(r"\$\(\'attr\'\)\.innerHTML = ESRI_ATTR_HTML;", t):
    raise SystemExit('R93：存在未門控的聲明全量寫入（須經 kmlens-and 分支）')

# R90：氣溫入口必須在「新增標註」之後、街景兩行之前（順序：noteRow → wxRow → svRow）
_i_note = t.find('menu.appendChild(noteRow);')
_i_wx = t.find('menu.appendChild(wxRow);')
_i_sv = t.find('menu.appendChild(svRow);')
if not (_i_note > -1 and _i_wx > _i_note and _i_sv > _i_wx):
    raise SystemExit('R90：氣溫入口未上移到新增標註下/街景之前（note=%d wx=%d sv=%d）' % (_i_note, _i_wx, _i_sv))
# R90：天氣卡片圖標須放大（flex 固定 34% 寬 + 大號 font-size，占卡片約 1/3）
if not re.search(r'#wxdays \.wxico\{flex:0 0 34%;font-size:38px', t):
    raise SystemExit('R90：天氣卡片圖標未放大（須占卡片約 1/3）')
# R91（Android 專屬天氣佈局）：UA 識別注入 + kmlens-and 覆蓋塊 + wxsub 換行 span，缺一即攔
for pat in [r"if \(/Android/i\.test\(navigator\.userAgent\)\) document\.documentElement\.classList\.add\('kmlens-and'\)",
            r'html\.kmlens-and #wxnow \.wxico\{font-size:34px',
            r'html\.kmlens-and #wxnow \.wxsub\{display:block',
            r'html\.kmlens-and #wxdays \.wxday\{flex-direction:column',
            r'html\.kmlens-and #wxdays \.wxico\{flex:none;width:100%;font-size:46px\}',
            r'<span class="wxsub">']:
    if not re.search(pat, t): raise SystemExit('R91：Android 專屬天氣佈局補丁缺失: ' + pat)
# R91 反斷言：桌面基準規則不得被 Android 覆蓋改寫（裸 #wxnow .wxico 僅許 20px；lookbehind 排除 kmlens-and 前綴）
if re.search(r'(?<!kmlens-and )#wxnow \.wxico\{font-size:(?!20px)[0-9]+px', t):
    raise SystemExit('R91：桌面 #wxnow .wxico 基準規則被改動（須保持 20px）')
# R92（48/49 節）：疊加開關 + 註冊表 + 圖層面板（顯隱/移除），缺一即攔
for pat in [r'id="ovlbtn"', r'id="lyrbtn"', r'id="ovlpanel"', r'id="ovllist"', r'id="ovlx"',
            r'kmlens_overlay_v1', r'var ovlOn = false', r'window\.__ovlDocs = \[\]',
            r'function ovlRemountAll', r'function ovlSetVisible', r'function ovlRemove',
            r'function ovlPanelRender', r'ovlOn && window\.__ovlDocs && window\.__ovlDocs\.length',
            r'function ovlSyncBtn', r'nodeEl\(c, 0\)']:
    if not re.search(pat, t): raise SystemExit('R92：疊加補丁缺失: ' + pat)
# R92 反斷言：單 canvas 不得被改（主 map 初始化 preferCanvas:true 保持在；不得為疊加建 pane/renderer）
if not re.search(r'preferCanvas:true,', t):
    raise SystemExit('R92：主 map 的 preferCanvas:true 初始化被改動（單 canvas 的前提）')
if re.search(r'createPane\([\'\"]ovl|L\.canvas\(', t):
    raise SystemExit('R92：不得為疊加另建 pane/renderer（單 canvas 拍板）')

# ===== R94：查看海拔（51 節，共享內核——Open-Meteo elevation，彈框復用四至配色）=====
# 51-1) CSS：獨立 id 復用四至（33 節）配色 #161b22/#30363d/#0d1117/#c9d1d9/#3fb950，
#       不改 R42 既有規則（永久斷言不碰）
rep("""  #exttip{margin-top:8px;font-size:12px;color:#3fb950}""",
"""  #exttip{margin-top:8px;font-size:12px;color:#3fb950}
  /* 51（R94）：海拔彈框——復用四至配色（深色面板/細邊框/可點數值/綠色提示） */
  #elvmask{position:fixed;inset:0;background:rgba(0,0,0,.45);z-index:8801;display:flex;align-items:center;justify-content:center}
  #elvmask[hidden]{display:none!important}
  #elvdlg{position:relative;width:min(92vw,360px);max-height:78vh;overflow:auto;background:#161b22;border:1px solid #30363d;border-radius:10px;padding:12px;box-shadow:0 14px 40px rgba(0,0,0,.5)}
  #elvx{position:absolute;top:8px;right:8px;width:24px;height:24px;border-radius:6px;border:1px solid #30363d;background:#21262d;color:#8b949e;cursor:pointer;font-size:12px;display:flex;align-items:center;justify-content:center;padding:0}
  #elvx:hover{border-color:#3d7ef0;color:#fff}
  #elvdlg .ettl{font-size:12.5px;color:#8b949e;margin-bottom:8px;padding-right:28px}
  #elvdlg .erow{display:flex;align-items:center;gap:8px;margin-bottom:6px}
  #elvdlg .elb{flex:0 0 62px;font-size:12.5px;color:#8b949e}
  #elvdlg code.ev{flex:1;min-width:0;background:#0d1117;border:1px solid #30363d;border-radius:6px;color:#c9d1d9;padding:6px 9px;font-size:12.5px;cursor:pointer;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  #elvdlg code.ev:hover{border-color:#3d7ef0;color:#fff}
  #elvtip{margin-top:8px;font-size:12px;color:#3fb950}
  #elvtip[hidden]{display:none!important}
  #elvcredit{margin:10px 0 0;font-size:11px;color:#8b949e}""", '51-1')

# 51-2) 彈框 HTML（插在氣溫彈框前，與四至彈框同視覺語言）
rep("""<div id="wxmask" hidden>""",
"""<div id="elvmask" hidden><div id="elvdlg" role="dialog" aria-modal="true" aria-labelledby="elvttl">
  <button id="elvx" title="關閉（Esc）" aria-label="關閉海拔">✕</button>
  <div class="ettl" id="elvttl">海拔（x=經度, y=緯度, z=海拔 m）——點數值複製</div>
  <div class="erow"><span class="elb">海拔(m)</span><code class="ev" id="elvnum">—</code></div>
  <div class="erow"><span class="elb">x,y,z</span><code class="ev" id="elvxyz">—</code></div>
  <div id="elvtip" hidden></div>
  <p id="elvcredit">高程 © Open-Meteo · CC BY 4.0（模型網格值）</p>
</div></div>

<div id="wxmask" hidden>""", '51-2')

# 51-3) 右鍵坐標菜單加「查看海拔」行——排在「查看氣溫」前（共享內核，Android 長按同入口）
rep("""  /* 47（R90）：氣溫入口上移到新增標註下、街景之前（桌面橋 openExternal 存在才註冊） */""",
"""  /* 51（R94）：查看海拔——排在查看氣溫前，共享內核（Android 長按同入口） */
  var elvRow = document.createElement('button');
  elvRow.textContent = '查看海拔';
  elvRow.style.cssText = 'display:block;width:100%;text-align:left;background:none;border:0;color:#79c0ff;'+
    'padding:6px 8px;border-radius:6px;cursor:pointer;font-size:12px;font-family:inherit';
  elvRow.onmouseenter = () => { elvRow.style.background = '#21262d'; elvRow.style.color = '#fff'; };
  elvRow.onmouseleave = () => { elvRow.style.background = 'none'; elvRow.style.color = '#79c0ff'; };
  elvRow.onclick = ev => { ev.stopPropagation(); closeCoordMenu(); elvOpen(lat, lng); };
  menu.appendChild(elvRow);
  /* 47（R90）：氣溫入口上移到新增標註下、街景之前（桌面橋 openExternal 存在才註冊） */""", '51-3')

# 51-4) 菜單高度估計補行（R94 海拔行 275→300）
rep("  const mw = 220, mh = 275;", "  const mw = 220, mh = 300;", '51-4')

# 51-5) 海拔主 JS（錨最後一個 script 尾——47/48/49 節之後）
rep("</script>\n</body>", """/* ===================== 51. 海拔（R94，共享內核——Open-Meteo elevation） ===================== */
/* Open-Meteo Forecast API 回應根欄位 elevation（m，Copernicus DEM 模型網格值，CC BY 4.0）；
   與 47 節氣溫共用 API/代理/CORS，零新增 Key、零新增服務。 */
var elvCur = null;
function elvClose(){ var m = document.getElementById('elvmask'); if (m) m.hidden = true; }
function elvTip(msg){
  var t = document.getElementById('elvtip');
  if (!t) return;
  t.textContent = msg; t.hidden = false;
}
function elvCopy(s, label){
  var ok = kmlCopyText(s);
  elvTip((ok ? '已複製' : '複製失敗') + '（' + label + '）：' + s);
}
function elvOpen(lat, lng){
  var mask = document.getElementById('elvmask');
  if (!mask) return;
  elvCur = { lat: lat, lng: lng };
  var num = document.getElementById('elvnum'), xyz = document.getElementById('elvxyz');
  num.textContent = '—'; xyz.textContent = '—';
  document.getElementById('elvtip').hidden = true;
  mask.hidden = false;
  var url = 'https://api.open-meteo.com/v1/forecast?latitude=' + lat.toFixed(4)
    + '&longitude=' + lng.toFixed(4) + '&current=temperature_2m&forecast_days=1';
  fetch(url).then(function(r){
    if (!r.ok) throw new Error('HTTP ' + r.status);
    return r.json();
  }).then(function(j){
    if (typeof j.elevation !== 'number') throw new Error('no elevation');
    var z = Math.round(j.elevation);
    var x = lng.toFixed(6), y = lat.toFixed(6);
    num.textContent = String(z);
    xyz.textContent = x + ',' + y + ',' + z;
    window.__kmlensElvDone = true;
  }).catch(function(e){
    num.textContent = '載入失敗';
    elvTip('網絡不可達或服務不可用——可稍後重試');
    window.__kmlensElvDone = true;
  });
}
(function(){
  var m = document.getElementById('elvmask'); if (!m) return;
  document.getElementById('elvx').onclick = elvClose;
  m.addEventListener('click', function(e){ if (e.target === m) elvClose(); });
  /* 點數值複製：海拔行複製純數值，x,y,z 行複製整串 */
  ['elvnum','elvxyz'].forEach(function(id){
    var el = document.getElementById(id); if (!el) return;
    el.addEventListener('click', function(){
      if (el.textContent && el.textContent !== '—') elvCopy(el.textContent, id === 'elvnum' ? '海拔(m)' : 'x,y,z');
    });
  });
  /* Esc 關閉：街景/Key/氣溫彈框優先 */
  document.addEventListener('keydown', function(e){
    if (e.key !== 'Escape') return;
    var ids = ['svkeymask','svmask','wxmask'], i;
    for (i = 0; i < ids.length; i++){
      var o = document.getElementById(ids[i]);
      if (o && !o.hidden) return;
    }
    if (!m.hidden) elvClose();
  });
})();
</script>
</body>""", '51-5')

# R94（51 節）永久斷言：海拔入口/彈框/複製/數據源缺一即攔
for pat in [r'id="elvmask"', r'id="elvdlg"', r'id="elvnum"', r'id="elvxyz"', r'id="elvtip"',
            r'查看海拔', r'function elvOpen\(', r'function elvClose\(', r'function elvCopy\(',
            r'elvRow\.onclick', r'kmlCopyText\(s\)', r"\['elvnum','elvxyz'\]",
            r'api\.open-meteo\.com/v1/forecast', r'j\.elevation', r'mh = 300']:
    if not re.search(pat, t): raise SystemExit('R94 51 節海拔補丁缺失: ' + pat)
# R94 順序斷言：新增標註 → 查看海拔 → 查看氣溫 → 街景
# 注意：51-3 插入 elvRow 後全文索引已後移，必須在此重新取四個索引（不可復用 R90 的舊值）
_i_note = t.find('menu.appendChild(noteRow);')
_i_elv = t.find('menu.appendChild(elvRow);')
_i_wx = t.find('menu.appendChild(wxRow);')
_i_sv = t.find('menu.appendChild(svRow);')
if not (_i_note < _i_elv < _i_wx < _i_sv):
    raise SystemExit('R94：海拔入口須排在氣溫前（note=%d elv=%d wx=%d sv=%d）' % (_i_note, _i_elv, _i_wx, _i_sv))
# R94 反斷言：海拔服務不得引入額外 Key/服務或另起複製鏈
if re.search(r'api\.openweathermap\.org|open-elevation\.com|opentopodata\.org', t):
    raise SystemExit('R94：海拔服務不得引入額外 Key/服務')

out.write_text(t, encoding='utf-8')
print('OK -> %s (%d bytes)' % (out, out.stat().st_size))
PY
