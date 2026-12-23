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
  if (name==='Halt' || name==='Rundung') return {name,'image-name':name+'.svg'};
  const darkColors={Register:['3AA9A7','00323A'],Ordner:['234449','0D292F'],Schnitt:['18383D','346168'],Lippe:['629E9F','306169'],Anker:['94FFF3','2AE3DF'],Halt:['061F21','0E3035']};
  return {name,'image-name':name+'.svg','fill-specializations':[{appearance:'dark',value:{'linear-gradient':darkColors[name].map(rgb)}}]};
}
function group(name,layers,opacity,specular=false) {
  return {name,layers:layers.reverse(),shadow:{kind:'neutral',opacity},specular,translucency:{enabled:false,value:0}};
}
function folder(y,r,b) {
  return `M130 ${y+r} C130 ${y+0.44*r} ${130+r*.44} ${y} ${130+r} ${y} H${894-r} C${894-r*.44} ${y} 894 ${y+0.44*r} 894 ${y+r} V${b-r} C894 ${b-r*.44} ${894-r*.44} ${b} ${894-r} ${b} H${130+r} C${130+r*.44} ${b} 130 ${b-r*.44} 130 ${b-r} Z`;
}
const register=layer('Register',shape('M130 268 C130 195 181 137 259 137 H372 C439 137 451 216 516 216 H764 C838 216 894 268 894 346 V680 Q894 808 764 808 H260 Q130 808 130 680 Z',['CDFFF6','78D6CD','4ABBBD','31848E']));
const face=layer('Ordner',shape(folder(260,123,812),['FFFFFF','F0F6F6'])+shape(folder(264,123,810),['FEFEFE','F9FAFA','F4F7F7']));
// Matched circular loops. The inner and outer arcs share a single centre.
const ring=(r)=>`M512 ${392-r} A${r} ${r} 0 1 0 512 ${392+r} A${r} ${r} 0 1 0 512 ${392-r} Z`;
// The flukes stop at the two intersections of the cut with the arrow.
// A continuous shallow arc casts one gradient across each complete cut.
const outline=`M477 471.649 A87 87 0 1 1 547 471.649 V483 Q547 487 551 487 H622 A24 24 0 0 1 622 535 H551 Q547 535 547 539 V779 Q547 790 558 785
 C618 755 653 681 667 626 L643 616.15 C685.38 579.58 719.37 571.7 743.61 581.76
 L731 670 Q730 680 723 674 L708 658 C681 765 607 847 524 878 Q512 883 500 878
 C417 847 343 765 316 658 L301 674 Q294 680 293 670
 L280.39 581.76 C304.63 571.7 338.62 579.58 381 616.15 L357 626
 C371 681 406 755 466 785 Q477 790 477 779 V539 Q477 535 473 535 H402 A24 24 0 0 1 402 487 H473 Q477 487 477 483 Z ${ring(43)}`;
const anchor=layer('Anker',shape(outline,['009B91','006869','006967','00787B','00CBC2']));
// Inner contour 14 units in from the silhouette. Matching control points keep
// the eye, stock and curved arms on one continuous rounded surface.
const inset=`M491 461.914 A73 73 0 1 1 533 461.914 V485 Q533 501 551 501 H622 A10 10 0 0 1 622 521 H551 Q533 521 533 539 V779 Q533 812 564 798
 C635 763 669 686 684 618 L670 612 C691 596 714 590 728 593
 L721 642 Q721 652 715 645 L701 630 C663 755 603 832 523 863 Q512 868 501 863
 C421 832 361 755 323 630 L309 645 Q303 652 303 642
 L296 593 C310 590 333 596 354 612 L340 618
 C355 686 389 763 460 798 Q491 812 491 779 V539 Q491 521 473 521 H402 A10 10 0 0 1 402 501 H473 Q491 501 491 485 Z ${ring(57)}`;
const number=/\d+(?:\.\d+)?/g;
const inner=inset.match(number).map(Number);
if (outline.match(number).length !== inner.length) throw Error('Anchor contour mismatch');
function bevel(t,dx,dy) {
  let i=0;
  return outline.replace(/([MAVHQCL])([^A-Z]*)/g,(_,cmd,args)=>{
    let n=0;
    return cmd+args.replace(number,v=>{
      const j=n++;
      const offset=cmd==='H'?dx:cmd==='V'?dy:cmd==='A'?(j<5?0:j===5?dx:dy):j%2?dy:dx;
      return +(Number(v)+(inner[i++]-Number(v)+offset)*t).toFixed(3);
    });
  });
}
// Opposing bands give the top-left shoulder a soft highlight and shade
// the underside. The overlay retains its own alpha in both appearances.
const relief=layer('Rundung',Array.from({length:28},(_,i)=>{
  const t=(i+1)/28;
  return shape(outline+bevel(t,4,9),['CAFFFA'],.017*(1-t*t))+
         shape(outline+bevel(t,-4,-9),['002530'],.022*(1-t*t));
}).join(''));
function pair(art) {return art+`<g transform="translate(1024 0) scale(-1 1)">${art}</g>`;}
// Extrapolate the cubic defining each barb so the shadow extends past both sides.
function cut(t) {
  const x = 248+63*t+93*t*t-7*t*t*t, y=616-141*t+102*t*t+54*t*t*t;
  return {x,y,dx:63+186*t-21*t*t,dy:-141+204*t+162*t*t};
}
const a=-0.087,b=1.055,s=(b-a)/3,p=cut(a),q=cut(b);
const x1=p.x+s*p.dx,y1=p.y+s*p.dy,x2=q.x-s*q.dx,y2=q.y-s*q.dy;
const lip=`M${p.x} ${p.y} C${x1} ${y1} ${x2} ${y2} ${q.x} ${q.y}`;
// Two tapered folds share the same edge as the contact shadow in both appearances.
const fold=(height)=>lip+` C${x2} ${y2-height} ${x1} ${y1-height} ${p.x} ${p.y} Z`;
const crease=layer('Schnitt',pair(shape(fold(43),['F6F9F9','DBE7E8','F2F6F6'])));
const rim=layer('Lippe',pair(shape(fold(9),['FFFFFF','FDFEFE'])));
const contact=layer('Halt',pair(Array.from({length:58},(_,index)=>{
  const y=index+1;
  const edge=`M${p.x} ${p.y} C${x1} ${y1-1.6} ${x2} ${y2-1.6} ${q.x} ${q.y}`;
  return shape(edge+` C${x2-y*.33} ${y2+y} ${x1+y*.57} ${y1+y} ${p.x} ${p.y} Z`,['00161C'],.089*(1-index/58)**1.45);
}).join('')));
const groups=[group('Register',[register],0.25),group('Ordner',[face],0.24),group('Anker',[anchor,relief],0.33),group('Halt',[contact,crease,rim],0)];
fs.writeFileSync(dir+'icon.json',JSON.stringify({'color-space-for-untagged-svg-colors':'display-p3',fill:{'linear-gradient':['00D6CB','003D4A'].map(rgb)},groups:groups.reverse(),'supported-platforms':{squares:['macOS']}},null,2));
