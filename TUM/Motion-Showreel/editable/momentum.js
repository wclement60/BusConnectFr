import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const ROOT = path.dirname(fileURLToPath(import.meta.url));
export default async ({project, text, rect, path, frame}) => {
 const W=1920,H=1080,B=60/128,D=6*B;
 const C={ink:'#101210',paper:'#F1F0E8',lime:'#D5FF3F',red:'#FF4B32',blue:'#4768FF',gray:'#777D72'};
 const p=await project({dir:path.join(ROOT,'momentum'),size:'1920x1080',fps:60,background:C.ink});
 const k=(property,points)=>({property,keyframes:points.filter((p,i)=>i===points.length-1||p[0]!==points[i+1][0]).map(([at,value,easing])=>({at,value,easing:easing||'house'}))});
 const a=(property,from,to,duration,at=0,easing='house')=>({property,from,to,at,duration,easing});
 const R=(x,y,w,h,fill,extra={})=>rect({x,y,width:w,height:h,fill,...extra});
 const T=(s,x,y,size,color=C.paper,extra={})=>text(s,{x,y,width:1744,height:size*1.2,fontFamily:'Inter',fontWeight:900,fontSize:size,letterSpacing:-size*.05,lineHeight:1,color,...extra});
 const M=(s,x,y,color=C.paper,extra={})=>text(s,{x,y,width:1600,height:36,fontFamily:'JetBrains Mono',fontWeight:400,fontSize:20,letterSpacing:1.2,color,...extra});
 const F=(x,y,w,h,children,extra={})=>frame({x,y,width:w,height:h,layout:'none',origin:'center',...extra},children);
 const circle=(x,y,s,fill,extra={})=>R(x,y,s,s,fill,{radius:s/2,...extra});
 const bg=(c)=>R(0,0,W,H,c);
 const rule=(color=C.paper)=>R(88,986,1744,1,color,{opacity:.28});
 const header=(n,title,color=C.paper)=>[M('M / M',88,50,color),M(title,330,50,color),M(n+' — 06',1595,50,color,{width:237,align:'right'})];
 const footer=(left,right,color=C.paper)=>[rule(color),M(left,88,1010,color,{fontSize:15}),M(right,1290,1010,color,{fontSize:15,width:542,align:'right'})];
 const burst=(x,y,size,color,extra={})=>{
   let pts=[]; for(let i=0;i<48;i++){const ang=Math.PI*2*i/48;let rr=i%4===0||i%4===3?size*.5:size*.185;pts.push([(size/2+Math.cos(ang)*rr).toFixed(2),(size/2+Math.sin(ang)*rr).toFixed(2)]);}
   return F(x,y,size,size,[path({x:0,y:0,width:size,height:size,d:pts.map((q,i)=>(i?'L':'M')+q.join(' ')).join(' ')+' Z',fill:color})],extra);
 };
 const line=(d,x,y,w,h,color,width=2,extra={})=>path({d,x,y,width:w,height:h,stroke:{color,width,cap:'round'},...extra});
 const enter=(delay=0,offset=170)=>[k('offsetY',[[0,offset],[delay,offset],[delay+.58,0]]),k('opacity',[[0,0],[delay,0],[delay+.06,1]])];

 // 01 — High-impact kinetic statement. Layered overshoot, deliberate negative space.
 {
 let nodes=[bg(C.lime),...header('01','MOMENTUM / A MOTION STUDY',C.ink)];
 nodes.push(F(82,122,1500,768,[
  T('MAKE',0,0,280,C.ink,{width:1300,animate:enter(0,310)}),
  T('IT',0,248,280,C.ink,{width:500,animate:enter(.16,320)}),
  T('MOVE.',0,496,280,C.ink,{width:1610,animate:enter(.32,320)})
 ],{clip:true,animate:[k('offsetX',[[0,0],[2.34,0],[D,-1960]])]}));
 nodes.push(burst(1280,160,425,C.red,{animate:[a('rotation',-130,65,D),k('scale',[[0,.05],[.6,1.12],[.86,1],[2.34,1],[D,2.4]])]}));
 nodes.push(F(965,515,780,112,[
  R(0,0,780,112,C.ink,{radius:56}),
  M('IDEAS. GIVEN MOMENTUM.',40,39,C.lime,{fontSize:25})
 ],{animate:[k('offsetX',[[0,1200],[.68,1200],[1.2,0],[2.34,0],[D,1200]]),a('rotation',8,-4,D)]}));
 nodes.push(...footer('DESIGN × DIRECTION × ANIMATION','15 SECONDS / NO STILL MOMENTS',C.ink));
 p.compose(nodes,{at:0,dur:D,name:'01 Make it move'});
 }

 // 02 — Sculptural native shader, editorial typography and an orbital technical frame.
 {
 let nodes=[bg(C.ink),...header('02','FORM / MATERIAL / LIGHT')];
 for(let i=0;i<7;i++) nodes.push(R(1010+i*120,130,1,810,'#252925'));
 for(let i=0;i<7;i++) nodes.push(R(1010,130+i*120,820,1,'#252925'));
 const glsl=fs.readFileSync(path.join(ROOT,'sculpture.glsl'),'utf8');
 nodes.push(R(920,100,1000,870,C.ink,{effects:[{kind:'shader',params:{glsl}}],animate:[k('opacity',[[0,0],[.18,1],[D-.3,1],[D,0]])]}));
 nodes.push(T('FORM',82,265,210,C.paper,{width:950,animate:enter(.04,220)}));
 nodes.push(T('IN',82,462,210,C.paper,{width:500,animate:enter(.18,220)}));
 nodes.push(T('FLUX.',82,658,210,C.lime,{width:950,animate:enter(.32,220)}));
 nodes.push(M('RIGID RULES.\nFLUID THINKING.',90,164,C.gray,{height:80,fontSize:20}));
 nodes.push(M('∞',1638,825,C.lime,{fontFamily:'Inter',fontSize:80}));
 nodes.push(...footer('02 / DIMENSIONAL EXPLORATION','LIGHT CHANGES EVERYTHING'));
 p.compose(nodes,{at:D,dur:D,name:'02 Form in flux'});
 }

 // 03 — Type becomes the motion. Oversized scrolling words and a rotating headline strip.
 {
 let nodes=[bg(C.paper),...header('03','TYPE / EXPRESSION / ATTITUDE',C.ink)];
 nodes.push(T('TYPE',75,158,365,C.ink,{width:1800,animate:[k('offsetX',[[0,-1500],[.62,0],[1.85,0],[D,-900]])]}));
 nodes.push(F(-160,530,2250,265,[
  R(0,0,2250,265,C.red),
  T('IN MOTION',140,-8,250,C.ink,{width:2180,animate:[a('offsetX',140,-140,D,0,'linear')]})
 ],{animate:[k('rotation',[[0,8],[.52,-7],[2.12,-7],[D,0]]),k('offsetY',[[0,700],[.7,0],[2.12,0],[D,-150]])]}));
 nodes.push(burst(1475,160,320,C.blue,{animate:[a('rotation',0,-200,D),k('scale',[[0,0],[.45,0],[.85,1],[2.3,1],[D,0]])]}));
 for(let i=0;i<14;i++) nodes.push(R(90+i*57,880,5+(i%3)*4,44,C.ink,{animate:[k('scaleY',[[0,.05],[.5+i*.025,1],[2,.3+(i%4)*.22],[D,1]])]}));
 nodes.push(M('LOUD BY DESIGN.',1155,883,C.ink,{fontSize:24,width:677,align:'right'}));
 nodes.push(...footer('03 / KINETIC TYPOGRAPHY','WORDS WITH WEIGHT',C.ink));
 p.compose(nodes,{at:2*D,dur:D,name:'03 Type in motion'});
 }

 // 04 — A field of 80 independent elements resolves from chaos into one system.
 {
 let nodes=[bg(C.blue),...header('04','SYSTEM / RHYTHM / PLAY',C.paper)];
 const colors=[C.lime,C.paper,C.red,C.paper];
 for(let r=0;r<7;r++) for(let c=0;c<12;c++){
  let i=r*12+c, x=135+c*144, y=152+r*111, wave=c*.033+r*.032;
  let size=56+(i%3)*13, rad=i%3===0?size/2:i%3===1?10:0;
  let xd=Math.sin(i*3.78)*640,yd=Math.cos(i*2.21)*460;
  nodes.push(R(x,y,size,size,colors[(r+c)%4],{radius:rad,
    animate:[k('offsetX',[[0,xd],[.5+wave,0],[1.55+wave,0],[2.57,(c-5.5)*17]]),
    k('offsetY',[[0,yd],[.5+wave,0],[1.3+wave,-20*Math.cos(c)],[2.20+wave,0]]),
    k('rotation',[[0,i*27],[.7+wave,0],[1.5+wave,0],[D,(i%3)*90]]),
    k('scale',[[0,.02],[.5+wave,1],[1.25+wave,1],[1.6+wave,.45],[2.15+wave,1]])]}));
 }
 nodes.push(F(257,360,1406,324,[
  R(0,0,1406,324,C.ink,{radius:4}),
  T('CONTROL',49,18,155,C.paper,{width:1320,align:'center'}),
  T('THE CHAOS.',44,158,155,C.lime,{width:1320,align:'center'})
 ],{animate:[k('scale',[[0,.3],[.15,.3],[.72,1],[2.32,1],[D,1.4]]),k('rotation',[[0,-13],[.72,0],[2.32,0],[D,6]]),k('opacity',[[0,0],[.17,0],[.22,1]])]}));
 nodes.push(...footer('04 / GENERATIVE CHOREOGRAPHY','84 PARTS. ONE PULSE.'));
 p.compose(nodes,{at:3*D,dur:D,name:'04 Control the chaos'});
 }

 // 05 — Accelerating, beat-locked editorial cuts and match-position graphic marks.
 {
 const at=4*D;
 const headlines=['EVERY','FRAME','COUNTS.'];
 for(let j=0;j<3;j++){
 const dur=j===2?2*B:B;
 let nodes=[bg(j===1?C.red:C.ink),...header('05','TIMING IS EVERYTHING',j===1?C.ink:C.paper)];
 nodes.push(T(headlines[j],60,346,j===2?327:360,j===1?C.ink:C.paper,{width:1800,align:'center',animate:[k('scale',[[0,1.35],[.23,1],[dur,1.03]]),k('offsetY',[[0,100],[.23,0]])]}));
 nodes.push(M('0'+(j+1),95,169,j===1?C.ink:C.lime,{fontSize:70,height:100}));
 nodes.push(burst(1600,178,146,j===1?C.paper:C.lime,{animate:[a('rotation',-35,35,dur)]}));
 nodes.push(...footer('05 / FRAME-PERFECT FEELING','ANTICIPATION → IMPACT → RELEASE',j===1?C.ink:C.paper));
 p.compose(nodes,{at:at+j*B,dur,name:'05 '+headlines[j]});
 }
 }

 // 06 — A composed signature resolves the energy into a distinctive end card.
 {
 const at=28*B,dur=4*B;
 let nodes=[bg(C.lime),...header('06','A STUDY IN MOVEMENT',C.ink)];
 nodes.push(burst(819,156,280,C.ink,{animate:[k('rotation',[[0,-130],[.62,15],[dur,40]]),k('scale',[[0,.2],[.52,1.08],[.78,1],[dur,1]])]}));
 nodes.push(T('MOMENTUM',71,469,256,C.ink,{width:1778,align:'center',animate:[k('offsetY',[[0,200],[.58,0]]),k('opacity',[[0,0],[.06,1]])]}));
 nodes.push(R(88,779,1744,3,C.ink,{animate:[a('scaleX',0,1,.72,.15)]}));
 nodes.push(M('MOTION DESIGN / CODEX',88,819,C.ink,{fontSize:25}));
 nodes.push(M('IDEAS. GIVEN MOMENTUM.',1040,819,C.ink,{fontSize:25,width:792,align:'right'}));
 nodes.push(...footer('CONCEPT · TYPE · 3D · ANIMATION · SOUND','SHOWREEL / 2026',C.ink));
 p.compose(nodes,{at,dur,name:'06 Momentum signature'});
 }
 // Consistent thin progress rule and frame clock.
 p.compose(R(0,1072,1920,8,C.red,{animate:[a('scaleX',.0001,1,15,0,'linear')]}),{at:0,dur:15,name:'Timeline accent'});
 const soundtrack = await p.add(path.join(ROOT,'audio','showreel.wav'));
 p.cut(soundtrack,{at:0,from:0,dur:15});
 await p.frame(1.4,'renders/01.png');
 await p.frame(4.1,'renders/02.png');
 await p.frame(6.95,'renders/03.png');
 await p.frame(9.7,'renders/04.png');
 await p.frame(12.7,'renders/05.png');
 await p.frame(14.25,'renders/06.png');
 if(process.env.RENDER==='1') await p.render('renders/momentum.mp4',{bitrate:16000000,concurrency:3,shards:6});
};
