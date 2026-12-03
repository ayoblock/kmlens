#!/usr/bin/env bash
# ============ 转换层冒烟：L0+L1 全格式 --convert 管道 ============
# 用 ogr2ogr 从内核 sample.kml 生成各格式测试数据，再逐个经 kmlens --convert 验证。
# 用法：bash scripts/smoke.sh
set -uo pipefail
cd "$(dirname "$0")/.."

export PKG_CONFIG_PATH="$PWD/pkgconfig:${PKG_CONFIG_PATH:-}"
# 唯一临时目录（沙箱 shim 会拦 rm，用唯一目录避免残留脏文件）
OUT=$(mktemp -d /tmp/kmlens-smoke.XXXXXX)
mkdir -p "$OUT"
SRC="assets/kmlens/data/sample.kml"
BIN=target/release/kmlens

[[ -x "$BIN" ]] || { echo "先 bash scripts/build.sh --no-deb"; exit 1; }
cp "$SRC" "$OUT/sample.kml"

echo "== 生成测试数据集 =="
ogr2ogr -f GPKG "$OUT/sample.gpkg" "$OUT/sample.kml" 2>/dev/null
ogr2ogr -f GML "$OUT/sample.gml" "$OUT/sample.kml" 2>/dev/null
ogr2ogr -f SQLite "$OUT/sample.sqlite" "$OUT/sample.kml" 2>/dev/null
ogr2ogr -f GeoJSONSeq "$OUT/sample.geojsonl" "$OUT/sample.kml" 2>/dev/null

# 用系统 python（带 osgeo）确定性生成 shp/kmz/shp.zip/gpx/tab/csv/wkt
OS_PY=/usr/bin/python3
"$OS_PY" - <<PY
import os, csv, io, zipfile, subprocess
os.chdir("$OUT")
from osgeo import ogr, osr

def make_shp(name, geom_type, rows, with_srs=True, fields=(("name", ogr.OFTString),)):
    drv = ogr.GetDriverByName("ESRI Shapefile")
    srs = None
    if with_srs:
        srs = osr.SpatialReference(); srs.ImportFromEPSG(4326)
    ds = drv.CreateDataSource(f"{name}.shp")
    lyr = ds.CreateLayer(name, srs, geom_type)
    for fname, ftype in fields:
        lyr.CreateField(ogr.FieldDefn(fname, ftype))
    for geom_wkt, attrs in rows:
        feat = ogr.Feature(lyr.GetLayerDefn())
        for (fname, _), val in zip(fields, attrs):
            feat.SetField(fname, val)
        feat.SetGeometry(ogr.CreateGeometryFromWkt(geom_wkt))
        lyr.CreateFeature(feat)
    ds = None

make_shp("mark", ogr.wkbPoint, [
    ("POINT (114.0603 22.547)", ("深圳展览馆",)),
    ("POINT (113.7518 23.0207)", ("东莞国贸",)),
    ("POINT (113.3245 23.1066)", ("广州塔",)),
])
make_shp("track", ogr.wkbLineString, [
    ("LINESTRING (114.06 22.55, 113.75 23.02, 113.32 23.11)", ("示例轨迹",)),
])
# area 故意不带 SRS（无 .prj），验证无声明坐标系时的降级路径
make_shp("area", ogr.wkbPolygon, [
    ("POLYGON ((113.9 22.6, 114.1 22.6, 114.1 22.7, 113.9 22.7, 113.9 22.6))", ("示例区域",)),
], with_srs=False)

with zipfile.ZipFile("sample.kmz", "w", zipfile.ZIP_DEFLATED) as z:
    z.write("sample.kml", "doc.kml")
with zipfile.ZipFile("mark.shp.zip", "w", zipfile.ZIP_DEFLATED) as z:
    for ext in ("shp", "shx", "dbf", "prj"):
        if os.path.exists(f"mark.{ext}"):
            z.write(f"mark.{ext}")

# 点图层探测 + GPX/TAB（GPKG 层几何类型为通用 Geometry，GPX 需 -nlt POINT 强制）
ds = ogr.Open("sample.gpkg")
point_layer = None
for i in range(ds.GetLayerCount()):
    lyr = ds.GetLayerByIndex(i)
    f = lyr.GetNextFeature()
    g = f.GetGeometryRef() if f else None
    if g and g.GetGeometryType() in (ogr.wkbPoint, ogr.wkbPoint25D, ogr.wkbMultiPoint, ogr.wkbMultiPoint25D):
        point_layer = lyr.GetName()
        break
ds = None
if point_layer:
    subprocess.run(["ogr2ogr", "-f", "GPX", "sample.gpx", "sample.gpkg", point_layer, "-nlt", "POINT"],
                   capture_output=True)
    subprocess.run(["ogr2ogr", "-f", "MapInfo File", "sample.tab", "sample.gpkg", point_layer],
                   capture_output=True)
else:
    print("  （无点图层，跳过 GPX/TAB）")

# csv（WKT 几何列形态，即 QGIS 导出默认）与 .wkt 文本
r = subprocess.run(["ogr2ogr", "-f", "CSV", "/vsistdout/", "sample.gpkg", "-lco", "GEOMETRY=AS_WKT"],
                   capture_output=True, text=True)
rows = list(csv.reader(io.StringIO(r.stdout)))
if rows:
    header = [h.strip().lower() for h in rows[0]]
    with open("sample.csv", "w", newline="") as f:
        csv.writer(f).writerows(rows)
    wi = next((i for i, h in enumerate(header) if h.startswith("wkt") or h == "geom"), None)
    if wi is not None:
        with open("sample.wkt", "w") as f:
            for row in rows[1:]:
                if len(row) > wi and row[wi].strip():
                    f.write(row[wi].strip() + "\n")

# ---- L2：GeoTIFF（深圳一带，3 波段）----
from osgeo import gdal
drv = gdal.GetDriverByName("GTiff")
ds = drv.Create("sample.tif", 256, 256, 3, gdal.GDT_Byte)
srs = osr.SpatialReference(); srs.ImportFromEPSG(4326)
ds.SetGeoTransform((113.9, 0.0008, 0, 22.7, 0, -0.0008))
ds.SetProjection(srs.ExportToWkt())
row = bytearray(((x * 7 + x * 3) % 256) for x in range(256))
for b in range(3):
    ds.GetRasterBand(b + 1).WriteRaster(0, 0, 256, 256, bytes(row), buf_type=gdal.GDT_Byte)
ds.FlushCache(); ds = None

# ---- L2：栅格 MBTiles（z=10 一片深圳瓦片，TMS y 翻转后由宿主服务）----
import sqlite3, struct, zlib
def tile_png(w=256, h=256):
    def chunk(t, d):
        c = t + d
        return struct.pack(">I", len(d)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)
    raw = b""
    for y in range(h):
        raw += b"\x00" + bytes(bytearray((x * 2 + y) % 256 for x in range(w)))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
mb = sqlite3.connect("sample.mbtiles")
mb.executescript("CREATE TABLE metadata (name text, value text);"
                 "CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);")
mb.executemany("INSERT INTO metadata VALUES (?,?)",
               [("name", "smoke"), ("format", "png"), ("minzoom", "10"), ("maxzoom", "10"),
                ("bounds", "113.9,22.5,114.1,22.7"), ("version", "1.1"), ("type", "baselayer")])
z10 = 10
tms_row = (2 ** z10 - 1) - 419   # google y≈419 对应深圳 z10
mb.execute("INSERT INTO tiles VALUES (?,?,?,?)", (z10, 842, tms_row, tile_png()))
mb.commit(); mb.close()

# ---- L3：.qgs 工程（矢量×2 + 栅格 + WMS + 丢失层）+ .qgz ----
QGS = """<!DOCTYPE qgis>
<qgis version="3.34" projectname="smoke">
<projectlayers>
<maplayer><layername>标记点</layername><provider>ogr</provider><datasource>./mark.shp|layername=Markers|geometrytype=Point</datasource></maplayer>
<maplayer><layername>轨迹</layername><provider>ogr</provider><datasource>./track.shp|layername=Track</datasource></maplayer>
<maplayer><layername>底图影像</layername><provider>gdal</provider><datasource>./sample.tif</datasource></maplayer>
<maplayer><layername>网络图层</layername><provider>wms</provider><datasource>WMS;url=https://localhost/wms;layers=probe;styles=;format=image/png;crs=EPSG:4326</datasource></maplayer>
<maplayer><layername>丢失层</layername><provider>ogr</provider><datasource>./missing.geojson</datasource></maplayer>
</projectlayers>
</qgis>
"""
with open("sample.qgs", "w") as f:
    f.write(QGS)
with zipfile.ZipFile("sample.qgz", "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("smoke.qgs", QGS)

print("数据集：", sorted(f for f in os.listdir(".") if ".out." not in f))
PY

echo ""
echo "== 逐格式 --convert 冒烟 =="
pass=0; fail=0
check() {
    local f="$1" kind="$2"
    [[ -f "$OUT/$f" ]] || { echo "  SKIP  $f（未生成）"; return; }
    if "$BIN" --convert "$OUT/$f" > "$OUT/$f.out.json" 2> "$OUT/$f.out.err"; then
        local n
        if [[ "$kind" == "seq" ]]; then
            n=$(wc -l < "$OUT/$f.out.json" | tr -d ' ')
        else
            n=$(python3 -c "import json;print(len(json.load(open('$OUT/$f.out.json')).get('features',[])))" 2>/dev/null || echo '?')
        fi
        echo "  PASS  $f（$n 要素）"
        pass=$((pass+1))
    else
        echo "  FAIL  $f：$(head -c 200 "$OUT/$f.out.err")"
        fail=$((fail+1))
    fi
}

# L2/L3 产物为 JSON 摘要：按 kind 与关键字段断言
check_summary() {
    local f="$1" kind="$2" expect="$3"
    [[ -f "$OUT/$f" ]] || { echo "  SKIP  $f（未生成）"; return; }
    if "$BIN" --convert "$OUT/$f" > "$OUT/$f.out.json" 2> "$OUT/$f.out.err" \
       && python3 -c "
import json,sys
d = json.load(open('$OUT/$f.out.json'))
assert d.get('kind') == '$kind', f'kind={d.get(\"kind\")}'
$expect
" 2> "$OUT/$f.out.assert"; then
        echo "  PASS  $f（$kind）"
        pass=$((pass+1))
    else
        echo "  FAIL  $f：$(head -c 200 "$OUT/$f.out.err" 2>/dev/null) $(head -c 200 "$OUT/$f.out.assert" 2>/dev/null)"
        fail=$((fail+1))
    fi
}

check sample.kml direct
check sample.kmz kmz
check sample.geojsonl seq
check sample.gpkg merge
check sample.gml merge
check sample.sqlite merge
check sample.tab merge
check sample.gpx merge
check mark.shp merge
check mark.shp.zip merge
check track.shp merge
check area.shp merge
check sample.csv merge
check sample.wkt merge

check_summary sample.tif image 'assert d["url"].startswith("kmlens://raster/"); assert d["bounds"][0][0] < d["bounds"][1][0];'
check_summary sample.mbtiles tiles 'assert d["url"].startswith("kmlens://mbtiles/"); assert d["maxZoom"] == 10;'
check_summary sample.qgs multi 'assert len(d["items"]) == 3, d; kinds=sorted(i["kind"] for i in d["items"]); assert kinds == ["image","vector","vector"], kinds;'
# R45：默认只载数据层（wms 底图跳过；image 保留）
check_summary sample.qgz multi 'assert len(d["items"]) == 3, d; kinds=sorted(i["kind"] for i in d["items"]); assert kinds == ["image","vector","vector"], kinds;'
# R45：底图开关——KMLENS_QGIS_BASEMAP=1 时 WMS 载入
KMLENS_QGIS_BASEMAP=1 "$BIN" --convert "$OUT/sample.qgz" > "$OUT/sample.qgz.bm.out.json" 2>/dev/null
python3 -c "
import json,sys
d = json.load(open(sys.argv[1]))
kinds = sorted(i['kind'] for i in d['items'])
assert kinds == ['image','vector','vector','wms'], kinds
assert '網絡底圖' not in (d.get('note') or ''), d.get('note')
" "$OUT/sample.qgz.bm.out.json" && echo "  PASS  sample.qgz 底图开关（KMLENS_QGIS_BASEMAP=1 → 含 wms）" && pass=$((pass+1)) || { echo "  FAIL  sample.qgz 底图开关"; fail=$((fail+1)); }

echo ""
echo "结果：$pass 通过 / $fail 失败（数据在 $OUT）"
[[ $fail -eq 0 ]]
