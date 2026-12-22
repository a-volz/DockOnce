// Rebuild the editable Icon Composer artwork with "node Scripts/icon.mjs".
// Geometry in 1024-unit macOS coordinates. No source pixels, masks or filters.
import fs from 'node:fs';
const dir = 'Resources/AppIcon.icon/';
const rgb = h => 'extended-srgb:' + h.match(/../g).map(x => (parseInt(x,16)/255).toFixed(5)).join(',')+',1.00000';
let defs = '';
function shape(d,colors,opacity=1,axis='x1="0" y1="0" x2="0" y2="1"') {
  const name='paint'+defs.length;
  const stops=colors.map((hex,i)=>`<stop offset="${i/(colors.length-1)}" stop-color="#${hex}"/>`).join('');
  if(colors.length>1) defs+=`<linearGradient id="${name}" ${axis}>${stops}</linearGradient>\n`;
  return `<path opacity="${opacity}" fill="${colors.length>1?'url(#'+name+')':'#'+colors[0]}" fill-rule="evenodd" d="${d}"/>\n`;
}
function layer(name,art) {
  fs.writeFileSync(dir+'Assets/'+name+'.svg',`<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<defs>\n${defs}</defs>\n${art}</svg>\n`);
  defs='';
  if (name==='Halt') return {name,'image-name':name+'.svg'};
  const darkColors={Register:['3AA9A7','00323A'],Ordner:['234449','0D292F'],Schnitt:['19383D','153339'],Anker:['94FFF3','2AE3DF'],Halt:['061F21','0E3035']};
  const visibility=name==='Schnitt'?{'hidden-specializations':[{appearance:'dark',value:true}]}:{};
  return {name,...visibility,'image-name':name+'.svg','fill-specializations':[{appearance:'dark',value:{'linear-gradient':darkColors[name].map(rgb)}}]};
}
function group(name,layers,opacity,specular=false) {
  return {name,layers:layers.reverse(),shadow:{kind:'neutral',opacity},specular,translucency:{enabled:name==='Anker',value:0.12}};
}
function folder(y,r,b) {
  return `M130 ${y+r} C130 ${y+0.44*r} ${130+r*.44} ${y} ${130+r} ${y} H${894-r} C${894-r*.44} ${y} 894 ${y+0.44*r} 894 ${y+r} V${b-r} C894 ${b-r*.44} ${894-r*.44} ${b} ${894-r} ${b} H${130+r} C${130+r*.44} ${b} 130 ${b-r*.44} 130 ${b-r} Z`;
}
const register=layer('Register',shape('M130 268 C130 195 181 137 259 137 H372 C439 137 451 216 516 216 H764 C838 216 894 268 894 346 V755 Q894 883 764 883 H260 Q130 883 130 755 Z',['CDFFF6','78D6CD','4ABBBD','31848E']));
const face=layer('Ordner',shape(folder(260,123,892),['FFFFFF','F0F6F6'])+shape(folder(264,123,890),['FEFEFE','F9FAFA','F4F7F7']));
// Matched circular loops. The inner and outer arcs share a single centre.
const ring=(r)=>`M512 ${392-r} A${r} ${r} 0 1 0 512 ${392+r} A${r} ${r} 0 1 0 512 ${392-r} Z`;
// The flukes stop at the two intersections of the cut with the arrow.
// A continuous shallow arc casts one gradient across each complete cut.
const outline=`M477 471.649 A87 87 0 1 1 547 471.649 V483 Q547 487 551 487 H622 A24 24 0 0 1 622 535 H551 Q547 535 547 539 V716 Q547 724 557 722
 C594 715 643 673 667 626 L643 616.15 C685.38 579.58 719.37 571.7 743.61 581.76
 L731 670 Q730 680 723 674 L708 658 C666 744 599 813 512 813
 C425 813 358 744 316 658 L301 674 Q294 680 293 670
 L280.39 581.76 C304.63 571.7 338.62 579.58 381 616.15 L357 626
 C381 673 430 715 467 722 Q477 724 477 716 V539 Q477 535 473 535 H402 A24 24 0 0 1 402 487 H473 Q477 487 477 483 Z ${ring(43)}`;
const anchor=layer('Anker',shape(outline,['009B91','006869','006967','004853']));
function pair(art) {return art+`<g transform="translate(1024 0) scale(-1 1)">${art}</g>`;}
// Extrapolate the cubic defining each barb so the shadow extends past both sides.
function cut(t) {
  const x = 248+63*t+93*t*t-7*t*t*t, y=616-141*t+102*t*t+54*t*t*t;
  return {x,y,dx:63+186*t-21*t*t,dy:-141+204*t+162*t*t};
}
const a=-0.087,b=1.055,s=(b-a)/3,p=cut(a),q=cut(b);
const x1=p.x+s*p.dx,y1=p.y+s*p.dy,x2=q.x-s*q.dx,y2=q.y-s*q.dy;
const lip=`M${p.x} ${p.y} C${x1} ${y1} ${x2} ${y2} ${q.x} ${q.y}`;
const crease=layer('Schnitt',pair(shape(lip+` C340 501 240 529 ${p.x} ${p.y} Z`,['F8FAFA','F9FAFA','EFF3F3','FFFFFF','FFFFFF'])));
const contact=layer('Halt',pair(Array.from({length:48},(_,index)=>{
  const y=index+1;
  const edge=`M${p.x} ${p.y} C${x1} ${y1-1.6} ${x2} ${y2-1.6} ${q.x} ${q.y}`;
  return shape(edge+` C${x2-y*.33} ${y2+y} ${x1+y*.57} ${y1+y} ${p.x} ${p.y} Z`,['00161C'],.076*(1-index/48)**1.35);
}).join('')));
const groups=[group('Register',[register],0.25),group('Ordner',[face],0.24),group('Anker',[anchor],0.31),group('Halt',[contact,crease],0)];
fs.writeFileSync(dir+'icon.json',JSON.stringify({'color-space-for-untagged-svg-colors':'display-p3',fill:{'linear-gradient':['00D6CB','003D4A'].map(rgb)},groups:groups.reverse(),'supported-platforms':{squares:['macOS']}},null,2));
