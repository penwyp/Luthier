'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),os=require('node:os'),path=require('node:path'),vm=require('node:vm');
const {execFileSync}=require('node:child_process');

// Exercise the code shipped in the offline HTML, not a separate copy of the
// audio engine. Web Audio is represented by a deterministic test double.
function bundleScripts(){
 const dir=fs.mkdtempSync(path.join(os.tmpdir(),'luthier-audio-'));
 try{
  const target=path.join(dir,'typing.html');
  execFileSync(process.env.PYTHON||'python3',[path.join(__dirname,'typing-html.py'),target]);
  return [...fs.readFileSync(target,'utf8').matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m=>m[1]);
 }finally{fs.rmSync(dir,{recursive:true,force:true})}
}
const scripts=bundleScripts();
const audio=scripts.find(s=>s.includes('root.typingPracticeAudio='));
const studio=scripts.find(s=>s.includes('function enableAudio()'));
assert.ok(audio&&studio&&scripts.indexOf(audio)<scripts.indexOf(studio));
function section(start,end){
 const a=studio.indexOf(start),b=studio.indexOf(end,a);
 assert.ok(a>=0&&b>a,`studio section: ${start}`);
 return studio.slice(a,b);
}
function rig(){
 let now=0;const hits=[],timers=[],notices=[];
 class Context{
  constructor(){this.sampleRate=48000;this.destination={};this.state='running'}
  get currentTime(){return now}
  createBuffer(_,length,rate){
   const data=new Float32Array(length);
   return {duration:length/rate,getChannelData:()=>data}
  }
  createGain(){return {gain:{value:1},connect(){},disconnect(){}}}
  createBufferSource(){
   return {connect(node){this.output=node},disconnect(){},
    start(){hits.push({duration:this.buffer.duration,gain:this.output.gain.value,
      samples:this.buffer.getChannelData(0)})}}
  }
 }
 const el={audioSet:{open:true,addEventListener(name,fn){this[name]=fn}},try:{}};
 const c=vm.createContext({AudioContext:Context,toast:msg=>notices.push(msg),
  prefs:{tone:'practice',volume:55,up:false,errorSound:true},
  $:id=>el[id],setTimeout:(fn,ms)=>timers.push({fn,ms})});
 c.window=c;
 vm.runInContext(audio,c);
 // Use the actual standalone studio audio entry points and preview handler.
 vm.runInContext(section('let ctx,noise,practiceAudio;','// A session is entirely local.')+
  section('let previewId=0;',"$('sound').onclick="),c);
 return {c,hits,el,notices,advance:ms=>{now+=ms/1000},
  preview(){const start=now;el.try.onclick();while(timers.length){
   timers.sort((a,b)=>a.ms-b.ms);const {fn,ms}=timers.shift();now=start+ms/1000;fn()
  }}};
}
const duration=(hit,ms)=>assert.ok(Math.abs(hit.duration-ms/1000)<.00003);
test('offline practice synthesis provides non-silent distinct letter, space, enter, erase, release and wrong cues',()=>{
 const r=rig(),engine=r.c.typingPracticeAudio;
 for(const [code,up,wrong,group,ms] of [
  ['KeyF',false,false,'key',22],['Space',false,false,'space',36],
  ['Enter',false,false,'enter',30],['Backspace',false,false,'erase',23],
  ['ShiftLeft',false,false,'modifier',21],['KeyF',true,false,'release',13],
  ['KeyF',false,true,'wrong',52]]){
  assert.equal(engine.groupFor(code,up,wrong),group);
  const samples=engine.makeHit(group,0,48000);
  assert.equal(samples.length,Math.ceil(ms/1000*48000));
  assert.ok(samples.every(Number.isFinite));
  assert.ok(Math.max(...samples.map(Math.abs))>.1);
  assert.equal(Math.abs(samples[0]),0);assert.equal(Math.abs(samples.at(-1)),0);
  assert.notDeepEqual(samples,engine.makeHit(group,1,48000));
 }
});
test('studio volume reaches actual voice gain; zero and off produce no hits',()=>{
 const r=rig();const {c,hits}=r;
 c.enableAudio();c.prefs.volume=25;c.clickKey('KeyA');r.advance(100);
 c.prefs.volume=75;c.clickKey('KeyA');r.advance(100);
 assert.equal(hits.length,2);
 assert.ok(Math.abs(hits[0].gain-.11)<1e-9);
 assert.ok(Math.abs(hits[1].gain-.33)<1e-9);
 assert.ok(Math.abs(hits[1].gain/hits[0].gain-3)<1e-9);
 c.prefs.volume=0;c.clickKey('KeyA');r.preview();
 c.prefs.volume=75;c.prefs.tone='off';c.clickKey('KeyA');r.preview();
 assert.equal(hits.length,2);
 assert.deepEqual(r.notices,[]);
});
test('wrong-key toggle selects exactly one dull hit or the normal hit; release is optional',()=>{
 const r=rig();const {c,hits}=r;
 c.enableAudio();c.clickKey('KeyX',false,true);r.advance(100);
 assert.equal(hits.length,1);duration(hits[0],52);
 c.prefs.errorSound=false;c.clickKey('KeyX',false,true);r.advance(100);
 assert.equal(hits.length,2);duration(hits[1],22);
 c.clickKey('KeyX',true);assert.equal(hits.length,2);
 c.prefs.up=true;c.clickKey('KeyX',true);assert.equal(hits.length,3);duration(hits[2],13);
});
test('offline preview contains six correctly ordered cues and respects error feedback preference',()=>{
 const r=rig();
 r.preview();
 assert.equal(r.hits.length,6);
 [22,22,36,52,23,30].forEach((ms,i)=>duration(r.hits[i],ms));
 r.c.prefs.errorSound=false;r.advance(100);r.preview();
 assert.equal(r.hits.length,12);
 [22,22,36,22,23,30].forEach((ms,i)=>duration(r.hits[i+6],ms));
 assert.deepEqual(r.notices,[]);
});
