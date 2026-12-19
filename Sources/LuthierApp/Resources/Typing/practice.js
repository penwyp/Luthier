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
function scoreChar(state,goal,actual,wrongSide=false,advanceWrong=true){
  if(goal===undefined)return false;
  state.tries++;
  const ok=goal===actual&&!wrongSide;
  if(ok){
    state.hits++;state.correct++;state.streak++;
    state.best=Math.max(state.best,state.streak);
  }else{
    state.errors[goal]=(state.errors[goal]||0)+1;
    state.misses.set(state.idx,(state.misses.get(state.idx)||0)+1);
    state.streak=0;
    if(!advanceWrong)return false;
  }
  state.typed.push({actual,ok});
  state.idx++;
  return ok;
}
function backspaceRun(state){
  const removed=state.typed.pop();
  if(!removed)return false;
  state.idx--;
  if(removed.ok)state.correct--;
  // Editing cannot award a streak, undo attempts or inflate accuracy.
  state.streak=0;
  return true;
}
function emptyRun(){return {idx:0,tries:0,hits:0,correct:0,typed:[],streak:0,best:0,errors:Object.create(null),misses:new Map()}}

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

// Identify the exact revision of a lesson without copying its text into history.
// This checksum is only for detecting edits between practice sessions.
function lessonRevision(text) {
  let hash = 2166136261;
  for (let i = 0; i < text.length; i++)
    hash = Math.imul(hash ^ text.charCodeAt(i), 16777619);
  return hash >>> 0;
}

const reviewLimit = 8;
function reviewPositions(misses) {
  return [...misses].sort(([a,x],[b,y]) => y-x || a-b)
    .slice(0,reviewLimit).map(([at]) => at).sort((a,b) => a-b);
}

function matchesLesson(item, record) {
  return !!item && !!record && item.id === record.id && item.text.length === record.count &&
    (record.revision == null || lessonRevision(item.text) === record.revision);
}

function canReview(item, record) {
  const points = record?.points;
  return Array.isArray(points) && points.length > 0 && points.length <= reviewLimit &&
    record.revision != null && matchesLesson(item, record) &&
    points.every((p,i) => Number.isInteger(p) && p >= 0 && p < item.text.length &&
      (!i || p > points[i-1]));
}

// Merge nearby mistakes into one excerpt. Gaps are visual line breaks only,
// so a drill never asks for a space or Return that wasn't in the source.
function reviewLesson(item, record) {
  if (!canReview(item, record)) return null;
  const source = item.text, zh = isZh(item), radius = zh ? 3 : 5;
  const ranges = [];
  const inWord = c => !!c && /[a-z0-9_-]/i.test(c);
  for (const p of record.points) {
    let start = Math.max(0,p-radius), end = Math.min(source.length,p+radius+1);
    if (!zh) {
      while (p-start < 10 && inWord(source[start-1]) && inWord(source[start])) start--;
      while (end-p <= 10 && inWord(source[end-1]) && inWord(source[end])) end++;
    }
    while (start < p && /\s/.test(source[start])) start++;
    while (end > p+1 && /\s/.test(source[end-1])) end--;
    const last = ranges.at(-1);
    if (last && start <= last.end) last.end = Math.max(last.end,end);
    else ranges.push({start,end});
  }
  let text = '';
  const targets = [], breaks = [];
  for (const {start,end} of ranges) {
    for (const p of record.points)
      if (p >= start && p < end) targets.push(text.length + p-start);
    text += source.slice(start,end);
    breaks.push(text.length);
  }
  return {
    ...item, title:'错处复练 · '+item.title, text, language:zh?'zh':'en',
    review:{original:item, record, targets, breaks}
  };
}

function latestResults(records) {
  const latest = new Map();
  for (const r of records) if (!latest.has(r.id)) latest.set(r.id,r);
  return latest;
}

// Start with the selected row and visit each remaining row once, even if
// the selection is larger than the rolling history.
function remainingLessons(ids, selected) {
  const index = ids.indexOf(selected);
  return index < 0 ? [] : ids.slice(index+1).concat(ids.slice(0,index));
}

function nextRemaining(ids, catalog) {
  const byId = new Map(catalog.map(item => [item.id,item]));
  for (const id of ids) if (byId.has(id)) return byId.get(id);
  return null;
}

// Keep review scores separate from full-length attempts. A record can disappear
// while the user is away from practice, for example after clearing history.
function saveReviewScore(records, review, misses) {
  const passed = review.targets.filter(pos => !misses.has(pos)).length;
  const retained = records.includes(review.record);
  if (retained) review.record.passed = passed;
  return {passed, retained};
}
