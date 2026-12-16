// Shared, DOM-free rules. Text positions count committed characters, not IME keystrokes.
function isZh(item){
  return item?.language==='zh'||/[\u3400-\u9fff\u3000-\u303f\uff01-\uff60]/u.test(item?.text||'');
}
function milestone(streak){
  return streak===10||streak===25||(streak>0&&streak%50===0);
}
function completionAction(e){
  if(e.repeat||e.metaKey||e.ctrlKey||e.altKey||e.isComposing||e.keyCode===229||
    ['Shift','Control','Meta','Alt','CapsLock','Fn','Dead','Process','Unidentified'].includes(e.key))return null;
  return e.key==='Enter'||e.code==='NumpadEnter'?'next':'redo';
}
function nextLesson(lesson,queue,catalog){
  const byId=new Map(catalog.map(item=>[item.id,item]));
  const filtered=queue.map(id=>byId.get(id)).filter(Boolean);
  const i=filtered.findIndex(item=>item.id===lesson.id);
  if(i>=0&&filtered.length>1)return filtered[(i+1)%filtered.length];
  const section=catalog.filter(item=>item.category===lesson.category&&isZh(item)===isZh(lesson));
  const current=section.findIndex(item=>item.id===lesson.id);
  return section[(current+1)%section.length]||catalog[0]||lesson;
}
function speedFor(count,ms,zh){
  if(count<2||ms<=0)return '—';
  return Math.round((count-1)*(zh?60000:12000)/ms)
}
function validateInput(body){
  const invalid=body.match(/[^\x20-\x7e\n\u3400-\u9fff\u3000-\u303f\uff01-\uff60“”‘’—…·]/gu);
  return [...new Set(invalid||[])];
}
function scoreChar(state,goal,actual,wrongSide=false){
  state.tries++;
  if(goal!==actual||wrongSide){
    state.errors[goal]=(state.errors[goal]||0)+1;
    state.streak=0;
    return false
  }
  state.idx++;state.streak++;
  state.best=Math.max(state.best,state.streak);
  return true
}
function emptyRun(){return {idx:0,tries:0,streak:0,best:0,errors:{}}}
