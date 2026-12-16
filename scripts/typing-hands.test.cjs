'use strict';
const {test}=require('node:test');
const path=require('node:path'),vm=require('node:vm');
const root=path.join(__dirname,'../Sources/LuthierApp/Resources/Typing');
test('both hand targets survive a press, then release to the next key',()=>{
const fs=require('node:fs');
class E {
 constructor(tagName='g'){this.tagName=tagName;this.a={};this.style={};this.c=[]}
 append(e){this.c.push(e)}
 replaceChildren(){this.c=[]}
 setAttribute(k,v){this.a[k]=v}
 toString(){return '<'+this.tagName+' '+Object.entries({...this.a,...this.style}).map(([k,v])=>k+'="'+v+'"').join(' ')+'>'+this.c.join('')+'</'+this.tagName+'>'}
}
global.document={createElementNS:(_,t)=>new E(t)};global.window={matchMedia:()=>({matches:false})};
let tick=0;
Object.defineProperty(global,'performance',{value:{now:()=>tick}});
let draw;global.requestAnimationFrame=f=>{draw=f;return 1;};
require(path.join(root,'hands.js'));
const {centers}=vm.runInNewContext(fs.readFileSync(path.join(root,'layout.js'),'utf8')+';({centers})');
const h=new E(),hands=window.makeHands(h,centers);
const checks=require('node:assert/strict');
const cs=Object.keys(centers).filter(x=>!/^(?:F|Alt|Control|Insert|Delete|Meta|Page|Arrow)/.test(x));
const target=code=>({...centers[code]});
function pos(k){let g=h.c[k],r=g.c.at(-1);if(r.style.display==='none')return null;let [x,y,s,t]=g.a.transform.match(/-?[.0-9]+/g).map(Number);return {x:x+s*r.a.cx,y:y+t*r.a.cy}}
function frames(n){for(let i=0;i<n;i++){draw(tick+=16)}}
for(let c of cs) {
 hands.cue(c);frames(16);
 checks.deepEqual(pos(1)||pos(2),target(c));
 let shift=pos(1)?'ShiftRight':'ShiftLeft';
 hands.cue(c,shift);frames(16);
 checks.deepEqual([pos(1),pos(2)].sort((a,b)=>a.x-b.x),[target(c),target(shift)].sort((a,b)=>a.x-b.x));
 hands.press(shift);hands.press(c);hands.cue('Space');frames(1);
 checks.deepEqual([pos(1),pos(2)].sort((a,b)=>a.x-b.x),[target(c),target(shift)].sort((a,b)=>a.x-b.x));
 hands.release(c);hands.release(shift);frames(15);
 checks.deepEqual(pos(2),target("Space"));
}
checks.equal(cs.length,55);
});
