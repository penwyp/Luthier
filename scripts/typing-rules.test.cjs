'use strict';
const {test}=require('node:test');
const fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const assert=require('node:assert/strict');
const root=path.join(__dirname,'../Sources/LuthierApp/Resources/Typing');
const scripts=['layout','lessons','practice'].map(s=>fs.readFileSync(path.join(root,s+'.js'),'utf8')).join('\n');
const ctx={};ctx.window=ctx;
vm.runInNewContext(scripts+'\nObject.assign(window,{keys,byChar,byCode,physicalKeys})',ctx);
test('Azoth SE: 81 keys, 95 printable US characters and Return',()=>{
  assert.equal(ctx.keys.length,81);
  assert.equal(new Set(ctx.keys.map(k=>k.code)).size,81);
  assert.equal(Object.keys(ctx.byChar).length,96);
  for(let code=32;code<127;code++)assert.ok(ctx.byCode[ctx.byChar[String.fromCharCode(code)][0]]);
  assert.equal(ctx.byChar['\n'][0],'Enter');
  assert.equal(ctx.byChar['{'][0],'BracketLeft');
  assert.equal(ctx.byChar['{'][1],true);
  const template=path.join(__dirname,'../Sources/KeyboardKit/Resources/Templates/asus.rog.azoth-extreme-se.ansi.json');
  if(fs.existsSync(template)){
    const expected=JSON.parse(fs.readFileSync(template,'utf8')).layout.keys.map(k=>[k.id,k.x,k.y,k.w,k.label,k.macLegend]);
    assert.deepEqual(JSON.parse(JSON.stringify(ctx.physicalKeys)),expected);
  }
});
test('all lessons are reachable and supported',()=>{
  assert.equal(ctx.seedLessons.length,173);
  for(const k of ['text','id'])assert.equal(new Set(ctx.seedLessons.map(l=>l[k])).size,173);
  for(const l of ctx.seedLessons){
    assert.equal(ctx.validateInput(l.text).length,0,l.id);
    if(!ctx.isZh(l))for(const c of l.text)assert.ok(ctx.byChar[c],c);
  }
  assert.ok(ctx.isZh({text:'用中文跟打。'}));
  assert.ok(ctx.validateInput('📖').length);
});
test('streak resets on a wrong key or wrong-side shift; best survives',()=>{
  const run=ctx.emptyRun();
  for(let i=0;i<25;i++)ctx.scoreChar(run,'a','a');
  assert.ok(ctx.milestone(run.streak));
  assert.equal(ctx.scoreChar(run,'a','b'),false);
  assert.equal(run.idx,25);assert.equal(run.best,25);assert.equal(run.streak,0);
  assert.equal(ctx.scoreChar(run,'Z','Z',true),false);assert.equal(run.errors.Z,1);
  assert.ok(ctx.scoreChar(run,'字','字'));assert.equal(run.streak,1);assert.equal(run.tries,28);
  assert.deepEqual([...Array(151).keys()].filter(ctx.milestone),[10,25,50,100,150]);
});
test('one completion action per fresh keydown; ignore held keys, IME and OS shortcuts',()=>{
  for(const e of [{key:'Enter',repeat:true},{key:'Shift'},{key:'v',metaKey:true},{key:'x',ctrlKey:true},{key:'Enter',isComposing:true},{key:'Enter',keyCode:229}]){
    assert.equal(ctx.completionAction(e),null);
  }
  assert.equal(ctx.completionAction({key:'Enter'}),'next');
  assert.equal(ctx.completionAction({code:'NumpadEnter'}),'next');
  for(const key of ['x',' ','Escape','ArrowRight','Backspace'])assert.equal(ctx.completionAction({key}),'redo');
});
test('respect filtered order, wrap and ignore deleted entries',()=>{
  const a=ctx.seedLessons, first=a[0], third=a[2];
  const queue=[first.id,'missing',third.id];
  assert.equal(ctx.nextLesson(first,queue,a),third);
  assert.equal(ctx.nextLesson(third,queue,a),first);
  assert.equal(ctx.nextLesson(first,[],a),a[1]);
  assert.equal(ctx.nextLesson(a.at(-1),[],a),a.at(-5));
});
test('WPM and Chinese characters/min use correct elapsed intervals',()=>{
  assert.equal(ctx.speedFor(51,10000,false),60);
  assert.equal(ctx.speedFor(51,10000,true),300);
  assert.equal(ctx.speedFor(1,500,true),'—');
});
