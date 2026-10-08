import path from 'node:path';
import { fileURLToPath } from 'node:url';
const ROOT=path.dirname(fileURLToPath(import.meta.url));
export default async ({project,text,rect,path,frame,media,icon})=>{
const W=1920,H=1080,B=60/128,D=6*B;
const C={ink:'#112B3A',navy:'#0B1E2C',paper:'#F7FAFD',white:'#FFFFFF',cyan:'#06B6D4',blue:'#4196E8',pink:'#EC4899',muted:'#718792',line:'#E1EBF1',pale:'#E9F5FA'};
const p=await project({dir:path.join(ROOT,'busconnect15'),size:'1920x1080',fps:60,background:C.paper});
const logo=await p.add(path.join(ROOT,'busconnect-logo.png'));
const k=(property,points)=>({property,keyframes:points.filter((p,i)=>i===points.length-1||p[0]!==points[i+1][0]).map(([at,value,easing])=>({at,value,easing:easing||'house'}))});
const a=(property,from,to,duration,at=0,easing='house')=>({property,from,to,at,duration,easing});
const R=(x,y,w,h,fill,ex={})=>rect({x,y,width:w,height:h,fill,...ex});
const T=(s,x,y,size,color=C.ink,ex={})=>text(s,{x,y,width:1700,height:size*1.28,fontFamily:'Inter',fontWeight:700,fontSize:size,letterSpacing:-size*.044,lineHeight:1,color,...ex});
const L=(s,x,y,color=C.muted,ex={})=>T(s,x,y,20,color,{fontWeight:400,letterSpacing:.4,height:55,...ex});
const F=(x,y,w,h,children,ex={})=>frame({x,y,width:w,height:h,layout:'none',origin:'center',...ex},children);
const I=(name,x,y,size,color=C.ink,ex={})=>icon(name,{x,y,size,color,strokeWidth:2.2,...ex});
const circ=(x,y,s,fill,ex={})=>R(x,y,s,s,fill,{radius:s/2,...ex});
const grad={kind:'linear',angle:90,stops:[{offset:0,color:C.cyan},{offset:.52,color:C.blue},{offset:1,color:C.pink}]};
const logoAt=(x,y,w,ex={})=>media({file:logo,x,y,width:w,height:w*396/1022,fit:'contain',...ex});
const shadow={x:0,y:20,blur:40,color:'#10293818'};
const card=(x,y,w,h,ex={})=>R(x,y,w,h,C.white,{radius:32,shadow,...ex});
const header=(label,dark=false)=>[logoAt(90,52,192),L(label,1180,76,dark?'#A5BDCA':C.muted,{width:650,align:'right',fontSize:17,letterSpacing:1.2})];
const foot=(live=false,dark=false)=>[L('Présentation animée · données de démonstration',90,1019,dark?'#A5BDCA':C.muted,{fontSize:17}),...(live?[L('Temps réel selon les réseaux et données disponibles',1190,1019,dark?'#A5BDCA':C.muted,{fontSize:17,width:640,align:'right'})]:[])];
const en=(delay=0,offset=90)=>[k('offsetY',[[0,offset],[delay,offset],[delay+.6,0]]),k('opacity',[[0,0],[delay,0],[delay+.15,1]])];
const badge=(label,x,y,color=C.cyan,w=66)=>F(x,y,w,54,[R(0,0,w,54,color,{radius:14}),T(label,0,7,29,C.white,{width:w,align:'center',letterSpacing:0})]);
const busMarker=(x,y,sz=64)=>F(x,y,sz,sz,[R(0,0,sz,sz,C.cyan,{radius:sz*.27,shadow:{x:0,y:8,blur:20,color:'#06B6D450'}}),I('bus-front',sz*.19,sz*.19,sz*.62,C.white)]);
const line=(d,x,y,w,h,color,width=8,ex={})=>path({d,x,y,width:w,height:h,stroke:{color,width,cap:'round'},...ex});
const chip=(s,x,y,w,color=C.cyan,ex={})=>F(x,y,w,70,[card(0,0,w,70,{radius:35}),circ(24,29,12,color),L(s,49,21,C.ink,{fontSize:24})],ex);
const routeD='M 35 440 L 225 440 Q 275 440 275 390 L 275 315 Q 275 265 325 265 L 510 265 Q 560 265 560 215 L 560 155 Q 560 105 610 105 L 825 105';

// Sample the exact rounded route into editable position keyframes.
const rp=[[115,555]];
const seg=(x,y)=>rp.push([x,y]);
const quad=(cx,cy,x,y)=>{let q=rp[rp.length-1];for(let j=1;j<=16;j++){let u=j/16,v=1-u;rp.push([v*v*q[0]+2*v*u*cx+u*u*x,v*v*q[1]+2*v*u*cy+u*u*y]);}};
seg(305,555);quad(355,555,355,505);seg(355,430);quad(355,380,405,380);seg(590,380);quad(640,380,640,330);seg(640,270);quad(640,220,690,220);seg(905,220);
const lengths=[0];for(let i=1;i<rp.length;i++)lengths.push(lengths[i-1]+Math.hypot(rp[i][0]-rp[i-1][0],rp[i][1]-rp[i-1][1]));
const journey=[];for(let i=0;i<=90;i++){let time=D*i/90,dist=lengths.at(-1)*(.12+.76*i/90),j=1;while(j<lengths.length-1&&lengths[j]<dist)j++;let u=(dist-lengths[j-1])/(lengths[j]-lengths[j-1]);journey.push([time,rp[j-1][0]+(rp[j][0]-rp[j-1][0])*u-44,rp[j-1][1]+(rp[j][1]-rp[j-1][1])*u-44]);}

function departureCard(w=1000){
 const n=[card(0,0,w,520),L('PROCHAINS PASSAGES',36,30,C.muted,{fontSize:18}),T('Gare',36,66,47),I('star',w-78,52,34,C.pink),R(36,140,w-72,2,C.line)];
 const rows=[['A','Centre-ville','À l’heure','2',C.cyan],['B','Université','À l’heure','7',C.blue],['C','Parc des expositions','+2 min','12',C.pink]];
 rows.forEach((v,i)=>n.push(F(36,168+i*112,w-72,97,[badge(v[0],0,7,v[4]),T(v[1],93,4,31,C.ink,{width:w-295}),L(v[2],94,48,i===2?C.pink:C.muted,{fontSize:20}),T(v[3],w-232,0,49,C.ink,{width:94,align:'right'}),L('min',w-124,27,C.muted,{fontSize:21}),...(i<2?[R(93,99,w-165,1,C.line)]:[])],{animate:en(.15+i*.10,42)})));
 return n;
}
function phoneNodes(){
 const n=[R(0,0,430,832,'#98AAB4',{radius:62,shadow:{x:0,y:25,blur:60,color:'#17384F33'}}),R(5,5,420,822,C.ink,{radius:58}),R(13,13,404,806,C.paper,{radius:50}),L('9:41',39,33,C.ink,{fontSize:15,fontWeight:700}),R(157,25,116,30,C.ink,{radius:15}),I('wifi',342,34,19),logoAt(38,90,150),I('bell',353,111,23),T('On y va ?',35,181,34),R(34,238,362,55,C.white,{radius:18}),I('search',51,255,21,C.muted),L('Une ligne, un arrêt…',86,255,C.muted,{fontSize:17})];
 n.push(R(33,316,364,195,C.white,{radius:23}),L('PROCHAIN PASSAGE',52,335,C.muted,{fontSize:13}),T('Gare',52,362,30),badge('A',53,415,C.cyan,48),T('Centre-ville',115,416,21,C.ink,{width:178}),T('2',318,410,37,C.cyan,{width:65}),L('min',346,430,C.muted,{fontSize:13}));
 n.push(R(33,529,364,183,'#E4F0F5',{radius:23}),line('M 0 93 L 91 93 Q 110 93 110 74 L 110 40 L 224 40 Q 245 40 245 20 L 280 20',54,558,290,120,C.blue,7),circ(54,643,16,C.white),circ(290,566,16,C.white),busMarker(173,572,48),L('Plan interactif',53,543,C.ink,{fontSize:14,fontWeight:700}));
 n.push(R(14,730,402,71,C.white,{radius:25}),I('house',73,747,24,C.cyan),I('map',202,747,24,C.muted),I('star',332,747,24,C.muted),L('Accueil',63,777,C.cyan,{fontSize:11}),L('Plan',203,777,C.muted,{fontSize:11}),L('Favoris',323,777,C.muted,{fontSize:11}),R(151,806,128,5,C.ink,{radius:3}));
 return n;
}
// 01 — A branded product reveal with a flying device and matching route arcs.
{
 const n=[R(0,0,W,H,C.paper),R(1050,30,880,940,{kind:'radial',stops:[{offset:0,color:'#D9E9FC'},{offset:1,color:C.paper}]}),...header('VOS TRAJETS, SIMPLEMENT')];
 n.push(line('M 0 500 C 430 500 130 100 510 100 C 860 100 560 700 1030 700',875,80,1040,820,'#EC48991C',30,{animate:[a('offsetY',45,-45,D,0,'linear')]}));
 n.push(T('Vos trajets.',85,268,147,C.ink,{width:1010,animate:en(0,120)}),T('En plus',85,413,147,C.ink,{width:950,animate:en(.1,120)}),T('simple.',82,551,191,C.cyan,{width:1050,animate:en(.2,140)}));
 n.push(L('Les bons repères. Au bon moment.',94,815,C.muted,{fontSize:30,animate:en(.38,50)}));
 n.push(F(1220,126,430,832,phoneNodes(),{animate:[k('offsetY',[[0,950],[.85,0],[2.35,-12],[D,-60]]),k('rotation',[[0,-18],[.85,5],[D,-3]]),k('scale',[[0,.72],[.85,1],[D,1.02]])]}));
 n.push(chip('Votre bus dans 2 min',1076,706,445,C.cyan,{animate:[k('offsetX',[[0,760],[.8,760],[1.3,0],[D,-40]]),k('offsetY',[[0,0],[1.3,0],[D,-15]])]}));
 n.push(...foot());p.compose(n,{at:0,dur:D,name:'01 Vos trajets simplifies'});
}
// 02 — The departure number becomes the scene; UI rows cascade on the beat.
{
 const n=[R(0,0,W,H,C.paper),R(0,0,650,H,'#EAF7FB'),...header('01 / PROCHAINS PASSAGES')];
 n.push(T('Le prochain.',85,205,91,C.ink,{width:720,animate:en(0,70)}),T('En un regard.',85,303,85,C.ink,{width:730,animate:en(.1,80)}));
 n.push(T('2',76,410,356,C.cyan,{width:530,animate:[k('scale',[[0,1.75],[.58,1],[D,1]]),...en(0,60)]}),T('min',335,630,73,C.ink,{width:240,animate:en(.26,55)}));
 n.push(L('Votre prochain bus.',96,815,C.muted,{fontSize:29,animate:en(.35,35)}));
 n.push(F(791,266,1020,520,departureCard(1020),{animate:[k('offsetX',[[0,1300],[.67,0],[D,-20]]),k('rotation',[[0,8],[.67,-2],[D,0]])]}));
 n.push(chip('Temps réel',1505,178,270,C.cyan,{animate:en(.32,40)}));
 n.push(...foot(true));p.compose(n,{at:D,dur:D,name:'02 Prochains passages'});
}
// 03 — A line draws itself; the bus follows it through the city.
{
 const n=[R(0,0,W,H,C.navy),...header('02 / PLAN INTERACTIF',true)];
 n.push(T('Il est',88,318,165,C.white,{width:690,animate:en(0,120)}),T('là.',82,474,220,C.cyan,{width:650,animate:en(.14,150)}),L('Votre bus, sur la carte.',94,774,'#A5BDCA',{fontSize:28,animate:en(.25,45)}));
 const map=[R(0,0,1060,770,'#102B3B',{radius:45})];
 for(let r=0;r<5;r++)for(let c=0;c<7;c++)map.push(R(25+c*151,25+r*149,122,118,(r+c)%5===0?'#173F43':'#153446',{radius:17}));
 map.push(line('M 840 -20 C 730 160 930 380 735 790',0,0,1060,770,'#1B5877',55));
 map.push(L('CENTRE-VILLE',60,95,'#416577',{fontSize:18,letterSpacing:3}),L('PARC',686,590,'#416577',{fontSize:18,letterSpacing:3}));
 map.push(line(routeD,80,115,870,515,'#061724',22));
 map.push(F(80,115,890,555,[line(routeD,0,0,870,515,C.cyan,10)],{reveal:{from:'left',duration:1.10,easing:'house'}}));
 for(const [i,x,y]of [[0,115,555],[1,355,430],[2,640,290],[3,905,220]])map.push(circ(x-9,y-9,18,C.white,{animate:[k('scale',[[0,0],[.15+i*.15,0],[.46+i*.15,1]])]}));
 map.push(F(0,0,88,88,[circ(0,0,88,'#06B6D42B'),busMarker(12,12,64)],{animate:[k('offsetX',journey.map(q=>[q[0],q[1],'linear'])),k('offsetY',journey.map(q=>[q[0],q[2],'linear']))]}));
 map.push(F(56,650,470,79,[R(0,0,470,79,C.white,{radius:22}),badge('A',14,12,C.cyan,56),T('Centre-ville',89,10,25),L('Prochain arrêt : Gare',89,43,C.muted,{fontSize:17})],{animate:en(.48,30)}));
 n.push(F(771,155,1060,770,map,{clip:true,radius:45,animate:[k('scale',[[0,.86],[.65,1],[D,1.04]]),k('rotation',[[0,8],[.65,0],[D,-1]])]}));
 n.push(...foot(true,true));p.compose(n,{at:2*D,dur:D,name:'03 Votre bus sur la carte'});
}
// 04 — Useful, familiar cards become a personal daily rhythm.
{
 const n=[R(0,0,W,H,C.paper),R(920,0,1000,H,{kind:'radial',stops:[{offset:0,color:'#FBE8F4'},{offset:1,color:C.paper}]}),...header('03 / MES TRAJETS & INFO TRAFIC')];
 n.push(T('Vos repères.',88,255,128,C.ink,{width:920,animate:en(0,100)}),T('En un',88,390,128,C.ink,{width:890,animate:en(.1,100)}),T('geste.',82,518,187,C.pink,{width:850,animate:en(.2,120)}));
 n.push(F(92,778,460,82,[R(0,0,460,82,C.white,{radius:41}),I('star',22,21,38,C.pink),L('Gardez l’essentiel.',85,24,C.ink,{fontSize:27})],{animate:en(.4,50)}));
 let fav=[card(0,0,815,350),L('MES TRAJETS',35,27,C.muted,{fontSize:17}),I('star',743,29,34,C.pink),badge('A',35,76,C.cyan),T('Centre-ville',125,77,31,C.ink,{width:600}),L('Départ',35,158,C.muted,{fontSize:19}),T('Gare',35,187,36,C.ink,{width:350}),T('08:12',599,179,46,C.ink,{width:180,align:'right'}),R(35,253,745,62,'#E9F8F2',{radius:16}),I('radio',56,271,27,'#188761'),L('Votre bus arrive dans 2 min',102,270,'#188761',{fontSize:24,fontWeight:700})];
 n.push(F(957,233,815,350,fav,{animate:[k('rotation',[[0,-9],[.68,-3],[D,-2]]),k('offsetX',[[0,1100],[.68,0],[D,-12]]),k('scale',[[0,.75],[.68,1],[D,1]])]}));
 n.push(F(1030,649,775,164,[card(0,0,775,164),R(26,32,96,96,'#FCE9F4',{radius:25}),I('bell-ring',51,57,45,C.pink),T('Info trafic',149,30,35),L('Les infos utiles pour vos lignes.',150,83,C.muted,{fontSize:23})],{animate:[k('offsetX',[[0,1100],[.45,1100],[1.03,0],[D,-36]]),k('rotation',[[0,6],[1.03,3],[D,1]])]}));
 n.push(...foot(true));p.compose(n,{at:3*D,dur:D,name:'04 Vos reperes'});
}
// 05 — Brand promise with rapid typographic match cuts.
for(let j=0;j<2;j++){
 const dur=2*B,ink=j?C.white:C.ink;
 let n=[R(0,0,W,H,j?C.navy:C.paper),...header('LE QUOTIDIEN, EN PLUS SIMPLE',j===1)];
 n.push(T(j?'Mieux':'Moins',83,244,213,ink,{width:1700,animate:en(0,100)}));
 n.push(T(j?'bouger.':'chercher.',76,475,j?250:240,j?C.cyan:C.pink,{width:1780,animate:[k('offsetX',[[0,350],[.35,0],[dur,-15]]),k('opacity',[[0,0],[.09,1]])]}));
 n.push(I(j?'arrow-up-right':'search',1535,197,178,j?C.pink:C.cyan,{animate:[k('scale',[[0,.5],[.3,1],[dur,1.06]])]}));
 p.compose(n,{at:4*D+j*dur,dur,name:j?'05 Mieux bouger':'05 Moins chercher'});
}
// 06 — The real Bus Connect logo owns the final frame.
{
 const dur=4*B;
 let n=[R(0,0,W,H,C.paper)];
 for(let i=0;i<5;i++)n.push(path({d:'M 0 210 C 350 -160 460 510 760 210 C 1120 -140 1200 510 1515 210',x:205,y:80+i*132,width:1520,height:500,stroke:{width:2,color:i%2?'#EC48991C':'#06B6D41D'},animate:[a('offsetX',-60+i*15,30-i*12,dur)]}));
 n.push(F(438,175,1044,405,[logoAt(0,0,1044)],{animate:[k('scale',[[0,.58],[.6,1.04],[.85,1],[dur,1]]),k('opacity',[[0,0],[.15,1]])]}));
 n.push(T('Moins chercher. Mieux bouger.',140,640,71,C.ink,{width:1640,align:'center',animate:en(.2,70)}));
 n.push(F(644,798,632,93,[R(0,0,632,93,grad,{radius:46}),T('Découvrez Bus Connect',24,25,30,C.white,{width:540,align:'center',letterSpacing:-.7}),I('arrow-up-right',556,29,35,C.white)],{animate:en(.35,55)}));
 n.push(L('busconnect.fr',610,930,C.muted,{fontSize:26,width:700,align:'center',animate:en(.46,25)}));
 p.compose(n,{at:28*B,dur,name:'06 Bus Connect'});
}
p.compose(R(0,1073,1920,7,grad,{animate:[a('scaleX',.0001,1,15,0,'linear')]}),{at:0,dur:15,name:'Brand progress'});
const soundtrack=await p.add(path.join(ROOT,'audio','busconnect-15s.wav'));
p.cut(soundtrack,{at:0,from:0,dur:15});
for(const [i,t]of [1.55,4.1,7.1,9.9,12.6,14.4].entries())await p.frame(t,'renders/0'+(i+1)+'.png');
if(process.env.RENDER==='1')await p.render('renders/Bus-Connect-15s.mp4',{bitrate:16000000,concurrency:3,shards:6});
};
