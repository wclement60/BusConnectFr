const fs = require('fs');
const sharp = require('/Users/weibel/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules/sharp');
const dir = __dirname;
const regions = JSON.parse(fs.readFileSync(dir + '/france-regions.geojson'));
const cities = JSON.parse(fs.readFileSync(dir + '/cities-coordinates.json'));
const project = (lon, lat) => [130 + (lon + 5.2) * 78, 40 + (51.3 - lat) * 114];
const paths = [];
for (const f of regions.features) {
  if (Number(f.properties.code) < 10) continue;
  const polygons = f.geometry.type === 'MultiPolygon' ? f.geometry.coordinates : [f.geometry.coordinates];
  for (const polygon of polygons) {
    paths.push(polygon.map(ring => ring.map((c,i) => {
      const [x,y] = project(c[0],c[1]);
      return `${i ? 'L' : 'M'}${x.toFixed(2)},${y.toFixed(2)}`;
    }).join(' ') + 'Z').join(' '));
  }
}
const labels = {
  'Brest':[-12,-18,'end'], 'Rennes':[-12,26,'end'], 'Lille':[15,0,'start'],
  'Amiens':[-16,-14,'end'], 'Beauvais':[-22,32,'end'],
  'Le Havre':[-15,-20,'end'], 'Angers':[-15,28,'end'], 'Le Mans':[15,-10,'start'],
  'Bourges':[15,26,'start'], 'Montbéliard':[15,0,'start'],
  'Bordeaux':[-15,0,'end'], 'Perpignan':[-15,25,'end'],
  'Marseille':[-15,-20,'end'], 'Nice':[15,-10,'start']
};
let svg = `<svg xmlns="http://www.w3.org/2000/svg" width="1500" height="1180" viewBox="0 0 1500 1180"><rect width="1500" height="1180" fill="#061022"/><g fill="#173349" stroke="#173349" stroke-width="1">${paths.map(d=>`<path d="${d}"/>`).join('')}</g>`;
for (const c of cities) {
  const [x,y]=project(c.longitude,c.latitude);
  svg+=`<circle cx="${x}" cy="${y}" r="4" fill="#3fe2ff"/>`;
  if (labels[c.name]) {
    const [dx,dy,anchor]=labels[c.name];
    svg+=`<text x="${x+dx}" y="${y+dy}" text-anchor="${anchor}" fill="#ffffff" font-family="Arial" font-size="25" font-weight="bold">${c.name}</text>`;
  }
}
svg+='</svg>';
fs.writeFileSync(dir + '/map-reference.svg', svg);
sharp(Buffer.from(svg)).png().toFile(dir + '/map-reference.png').then(()=>console.log('Geographic reference rendered: 33 locations from official commune coordinates.'));
