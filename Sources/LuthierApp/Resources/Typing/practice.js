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

// Stars belong to characters, not pixels. Reflow and a moving viewport cannot
// detach a star from the five-character group which earned it.
function starAnchors(idx, streak) {
  const completedGroups = Math.floor(streak / 5);
  const first = idx - streak;
  const anchors = [];
  for (let i = Math.max(0, completedGroups - 5); i < completedGroups; i++) {
    anchors.push(first + i * 5 + 2);
  }
  return anchors;
}
function visibleLines(current, total, count) {
  const before = count >= 6 ? 2 : 1;
  const top = Math.max(0, Math.min(current - before, total - count));
  return [top, Math.min(total, top + count)];
}
function parseTopics(existing, draft) {
  const result = [...existing];
  for (const item of draft.split(/[、,，;\n；]/)) {
    const t = item.trim();
    if (!t || result.some(v => v.toLowerCase() === t.toLowerCase())) continue;
    if (t.length > 40 || /[<>]|https?:\/\/|www\.|[\u0000-\u001f]/i.test(t))
      throw new Error('请使用不超过 40 字的纯文本话题。');
    if (result.length === 5) throw new Error('最多添加 5 个话题，请先移除一个。');
    result.push(t);
  }
  return result;
}

// Switch only at lesson boundaries. Punctuation, intermediate pinyin and
// mixed-language terms inside a paragraph must not change the input source.
function inputLanguage(item, enabled, practicing) {
  if (!item || !enabled || !practicing) return '';
  return isZh(item) ? 'zh' : 'en';
}
