// 构造最小 Point .shp（与 ViewIntentTest 同构）并调用 shpjs 验证 zip 链路
const fs = require('fs');
function minimalPointShp(points){
  const header = Buffer.alloc(100);
  header.writeUInt32BE((100 + points.length*28)/2, 24);
  header.writeInt32LE(1000, 28);
  header.writeInt32LE(1, 32);
  header.writeDoubleLE(Math.min(...points.map(p=>p[0])), 36);
  header.writeDoubleLE(Math.min(...points.map(p=>p[1])), 44);
  header.writeDoubleLE(Math.max(...points.map(p=>p[0])), 52);
  header.writeDoubleLE(Math.max(...points.map(p=>p[1])), 60);
  const body = [];
  points.forEach((p,i)=>{
    const r = Buffer.alloc(28);
    r.writeUInt32BE(i+1,0); r.writeUInt32BE(10,4);
    r.writeInt32LE(1,8); r.writeDoubleLE(p[0],12); r.writeDoubleLE(p[1],20);
    body.push(r);
  });
  return Buffer.concat([header, ...body]);
}
const shp = minimalPointShp([[113.7544,23.0207],[113.3245,23.1066]]);
fs.writeFileSync('pts.shp', shp);
console.log('shp bytes', shp.length);
