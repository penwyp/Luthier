'use strict';

const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const root = path.join(__dirname, '../Sources/LuthierApp/Resources/Typing');
const read = name => fs.readFileSync(path.join(root,name), 'utf8');
const {centers} = vm.runInNewContext(read('layout.js')+';({centers})');
const codes = Object.keys(centers).filter(x=>!/^(?:F|Alt|Control|Insert|Delete|Meta|Page|Arrow)/.test(x));

class Element {
  constructor() { this.attrs={}; this.style={}; this.children=[]; }
  append(el) { this.children.push(el); }
  replaceChildren() { this.children=[]; }
  setAttribute(k,v) { this.attrs[k]=String(v); }
}

function studio(reduced=false) {
  const frames = new Map();
  let tick=0,id=0;
  const window={matchMedia:()=>({matches:reduced})};
  vm.runInNewContext(read('hands.js'), {
    document:{createElementNS:()=>new Element()}, window,
    performance:{now:()=>tick},
    requestAnimationFrame(f) { frames.set(++id,f); return id; },
    cancelAnimationFrame(i) { frames.delete(i); }
  });
  function advance(ms=16) {
    tick+=ms;
    const pending=[...frames.values()];
    frames.clear();
    for (const f of pending) f(tick);
  }
  function settle() {
    for (let i=0; i<16 && frames.size; i++) advance();
    assert.equal(frames.size,0,'the animation should be idle after landing');
  }
  return {window,frames,advance,settle};
}

function targets(svg) {
  const positions=[];
  for (const g of svg.children.slice(1)) {
    const ring=g.children.at(-1);
    if (ring.style.display==='none') continue;
    const [x,y,s,t]=g.attrs.transform.match(/-?[.0-9]+/g).map(Number);
    positions.push({x:x+s*ring.attrs.cx,y:y+t*ring.attrs.cy});
  }
  return positions;
}
const expected=(...keys)=>keys.map(code=>({...centers[code]})).sort((a,b)=>a.x-b.x);
const outlines=svg=>svg.children.slice(1).map(g=>g.children[0].attrs.d).join(' ');

test('both hand targets survive a press, then release to the next key',()=>{
  const {window,settle,advance}=studio();
  const svg=new Element(), hands=window.makeHands(svg,centers);
  assert.equal(codes.length,55);
  for (const code of codes) {
    hands.cue(code);
    settle();
    assert.deepEqual(targets(svg),expected(code));
    const shift=svg.children[1].children.at(-1).style.display==='none'?'ShiftLeft':'ShiftRight';
    hands.cue(code,shift);
    settle();
    assert.deepEqual(targets(svg),expected(code,shift));
    hands.press(shift);
    hands.press(code);
    hands.cue('Space');
    advance();
    assert.deepEqual(targets(svg),expected(code,shift));
    hands.release(code);
    hands.release(shift);
    settle();
    assert.deepEqual(targets(svg),expected('Space'));
  }
});

test('ten additional hand drawings and the original have unique contours and align on every key',()=>{
  const {window,frames}=studio();
  const styles=window.typingHandStyles;
  assert.equal(styles[0].id,'mist');
  assert.ok(styles.some(s=>s.id==='classic'));
  assert.equal(new Set(styles.map(s=>s.id)).size,11);
  assert.equal(new Set(styles.map(s=>s.name)).size,11);
  const silhouettes=new Set(), gradients=new Set();
  for (const {id} of styles) {
    const svg=new Element(), preview=window.makeHands(svg,centers,id);
    silhouettes.add(outlines(svg));
    for (const g of svg.children[0].children) {
      assert.ok(!gradients.has(g.attrs.id),'thumbnail gradients must be independent');
      gradients.add(g.attrs.id);
    }
    for (const code of codes) {
      preview.preview(code);
      assert.deepEqual(targets(svg),expected(code),id+' '+code);
      assert.doesNotMatch(outlines(svg),/undefined|NaN|Infinity/);
    }
    assert.equal(frames.size,0,'previews render synchronously');
    preview.destroy();
  }
  assert.equal(silhouettes.size,11);
});

test('live styles retain the cue, fall back to mist and cancel hidden or detached animations',()=>{
  const {window,frames,settle}=studio();
  const svg=new Element(), hands=window.makeHands(svg,centers);
  hands.preview('KeyR','ShiftRight');
  const mist=outlines(svg);
  hands.cue('KeyX','ShiftRight');
  assert.equal(frames.size,1);
  hands.setStyle('paws');
  assert.deepEqual(targets(svg),expected('KeyX','ShiftRight'));
  assert.equal(frames.size,0);
  hands.preview('KeyR','ShiftRight');
  assert.notEqual(outlines(svg),mist);
  hands.setStyle('unavailable');
  assert.equal(outlines(svg),mist);
  hands.cue('KeyE');
  hands.show(false);
  assert.equal(frames.size,0);
  hands.cue('Space');
  assert.equal(frames.size,0);
  hands.show(true);
  settle();
  assert.deepEqual(targets(svg),expected('Space'));
  hands.cue('Digit8');
  hands.destroy();
  hands.cue('Digit6');
  assert.equal(frames.size,0);
  assert.equal(svg.children.length,0);
});

test('reduced motion lands on both keys on the first frame',()=>{
  const {window,advance,frames}=studio(true);
  const svg=new Element(), hands=window.makeHands(svg,centers,'fold');
  hands.cue('Digit2','ShiftRight');
  advance();
  assert.deepEqual(targets(svg),expected('Digit2','ShiftRight'));
  assert.equal(frames.size,0);
});
