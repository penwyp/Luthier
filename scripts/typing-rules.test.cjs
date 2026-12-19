'use strict';
const {test}=require('node:test');
const fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const assert=require('node:assert/strict');
const root=path.join(__dirname,'../Sources/LuthierApp/Resources/Typing');
const scripts=['layout','lessons','practice'].map(s=>fs.readFileSync(path.join(root,s+'.js'),'utf8')).join('\n');
const ctx={};ctx.window=ctx;
vm.runInNewContext(scripts+'\nObject.assign(window,{keys,byChar,byCode,physicalKeys})',ctx);
test('MacBook Pro: native key positions, inverted-T arrows and all printable US keys',()=>{
  assert.equal(ctx.keys.length,78);
  assert.equal(new Set(ctx.keys.map(k=>k.code)).size,78);
  assert.equal(Object.keys(ctx.byChar).length,96);
  for(let code=32;code<127;code++)assert.ok(ctx.byCode[ctx.byChar[String.fromCharCode(code)][0]]);
  const k=ctx.byCode;
  assert.equal(ctx.byChar['\n'][0],'Enter');
  assert.equal(ctx.byChar['{'][0],'BracketLeft');
  assert.equal(ctx.byChar['{'][1],true);
  assert.ok(k.Fn.x<k.ControlLeft.x && k.ControlLeft.x<k.AltLeft.x && k.AltLeft.x<k.MetaLeft.x);
  assert.ok(k.Space.x<k.MetaRight.x&& k.MetaRight.x<k.AltRight.x);
  assert.ok(k.TouchID.x>k.F12.x&&k.TouchID.y===k.F12.y);
  assert.equal(k.ArrowUp.x,k.ArrowDown.x);
  assert.ok(k.ArrowUp.y<k.ArrowDown.y && k.ArrowUp.h<k.Space.h);
  assert.equal(k.ArrowLeft.y,k.ArrowDown.y);
  assert.equal(k.ArrowRight.y,k.ArrowDown.y);
  for(const c of ['Insert','PageUp','PageDown','Delete'])assert.equal(k[c],undefined);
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
  assert.equal(run.idx,26);assert.equal(run.best,25);assert.equal(run.streak,0);
  assert.equal(ctx.scoreChar(run,'Z','Z',true),false);assert.equal(run.errors.Z,1);
  assert.ok(ctx.scoreChar(run,'字','字'));assert.equal(run.streak,1);assert.equal(run.tries,28);
  assert.deepEqual([...Array(151).keys()].filter(ctx.milestone),[10,25,50,100,150]);
});
test('wrong input advances; backspace removes visible cells but retains mistakes',()=>{
  const run=ctx.emptyRun();
  assert.equal(ctx.backspaceRun(run),false);
  assert.equal(ctx.scoreChar(run,'a','x'),false);
  assert.equal(ctx.scoreChar(run,'b','b'),true);
  assert.equal(run.idx,2);
  assert.deepEqual(Array.from(run.typed, c=>c.ok),[false,true]);
  assert.ok(ctx.backspaceRun(run));
  assert.ok(ctx.backspaceRun(run));
  assert.equal(run.idx,0);
  assert.equal(run.correct,0);
  assert.equal(run.tries,2);
  assert.equal(run.misses.get(0),1);
  assert.ok(ctx.scoreChar(run,'a','a'));
  assert.deepEqual([run.correct,run.hits,run.tries],[1,2,3]);
  assert.equal(ctx.scoreChar(run,undefined,'z'),false);
  assert.equal(run.tries,3);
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

test('a five-character star follows its group and falls out of the recent window',()=>{
  assert.deepEqual([...ctx.starAnchors(4,4)],[]);
  assert.deepEqual([...ctx.starAnchors(5,5)],[2]);
  assert.deepEqual([...ctx.starAnchors(29,29)],[2,7,12,17,22]);
  assert.deepEqual([...ctx.starAnchors(30,30)],[7,12,17,22,27]);
  assert.deepEqual([...ctx.starAnchors(30,0)],[]);
  assert.deepEqual([...ctx.starAnchors(36,6)],[32]);
});
test('reading window keeps current line, context and last lines in bounds',()=>{
  assert.deepEqual([...ctx.visibleLines(0,3,6)],[0,3]);
  assert.deepEqual([...ctx.visibleLines(6,14,5)],[5,10]);
  assert.deepEqual([...ctx.visibleLines(7,14,6)],[5,11]);
  for(const count of [5,6,7])for(let i=0;i<60;i++){
    const [a,b]=ctx.visibleLines(i,60,count);
    assert.ok(a<=i&&b>i&&a>=0&&b<=60&&b-a===count);
  }
});
test('tag parsing is atomic, handles pasted lists and de-duplicates case variants',()=>{
  const tags=['AI','系统工程'];
  assert.deepEqual([...ctx.parseTopics(tags,'ai、  芯片 ，开源\n开发工具;')],['AI','系统工程','芯片','开源','开发工具']);
  for(const draft of ['a,b,c,d','x'.repeat(41),'<a>','https://example.com','a\tb'])
    assert.throws(()=>ctx.parseTopics(tags,draft));
  assert.deepEqual(tags,['AI','系统工程']);
});

test('input source follows the lesson only while practicing and enabled',()=>{
  const source=(text,language)=>ctx.inputLanguage({text,language},true,true);
  assert.equal(source('One line.'),'en');
  assert.equal(source('git status -sb'),'en');
  assert.equal(source('今天练习 Swift。'),'zh');
  assert.equal(source('AI 2026','zh'),'zh');
  assert.equal(ctx.inputLanguage({text:'Hello'},false,true),'');
  assert.equal(ctx.inputLanguage({text:'你好'},true,false),'');
  assert.equal(ctx.inputLanguage(null,true,true),'');
});

function recordFor(item, points) {
  return {id:item.id, count:item.text.length, revision:ctx.lessonRevision(item.text), points};
}

test('rank retries by position, count strict Shift, cap at eight and keep reading order',()=>{
  const run=ctx.emptyRun();
  for(let i=0;i<10;i++){
    ctx.scoreChar(run,'A','x');
    ctx.backspaceRun(run);
    if(i===9){ctx.scoreChar(run,'A','A',true);ctx.backspaceRun(run)}
    ctx.scoreChar(run,'A','A');
  }
  assert.equal(run.errors.A,11);
  assert.equal(run.misses.get(9),2);
  assert.deepEqual([...ctx.reviewPositions(run.misses)],[0,1,2,3,4,5,6,9]);
  assert.deepEqual([...ctx.reviewPositions(ctx.emptyRun().misses)],[]);
});

test('nearby mistakes share context and distant snippets require no separator',()=>{
  const item={id:'cmd',text:'git fetch origin development && git status'};
  const points=[1,2,item.text.length-1];
  const drill=ctx.reviewLesson(item,recordFor(item,points));
  assert.equal(drill.text,'git fetchstatus');
  assert.deepEqual([...drill.review.breaks],[9,15]);
  assert.deepEqual([...drill.review.targets],[1,2,14]);
  assert.equal(drill.review.original,item);
  assert.equal(ctx.nextLesson(drill.review.original,['cmd','next'],[item,{id:'next'}]).id,'next');
});

test('a review keeps real whitespace and the original input source for mixed text',()=>{
  const item={id:'mixed',text:'中文跟打，然后输入一段英文 git add .\n git status'};
  const points=[item.text.indexOf('\n'),item.text.indexOf('\n')+1];
  const drill=ctx.reviewLesson(item,recordFor(item,points));
  assert.deepEqual(Array.from(drill.review.targets,n=>drill.text[n]),['\n',' ']);
  assert.equal(ctx.isZh({text:drill.text}),false);
  assert.equal(ctx.inputLanguage(drill,true,true),'zh');
  assert.equal(drill.review.breaks.length,1);
});

test('old results, edited or missing originals and corrupt offsets cannot launch a review',()=>{
  const item={id:'old',text:'abcdef'}, rec=recordFor(item,[3]);
  assert.ok(ctx.matchesLesson(item,{id:item.id,count:6}));
  assert.equal(ctx.reviewLesson(item,{id:item.id,count:6}),null);
  assert.equal(ctx.reviewLesson({...item,text:'abcdefg'},rec),null);
  assert.equal(ctx.reviewLesson({...item,text:'abcDef'},rec),null);
  assert.equal(ctx.reviewLesson(undefined,rec),null);
  for(const points of [[],[2,2],[6],[-1],[2,1],[3.2],['3'],null])
    assert.equal(ctx.reviewLesson(item,{...rec,points}),null);
  assert.ok(ctx.reviewLesson(item,JSON.parse(JSON.stringify(rec))));
});

test('review is scored against original positions only and cannot restore cleared history',()=>{
  const item={id:'a',text:'abcdefg'}, record={...recordFor(item,[1,4]),acc:'75%'};
  const {review}=ctx.reviewLesson(item,record);
  const records=[record];
  ctx.saveReviewScore(records,review,new Map([[0,1],[4,2]]));
  assert.equal(records.length,1);
  assert.equal(record.passed,1);
  assert.equal(record.acc,'75%');
  records.length=0;
  const result=ctx.saveReviewScore(records,review,new Map());
  assert.equal(result.passed,2);
  assert.equal(result.retained,false);
  assert.equal(record.passed,1);
  assert.equal(records.length,0);
});

test('unseen selection visits every remaining row once and skips deleted items',()=>{
  const items=Array.from({length:600},(_,i)=>({id:'s'+i}));
  const ids=items.map(l=>l.id);
  const newer={id:ids[0],acc:'99%'}, older={id:ids[0],acc:'95%'};
  assert.equal(ctx.latestResults([newer,older]).get(ids[0]),newer);
  const remaining=ctx.remainingLessons(ids,'s300');
  assert.equal(remaining.length,599);
  assert.equal(remaining.at(-1),'s299');
  assert.equal(remaining.includes('s300'),false);
  assert.equal(ctx.nextRemaining(remaining,items.filter(l=>l.id!=='s301')),items[302]);
  assert.equal(ctx.nextRemaining(ctx.remainingLessons(['s1'],'s1'),items),null);
});

test('every built-in lesson preserves target order and has bounded excerpts',()=>{
  for(const item of ctx.seedLessons){
    const points=[...new Set(Array.from({length:8},(_,i)=>Math.floor(i*(item.text.length-1)/7)))];
    const drill=ctx.reviewLesson(item,recordFor(item,points));
    assert.deepEqual(Array.from(drill.review.targets,n=>drill.text[n]),points.map(p=>item.text[p]),item.title);
    assert.equal(drill.review.breaks.at(-1),drill.text.length);
    assert.ok(drill.text.length<=21*points.length);
  }
});
