const $=id=>document.getElementById(id),all=s=>[...document.querySelectorAll(s)];
const icons={
 focus:'M4 8V5a1 1 0 0 1 1-1h3m8 0h3a1 1 0 0 1 1 1v3m0 8v3a1 1 0 0 1-1 1h-3m-8 0H5a1 1 0 0 1-1-1v-3M8 12a4 4 0 1 0 8 0 4 4 0 1 0-8 0',
 star:'M12 2l3.1 6.5 7.1.9-5.2 5 1.2 7-6.2-3.3-6.2 3.3 1.2-7-5.2-5 7.1-.9z',
 like:'M8 10l4-5 1-3q4 0 2 7h5q2 0 1 4l-2 6q0 2-3 2H8zm-5 0h5v11H3z',
 news:'M4 4h16v16H4zM7 8h10M7 12h4m3 0h3M7 16h4m3 0h3',
 shrink:'M4 9h5V4m6 0v5h5m0 6h-5v5m-6 0v-5H4',
keys:'M3 5h18q1 0 1 1v12q0 1-1 1H3q-1 0-1-1V6q0-1 1-1M6 9h.2m3.8 0h.2m3.8 0h.2m3.8 0h.2M6 12h.2m3.8 0h.2m3.8 0h.2m3.8 0h.2M8 15h8',
books:'M4 4v16m4-16v16M12 5l4-1 4 15-4 1z',chart:'M4 20V10m7 10V4m7 16v-7',sliders:'M3 6h4m4 0h10M3 12h10m4 0h4M3 18h3m4 0h11M7 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0M13 12a2 2 0 1 0 4 0 2 2 0 1 0-4 0M6 18a2 2 0 1 0 4 0 2 2 0 1 0-4 0',
full:'M4 9V4h5m6 0h5v5m0 6v5h-5m-6 0H4v-5',
sound:'M3 9h4l5-4v14l-5-4H3zM16 8q4 4 0 8M19 5q6 7 0 14',mute:'M3 9h4l5-4v14l-5-4H3zM16 10l5 5m0-5-5 5',
down:'M6 9l6 6 6-6',reset:'M3 4v6h6M3 10a9 9 0 1 1 1 7',
clock:'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18M12 7v5l3 2',close:'M6 6l12 12M18 6 6 18',
download:'M12 3v12m-5-5 5 5 5-5M4 16v4h16v-4',upload:'M12 3v12m-5-7 5-5 5 5M4 16v4h16v-4',plus:'M4 12h16M12 4v16',
search:'M10 3a7 7 0 1 0 0 14 7 7 0 1 0 0-14m5 12 6 6',文章:'M12 6q-3-3-10-2v15q7-1 10 2 3-3 10-2V4q-7-1-10 2v15',命令:'M4 6l6 6-6 6m8 0h8',代码:'M7 7l-5 5 5 5m10-10 5 5-5 5M14 4l-4 16',
指法:'M6 12V5.5a1.5 1.5 0 0 1 3 0V11 3.5a1.5 1.5 0 0 1 3 0V11 4.5a1.5 1.5 0 0 1 3 0V11 7a1.5 1.5 0 0 1 3 0v8q0 7-6 7-4 0-6-4l-3-5q-1-3 2-2l2 2',play:'M6 4l13 8-13 8z',stop:'M6 6h12v12H6z',trash:'M4 6h16M9 6V3h6v3M6 6l1 15h10l1-15M10 10v7m4-7v7',next:'M9 5l7 7-7 7'
};
function icon(s){return `<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="${icons[s]}"/></svg>`}
all('[data-i]').forEach(n=>n.outerHTML=icon(n.dataset.i));
const esc=t=>String(t).replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');
let toastTimer;function toast(t){clearTimeout(toastTimer);$('toast').textContent=t;$('toast').hidden=false;toastTimer=setTimeout(()=>$('toast').hidden=true,2700)}

const native=!!window.webkit?.messageHandlers?.typing;
function host(action,value=''){if(native)window.webkit.messageHandlers.typing.postMessage({action,value})}
let durable=true,today=[];
window.typingError=(message)=>{
 if($('dailySettings').open)$('dailyState').textContent=message;
 else if($('summary').open){const note=document.createElement('p');note.textContent=message;$('summaryBody').append(note)}
 else toast(message)
};
function get(k,def){
 try{return native?(window.initialTyping?.[k]??def):(JSON.parse(localStorage.getItem('luthier.typing.1.'+k))??def)}
 catch{durable=false;return def}
}
function put(k,v){
 try{
  if(native)host(k,JSON.stringify(v));
  else localStorage.setItem('luthier.typing.1.'+k,JSON.stringify(v));
  return true
 }catch{durable=false;return false}
}
let prefs={autoInput:true,skin:'paper',rows:0,level:'both',handSide:'both',liveStats:true,showKeyboard:true,blockErrors:false,wordSpeed:false,goalWpm:0,opacity:72,cheer:true,strict:false,tone:'practice',volume:55,up:false,errorSound:true,...get('prefs',{})};
// Migrate the old default without overwriting chosen alternative presets.
if(!prefs.typingDesk2){
 if(prefs.skin==='mist')prefs.skin='paper';
 if(prefs.tone==='wood'){prefs.tone='tap';prefs.up=false;prefs.errorSound=false}
 prefs.typingDesk2=true;
 put('prefs',prefs);
}
const cats=['文章','命令','代码','指法'];
let custom=get('custom',[]),records=get('records',[]),category='全部',page='train';
const library=()=>[...custom,...seedLessons];
const refs=Object.create(null),shiftSet=new Set();
let boardShape=macBookBoard,keyboardWatch=null,deviceLayoutVisible=false;
function buildKeys(){
 for(const c of Object.keys(refs))delete refs[c];
let shapes=`<defs>
<linearGradient id="chassis" x2="0" y2="1"><stop stop-color="#3b434c"/><stop offset=".05" stop-color="#222932"/><stop offset=".94" stop-color="#1a2026"/><stop offset="1" stop-color="#363c44"/></linearGradient>
<linearGradient id="cap" x2="0.12" y2="1"><stop stop-color="#3c4550"/><stop offset="1" stop-color="#2c333d"/></linearGradient>
<linearGradient id="lit" x2="0" y2="1"><stop stop-color="#b0ffe4"/><stop offset="1" stop-color="#64debb"/></linearGradient>
</defs>
<rect x="${boardShape.x}" y="${boardShape.y}" width="${boardShape.w}" height="${boardShape.h}" rx="16" fill="#11171e" stroke="#313d4a"/>
<rect x="${boardShape.x+8}" y="${boardShape.y+7}" width="${boardShape.w-16}" height="${boardShape.h-15}" rx="12" fill="#0d1219" stroke="#212b38"/>`;
const screen=boardShape.screen;
if(screen) shapes+='<rect x="'+screen.x+'" y="'+screen.y+'" width="'+screen.w+'" height="'+screen.h+'" rx="7" fill="#060c13" stroke="#536276"/>';
for(const d of boardShape.dials)shapes+='<rect x="'+d.x+'" y="'+d.y+'" width="'+d.w+'" height="'+d.h+'" rx="6" fill="#344254" stroke="#516278"/>';
for(let {x,y,w,h,code,label,high,angle=0} of keys){
 const small=label.length>1||code==='TouchID'||code.startsWith('F')||code==='Space',home=code==='KeyF'||code==='KeyJ';
 shapes+=`<g class="key" data-code="${esc(code)}" transform="translate(${x} ${y}) rotate(${angle})"><rect class="base" x="${-w/2-1}" y="${-h/2}" width="${w+2}" height="${h+1}" rx="8"/><g class="top"><rect class="cap" x="${-w/2+1}" y="${-h/2+.5}" width="${w-2}" height="${h-5}" rx="7"/>
 <text class="legend main ${small?'small':''}" y="${high?7:-2}">${esc(label)}</text>
 ${high?`<text class="legend sub" y="-13">${esc(high)}</text>`:''}
 ${home?'<rect x="-8" y="14" width="16" height="2.4" rx="1.2" fill="#a6b7c8"/>':''}</g></g>`
}
$('keyboard').innerHTML=shapes;
all('.key').forEach(k=>refs[k.dataset.code]=k)
for(const c of held)refs[c]?.classList.add('down')
}
const noHands={show(){},cue(){},press(){},release(){},setStyle(){},destroy(){}};
let hands=noHands;
const canDrawHands=()=>['KeyF','KeyD','KeyJ'].every(k=>centers[k]);
function drawDevice(value){
 const custom=value?.kind==='template'?installTypingGeometry(value.layout):null;
 boardShape=custom||installTypingGeometry();
 const show=value?.kind==='macbook'||!!custom||!native&&!value;
 $('deviceName').textContent=value?.name||'MacBook Pro';
 $('deviceDetail').textContent=(value?.kind==='template'&&!custom?'未收录此布局':value?.detail)||'US ANSI 参考图';
 $('keyboardPermission').hidden=!native||value?.kind!=='permission';
 deviceLayoutVisible=show;
 $('keyboardBoard').hidden=!show||!prefs.showKeyboard;
 $('keyboard').setAttribute('aria-label',$('deviceName').textContent+' 键盘');
 hands.destroy();hands=noHands;
 if(show){
  buildKeys();
  if(canDrawHands())hands=makeHands($('hands'),centers,prefs.skin);
 }else{
  $('keyboard').replaceChildren();
  for(const c of Object.keys(refs))delete refs[c];
 }
}
window.typingKeyboard=value=>{
 if(!native)return;
 drawDevice(value);
 lightShift();
 if(lesson){measure();highlight();ime.sync()}
};
$('keyboardPermission').onclick=()=>host('keyboardPermission');

const fingerMap={};
['QAZ1','WSX2','EDC3','RFVTGB45','','P0','OL9','IK8','UJMYHN67',''].forEach((s,i)=>{for(let c of s)fingerMap[byChar[c][0]]=i});
Object.assign(fingerMap,{Backquote:0,Space:9,Comma:7,Period:6,ShiftLeft:0,ShiftRight:5});

const finger=c=>fingerMap[c]??5;
function combo(ch){let [code,shift]=byChar[ch]||[];return [code,shift?(finger(code)<5?'ShiftRight':'ShiftLeft'):null]}
let ctx,noise,practiceAudio;
function enableAudio(){
 if(prefs.tone==='off'||!prefs.volume)return;
 try{
 if(!ctx){
 ctx=new (window.AudioContext||window.webkitAudioContext)({latencyHint:'interactive'});
 noise=ctx.createBuffer(1,Math.ceil(ctx.sampleRate*.12),ctx.sampleRate);
 let a=noise.getChannelData(0);for(let i=0;i<a.length;i++)a[i]=Math.random()*2-1;
 }
 if(prefs.tone==='practice'){
  practiceAudio??=window.typingPracticeAudio.create(ctx);
  practiceAudio.prepare();
 }
 if(ctx.state==='suspended')ctx.resume().catch(()=>{})
 }catch{toast('当前浏览器无法播放 Web Audio 键音')}
}
function clickKey(c,up=false,wrong=false){
 if(prefs.tone==='practice'){
  if(!prefs.volume||up&&!prefs.up)return;
  practiceAudio?.play(c,{up,wrong:wrong&&prefs.errorSound,volume:prefs.volume});
  return;
 }
 if(prefs.tone==='tap'){
  if(!ctx||!noise||!prefs.volume||up&&!prefs.up)return;
  const t=ctx.currentTime;
  const broad=c==='Space'||c==='Enter'||c==='Backspace';
  const d=up?.012:broad?.027:.019;
  const hit=ctx.createBufferSource(),band=ctx.createBiquadFilter(),gain=ctx.createGain();
  hit.buffer=noise;
  band.type='bandpass';band.frequency.value=(up?3200:broad?1750:2450)*(0.95+Math.random()*.1);band.Q.value=.65;
  gain.gain.setValueAtTime(.0001,t);
  gain.gain.linearRampToValueAtTime((up?.11:broad?.44:.36)*prefs.volume/100,t+.001);
  gain.gain.exponentialRampToValueAtTime(.0001,t+d);
  hit.connect(band);band.connect(gain);gain.connect(ctx.destination);
  hit.start(t,Math.random()*.035);hit.stop(t+d+.002);
  if(wrong&&prefs.errorSound)clickKey('Backspace',false,false);
  return;
 }
 if(!ctx||prefs.tone==='off'||!prefs.volume||up&&!prefs.up)return;
 const t=ctx.currentTime, a=prefs.volume/100*(up?.38:1),freq=({wood:390,clear:760,soft:290})[prefs.tone]*(up?1.45:1)*(c==='Space'?.57:c==='Enter'?.77:c?.startsWith('Shift')?.82:1)*(.966+Math.random()*.07);
 const soft=prefs.tone==='soft',l=up?.023:soft?.04:c==='Space'?.078:.052;
 function env(src,start,duration,v){
 let g=ctx.createGain();g.gain.setValueAtTime(.0001,start);g.gain.exponentialRampToValueAtTime(Math.max(.0002,v*a),start+.0013);g.gain.exponentialRampToValueAtTime(.0001,start+duration);src.connect(g);g.connect(ctx.destination)}
 function ring(f,v,start,dt){
 let o=ctx.createOscillator();o.frequency.setValueAtTime(f*1.16,start);o.frequency.exponentialRampToValueAtTime(f,start+dt*.55);env(o,start,dt,v);o.start(start);o.stop(start+dt+.002)}
 ring(freq,.32,t,l);ring(freq*2.4,.12,t+.002,l*.67);ring(freq*.61,.14,t+.004,l*1.1);
 let b=ctx.createBufferSource(),filter=ctx.createBiquadFilter();filter.type='bandpass';filter.frequency.value=soft?1600:prefs.tone==='wood'?3200:6100;filter.Q.value=.7;b.buffer=noise;b.connect(filter);env(filter,t,up?.016:.033,soft?.16:.63);b.start(t,Math.random()*.025);b.stop(t+.05);
 if(wrong&&prefs.errorSound){ring(182,.29,t+.018,.124);ring(141,.24,t+.088,.116)}
}



// A session is entirely local. Only completed aggregates leave this view.
let lesson, run=emptyRun(), queue=[], started=null, elapsed=0, completed=false;
let lastInputAt=null,idlePaused=false;
const idleAfter=15000,idleGrace=3000;
let remaining = null; // Only "仅无记录" uses a finite queue.

let lines=[], bad=false,blockedFlash=0, virtualShift=null, held=new Set(),previousLine=-1,releaseTimers=new Map();
let visibleIds=[], pendingResult=null, practicePaused=false, idleTimer, returnHands;
drawDevice(native?{kind:'waiting',name:'自动识别',detail:'敲任意练习键以识别设备'}:null);
const ime=makeIME({
  active:()=>!!lesson && onPage()&&!completed&&isZh(lesson),
  attempt:ch=>attempt(ch,null),
  backspace:erase,
  blocked:()=>toast('练习区不支持粘贴')
});
function millis(){return elapsed+(started===null?0:performance.now()-started)}
function freeze(){
 pauseForIdle();
 elapsed=millis();started=null;lastInputAt=null;idlePaused=false;
 $('idleCue').hidden=true;
 document.body.classList.remove('typing');
}
function pauseForIdle(now=performance.now()){
 if(started===null||lastInputAt===null||now-lastInputAt<idleAfter||ime.composing)return false;
 elapsed+=Math.max(0,lastInputAt+idleGrace-started);
 started=null;lastInputAt=null;idlePaused=true;
 $('idleCue').hidden=false;
 document.body.classList.remove('typing');
 return true;
}
function countInput(now=performance.now()){
 pauseForIdle(now);
 if(started===null)started=now;
 lastInputAt=now;idlePaused=false;$('idleCue').hidden=true;
}
function tick(){
 const t=millis(),zh=isZh(lesson);
 $('wpm').textContent=completed||t>=1000?speedFor(run.correct,t,zh):0;
 $('unit').textContent=zh?'字/分':'WPM';
 $('acc').textContent=run.idx?Math.round(run.correct/run.idx*100)+'%':'—';
 $('time').textContent=clock(t,completed)
}
function clock(t,exact=false){
 if(exact&&t<1000)return (t/1000).toFixed(2)+' s';
 let s=Math.floor(t/1000);
 return [Math.floor(s/60),s%60].map(v=>(''+v).padStart(2,'0')).join(':')
}
setInterval(()=>{if(started!==null){pauseForIdle();tick()}},300);

let rowCount = 5;
let tabActive = !native;
let focusMode = false;

function reward() {
  if (!prefs.cheer || !milestone(run.streak) ||
      matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  const anchor = $('words').querySelector('.here');
  const stars = $('words').querySelectorAll('.earn');
  const origin = stars[stars.length - 1] || anchor;
  if (!origin) return;
  const rect = origin.getBoundingClientRect(), bounds = $('reading').getBoundingClientRect();
  const stage = $('reward');
  const x = rect.left + rect.width / 2 - bounds.left;
  const y = rect.top - bounds.top - 6;
  stage.replaceChildren();
  for (let i = 0; i < 6; i++) {
    const el = document.createElement('i');
    el.textContent = '✦';
    el.style.left = x + 'px';
    el.style.top = y + 'px';
    el.style.fontSize = (i % 2 ? 11 : 8) + 'px';
    stage.append(el);
    const dx = (i % 2 ? 1 : -1) * (12 + i * 6);
    el.animate([
      { opacity: 0, transform:'translate(-50%, -50%) scale(.25)' },
      { opacity: 1, offset: .24 },
      { opacity: 0, transform:`translate(${dx}px, -${8 + i % 3 * 3}px) rotate(${dx}deg)` }
    ],{duration:680,delay:i*18,fill:'both',easing:'ease-out'}).onfinish = () => el.remove();
  }
  if (run.streak >= 25) {
    const badge = document.createElement('b');
    badge.innerHTML = icon('like') + run.streak;
    badge.style.top = y - 11 + 'px';
    badge.style.left = Math.min(bounds.width - 44, x + 14) + 'px';
    stage.append(badge);
    badge.animate([{opacity:0},{opacity:1,offset:.2},{opacity:1,offset:.7},{opacity:0}],
                  {duration:980,fill:'both'}).onfinish = () => badge.remove();
  }
}

function fitStage() {
  const width = innerWidth, height = innerHeight;
  const mobile = width < 701;
  const header = focusMode ? 0 : document.querySelector('header').offsetHeight;
  const room = height - header;
  const maxRows = room > 960 ? 7 : room > 735 ? 6 : 5;
  const chosen = [5,6,7].includes(Number(prefs.rows)) ? Number(prefs.rows) : 0;
  rowCount = chosen || (focusMode ? maxRows : Math.max(5, maxRows - 1));
  const available = room - (focusMode ? 85 : mobile ? 164 : 122);
  const lh = Math.max(mobile ? 33 : 30, Math.min(focusMode ? 59 : 50,
    Math.floor((available - Math.min(width * .38, available * (focusMode ? .48 : .57))) / rowCount)));
  const fontSize = Math.min(mobile ? 18 : focusMode ? 31 : 27, Math.max(17, Math.floor(lh * .55)));
  const kbH = Math.max(mobile ? 150 : 156, available - lh * rowCount);
  const stage = $('train').style;
  stage.setProperty('--rows', rowCount);
  stage.setProperty('--lh', lh+'px');
  stage.setProperty('--type-size', fontSize+'px');
  stage.setProperty('--kb-width', Math.round(Math.min(kbH*1080/520, focusMode ? 825 : 970))+'px');
}

function measure(){
  if (page !== 'train' || !lesson || !tabActive || !innerWidth) return;
  fitStage();
  const zh = isZh(lesson), sample = document.createElement('span');
  sample.textContent = (zh ? '中' : '0').repeat(30);
  sample.style.cssText = 'position:absolute;white-space:pre;visibility:hidden';
  $('paper').append(sample);
  const cell = sample.getBoundingClientRect().width / 30;
  sample.remove();
  if (!cell) return;
  const cols = Math.max(8, Math.floor(($('paper').clientWidth - 5) / cell));
  const s = lesson.text;
  lines = [];
  for (let i = 0; i < s.length;) {
    const boundary = lesson.review?.breaks.find(end => end > i) ?? s.length;
    const part = s.slice(i, Math.min(i + cols,boundary)), n = part.indexOf('\n');
    let k = part.length;
    if (n >= 0) k = n + 1;
    else if (!zh && i+k<boundary && s[i+k]===' ' && s[i+k-1]!==' ') k++;
    else if (!zh && i+k < boundary && s[i+k] !== ' ' && part.lastIndexOf(' ') > cols*.46)
      k = part.lastIndexOf(' ') + 1;
    lines.push([i,i+k]);
    i += k;
  }
  previousLine = -1;
  $('reward').replaceChildren();
  renderText();
}

function renderText() {
  const s = lesson.text;
  let at = lines.findIndex(([a,b]) => run.idx >= a && run.idx < b);
  if (at < 0) at = lines.length - 1;
  const [top,end] = visibleLines(at, lines.length, rowCount);
  const anchors = prefs.cheer ? starAnchors(run.idx, run.streak) : [];
  const paces=new Map();
  if(prefs.wordSpeed&&!isZh(lesson)&&lesson.category==='文章'){
    const from=lines[top]?.[0]??0,through=lines[end-1]?.[1]??0;
    for(let n=from;n<Math.min(through,run.idx);n++){
      if(/\s/u.test(s[n])||n>0&&!/\s/u.test(s[n-1]))continue;
      let finish=n+1;
      while(finish<s.length&&!/\s/u.test(s[finish]))finish++;
      const first=run.typed[n],last=run.typed[finish-1];
      if(finish<=run.idx&&last&&first&&finish-n>=3&&last.at-first.at>=120&&
         run.typed.slice(n,finish).every(x=>x.ok)){
        paces.set(n,speedFor(finish-n,last.at-first.at,false));
      }
    }
    for(const key of [...paces.keys()].slice(0,-6))paces.delete(key);
  }
  const mark = v => esc(v).replace(/\n/g,'<span class="return">↵</span>');
  const upcoming = (a,b) => {
    if (!lesson.review) return mark(s.slice(a,b));
    let html = '';
    for (const n of lesson.review.targets) {
      if (n < a || n >= b) continue;
      html += mark(s.slice(a,n)) + `<span class="target">${mark(s[n])}</span>`;
      a = n+1;
    }
    return html+mark(s.slice(a,b));
  };
  const typed = (a,b) => {
    let html='';
    for(let n=a;n<b;n++){
      const entry=run.typed[n];
      if(paces.has(n))html+='<span class="pace" aria-hidden="true">'+paces.get(n)+' WPM</span>';
      if(!entry?.ok){
        const expected=s[n]===' '?'␣':s[n]==='\n'?'↵':s[n];
        const actual=entry?.actual===' '?'空格':entry?.actual==='\n'?'换行':entry?.actual;
        html += '<span class="miss" title="输入：'+esc(actual??'')+'">'+esc(expected)+'</span>';
      }else if(run.misses.has(n)){
        html += '<span class="corrected" title="已回删纠正">'+mark(s[n])+'</span>';
      }else if(anchors.includes(n)){
        html += '<span class="earn">'+mark(s[n])+'<i aria-hidden="true">★</i></span>';
      }else html += '<span class="hit">'+mark(s[n])+'</span>';
    }
    return '<span class="ok">'+html+'</span>';
  };
  $('words').innerHTML = lines.slice(top,end).map(([a,b]) => {
    if (run.idx >= b) return '<div>'+typed(a,b)+
      (run.idx===s.length&&b===s.length&&!completed?'<span class="here end-caret" aria-hidden="true"> </span>':'')+'</div>';
    if (run.idx < a) return '<div>'+upcoming(a,b)+'</div>';
    const ch = s[run.idx], label = ch === ' ' ? '␣' : ch === '\n' ? '↵' : ch;
    const target = (lesson.review?.targets.includes(run.idx) ? ' target' : '')+(bad&&prefs.blockErrors?' bad':'');
    return `<div>${typed(a,run.idx)}<span class="here${target}">${esc(label)}</span>${upcoming(run.idx+1,b)}</div>`;
  }).join('');
  if (top > previousLine && previousLine >= 0 && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
    $('reward').replaceChildren();
    $('words').animate([{transform:'translateY(12px)'},{transform:'none'}],{duration:115});
  }
  previousLine = top;
  $('count').textContent = run.idx+' / '+s.length;
 $('submitRun').hidden=completed||run.idx!==s.length;
 $('startCue').hidden=run.tries>0||completed;
 $('idleCue').hidden=!idlePaused||completed;
  const progress=Math.round(100*run.idx/Math.max(s.length,1));
 $('bar').style.width = progress+'%';
 $('readProgress').setAttribute('aria-valuenow',String(progress));
 $('readProgress').setAttribute('aria-valuetext',run.idx+' / '+s.length);
}

function highlight(){

 const level=prefs.level,enabled=level!=='off';
 const [code,shift]=isZh(lesson)?[]:combo(lesson.text[run.idx]);
 hands.show(level==='both');$('hands').dataset.side=prefs.handSide;$('hands').style.opacity=prefs.opacity/100;hands.cue(enabled?code:null,enabled?shift:null);
 document.querySelectorAll('.key.expected').forEach(k=>k.classList.remove('expected'));
 $('front').replaceChildren();
 if(code&&enabled){
 for(const c of [code,shift].filter(c=>c&&byCode[c])){
 const k=byCode[c];if(!k||!refs[c])continue;const el=document.createElementNS('http://www.w3.org/2000/svg','text');
 el.setAttribute('x',k.x);el.setAttribute('y',k.y-1);
 el.setAttribute('text-anchor','middle');el.setAttribute('dominant-baseline','central');
 el.setAttribute('style','font:'+ (k.label.length>1?'650 15px':'700 21px')+' -apple-system,BlinkMacSystemFont,Arial,sans-serif;fill:#0c2642;paint-order:stroke;stroke:#a7cfff;stroke-width:2.4');
 el.textContent=k.high?lesson.text[run.idx]:k.label;
 $('front').append(el)
 }}
 if(code&&enabled){refs[code]?.classList.add('expected');if(shift)refs[shift]?.classList.add('expected')}
}
function showCurrent(){renderText();highlight();tick();ime.sync()}
function lightShift(){
 for(const c of ['ShiftLeft','ShiftRight'])refs[c]?.classList.toggle('held',shiftSet.has(c));
 for(const k of keys)if(k.high&&refs[k.code]){
 let main=refs[k.code].querySelector('.main'),sub=refs[k.code].querySelector('.sub');
 main.textContent=shiftSet.size?k.high:k.label;sub.textContent=shiftSet.size?k.label:k.high;
 }
}
const wrongFlashTimers=new WeakMap();
function keyDown(code,isBad=false){
 if(!code)return;
 if(releaseTimers.has(code)){clearTimeout(releaseTimers.get(code));releaseTimers.delete(code)}
 held.add(code);refs[code]?.classList.add('down');hands.press(code);clickKey(code,false,isBad);
 if(code.startsWith('Shift')){shiftSet.add(code);lightShift()}
 const cap=refs[code];
 if(isBad&&cap){
  // A device switch replaces the SVG node even when the physical key code matches.
  clearTimeout(wrongFlashTimers.get(cap));
  cap.classList.add('wrong');
  wrongFlashTimers.set(cap,setTimeout(()=>{
   cap.classList.remove('wrong');
   wrongFlashTimers.delete(cap);
  },220))
 }
}
function keyUp(code,quiet=false){
 if(!held.delete(code))return;
 if(code.startsWith('Shift')){shiftSet.delete(code);lightShift()}
 if(!quiet)clickKey(code,true);hands.release(code);
 const done=()=>{refs[code]?.classList.remove('down');releaseTimers.delete(code)};
 if(quiet)done();else releaseTimers.set(code,setTimeout(done,55))
}
function flush(){clearTimeout(returnHands);for(let code of [...held])keyUp(code,true);virtualShift=null;shiftSet.clear();lightShift()}

function syncInputSource(){
 if(!native)return;
 const watch=onPage()&&!completed;
 if(keyboardWatch!==watch){keyboardWatch=watch;host('keyboardWatch',String(watch))}
 host('inputSource',inputLanguage(lesson,prefs.autoInput,watch));
}
$('autoInputRow').hidden=!native;
function loadLesson(item,sequence,unseenOnly=false){
 if(!item)return;
 ime.cancel();flush();freeze();clearTimeout(blockedFlash);run=emptyRun();elapsed=0;lesson=item;completed=bad=false;
 if(sequence){
  remaining=unseenOnly?remainingLessons(sequence,item.id):null;
  queue=unseenOnly?[]:sequence;
 }
 $('title').textContent=item.title;
 $('source').hidden=!item.url;
 $('reward').replaceChildren();
 $('paper').classList.toggle('han',isZh(item));
 $('book').innerHTML=icon(item.category);
 $('status').textContent=isZh(item)?'中文':'';
 if(page!=='train')navigate('train');else{measure();highlight();tick();ime.sync();syncInputSource()}
}
function erase(unit='character'){
 if(completed||!run.idx)return;
 let stop=run.idx-1;
 if(unit==='word'){
  stop=run.idx;
  while(stop>0&&/\s/u.test(run.typed[stop-1].actual))stop--;
  while(stop>0&&!/\s/u.test(run.typed[stop-1].actual))stop--;
 }else if(unit==='line'){
  const point=run.idx===lesson.text.length?run.idx-1:run.idx;
  stop=lines.find(([a,b])=>point>=a&&point<b)?.[0]??0;
 }
 if(stop===run.idx)return;
 while(run.idx>stop)backspaceRun(run);
 countInput();
 bad=false;
 $('status').textContent=isZh(lesson)?'中文':'';
 $('reward').replaceChildren();
 showCurrent();
}
function completeRun(){
 completed=true;
 freeze();showCurrent();finish();
}
function attempt(ch,c){
 clearTimeout(blockedFlash);
 if(completed||run.idx>=lesson.text.length)return false;
 const goal=lesson.text[run.idx],[code,shift]=combo(goal);
 const wrongSide=!isZh(lesson)&&prefs.strict&&shift&&(!shiftSet.has(shift)||code!==c);
 countInput();
 const previous=run.idx;
 bad=!scoreChar(run,goal,ch,!!wrongSide,!prefs.blockErrors);
 if(run.idx>previous)run.typed[previous].at=millis();
 if(c)keyDown(c,bad);
 else if(bad&&prefs.errorSound){
  if(prefs.tone==='practice'){enableAudio();clickKey('KeyF',false,true)}
  else clickKey('Backspace');
 }
 clearTimeout(idleTimer);
 document.body.classList.add('typing');
 idleTimer=setTimeout(()=>document.body.classList.remove('typing'),1800);
 $('status').textContent=bad&&wrongSide&&ch===goal?'请换另一侧 Shift':'';
 if(bad)$('reward').replaceChildren();
 if(bad&&prefs.blockErrors){
  showCurrent();
  blockedFlash=setTimeout(()=>{bad=false;renderText()},310);
  return 'blocked';
 }

 if(run.idx===lesson.text.length){
  if(run.correct===run.idx){completeRun();return !bad}
  freeze();
  $('status').textContent='⌫ 回删纠错，或按 Return 交卷';
 }
 showCurrent();reward();
 return !bad
}
function openDialog(id){
 ime.cancel();freeze();flush();
 // A modal normally restores focus to its opener. During practice that would
 // cause the first Space or Enter to reopen the dialog instead of typing.
 if(onPage()&&document.activeElement?.matches('button'))document.activeElement.blur();
 $(id).showModal();
 syncInputSource()
}
function closeDialog(){
 const current=document.querySelector('dialog[open]');
 if(current?.id==='summary')practicePaused=false;
 current?.close();
 if(onPage()&&document.activeElement?.matches('button,summary'))document.activeElement.blur();
}
all('[data-close]').forEach(b=>b.onclick=closeDialog);
all('dialog').forEach(d=>{
 d.addEventListener('close',()=>{
  if(d.id==='summary'&&!d.open)practicePaused=false;
  if(onPage()&&document.activeElement?.matches('button'))document.activeElement.blur();
  ime.sync();syncInputSource()
 });
 d.onclick=e=>{
  const r=d.getBoundingClientRect();
  if(!pendingResult&&e.target===d&&(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom))d.close()
 }
});
function summary(title,name,html,buttons){
 $('summary').classList.toggle('complete',!!pendingResult);
 $('sumTitle').textContent=title;$('sumName').textContent=name;
 $('summaryBody').innerHTML=html;$('actions').replaceChildren();
 for(let [label,fun,primary,style] of buttons){
  let el=document.createElement('button');el.className=primary?'primary':'ghost';
  if(style)el.classList.add(style);
  el.innerHTML=label;
  el.onclick=()=>{closeDialog();if(fun)fun()};
  $('actions').append(el)
 }
 openDialog('summary')
}
function pause(){
 freeze();practicePaused=true;summary('暂停',lesson.title,`<p>${run.idx} / ${lesson.text.length}　 · 　${clock(elapsed)}</p>`,[['重新开始',()=>loadLesson(lesson)],['继续练习',null,true]])
 $('actions').querySelector('.primary')?.focus({preventScroll:true})
}
function advance(action){
 if(!pendingResult)return;
 const {next,drill}=pendingResult;
 pendingResult=null;
 closeDialog();
 if(action==='review'&&drill)return loadLesson(drill);
 if(action!=='next')return loadLesson(lesson);
 if(!next){
  loadLesson(lesson.review?.original||lesson,[]);
  navigate('library');
  toast('这组素材已练完');
  return;
 }
 if(remaining)remaining=remaining.slice(remaining.indexOf(next.id)+1);
 loadLesson(next)
}

function finish(){
 const top=Object.entries(run.errors).sort((a,b)=>b[1]-a[1]).slice(0,5);
 const rec={id:lesson.id,title:lesson.title,at:Date.now(),t:Math.round(elapsed),count:run.idx,wpm:$('wpm').textContent,unit:$('unit').textContent,acc:(run.tries?Math.round(run.hits/run.tries*100)+'%':'—'),miss:run.tries-run.hits,weak:top,best:run.best};
 const review=lesson.review;
 let saved=true, drill=null, feedback='';
 if(review){
  const {passed,retained}=saveReviewScore(records,review,run.misses);
  feedback=`<p class="accent">原错处首遍通过 ${passed} / ${review.targets.length} 处</p>`;
  if(retained)saved=put('records',records);
 }else{
  rec.revision=lessonRevision(lesson.text);
  rec.points=reviewPositions(run.misses);
  records.unshift(rec);records=records.slice(0,500);
  saved=put('records',records);
  drill=reviewLesson(lesson,rec);
  if(drill){
   const scope=run.misses.size>rec.points.length?'优先复练最常错的 '+rec.points.length+' 处':'可带上下文复练';
   feedback=`<p>共 ${run.misses.size} 处错误，${scope} · ${drill.text.length} 字符</p>`;
  }
 }
 const catalog=library().concat(today);
 const next=remaining ? nextRemaining(remaining,catalog) :
   nextLesson(review?.original||lesson,queue,catalog);
 pendingResult={next,drill};
 let result=`<div class="shine">${icon('star').repeat(rec.miss===0?3:run.hits/run.tries>=.95?2:1)}</div><div class="result"><div><b>${rec.wpm}</b><small>${rec.unit}</small></div><div><b>${rec.acc}</b><small>准确率</small></div><div><b>${rec.best}</b><small>最高连击</small></div><div><b>${clock(rec.t,true)}</b><small>用时</small></div></div>`;
 const corrected=run.typed.filter((cell,index)=>cell.ok&&run.misses.has(index)).length;
 const unresolved=run.idx-run.correct;
 const currentAccuracy=Math.round(run.correct/Math.max(run.idx,1)*100);
 const target=Math.max(0,Math.min(250,Number(prefs.goalWpm)||0));
 const targetInfo=!isZh(lesson)&&target>0&&Number.isFinite(Number(rec.wpm));
 const delta=targetInfo?Math.ceil(target-Number(rec.wpm)):0;
 if(targetInfo)result+='<p class="goal-note">'+(delta>0?'还差 '+delta+' WPM 达到 '+target+' WPM 目标。下篇不受限制。':'已达到 '+target+' WPM 目标。')+'</p>';
 result+='<details id="resultDetails"><summary>展开本次练习明细</summary><div class="detail-metrics">'+
  '<span>当前正确 <b>'+currentAccuracy+'%</b></span>'+
  '<span>实际错键 <b>'+rec.miss+'</b></span>'+
  '<span>已改正 <b>'+corrected+'</b></span>'+
  '<span>仍有错误 <b>'+unresolved+'</b></span></div>';
 if(top.length) result+='<p class="miss-keys">常错键 '+top.map(([a,n])=>'<kbd>'+esc(a===' '?'␣':a==='\n'?'↵':a)+'</kbd> × '+n).join('　')+'</p>';
 result+=feedback+'</details>';
 if(!saved)result+='<p>存储不可用，本次成绩只在当前页面保留。</p>';
 result+=`<p class="note">${next?'下一篇 · '+esc(next.title):'本组已练完'}</p>`;
 const buttons=[['其他键　重练',()=>advance('redo')]];
 if(drill)buttons.push(['错处复练',()=>advance('review'),false,'review']);
 buttons.push(['<kbd>Enter ↵</kbd> '+(next?'下一篇':'素材库'),()=>advance('next'),true]);
 summary(review?'复练完成':'练习完成',lesson.title,result,buttons)
}
$('summary').addEventListener('cancel',e=>{if(pendingResult){e.preventDefault();advance('redo')}});
$('submitRun').onclick=()=>{if(!completed&&run.idx===lesson.text.length)completeRun()};
$('pause').onclick=pause;$('reset').onclick=()=>loadLesson(lesson);$('choose').onclick=()=>navigate('library');
function onPage(){return tabActive&&page==='train'&&!document.querySelector('dialog[open]')}
document.addEventListener('keydown',e=>{
 if(!tabActive)return;
 if(onPage()&&(e.metaKey||e.ctrlKey)&&e.shiftKey&&e.code==='KeyF'){
  e.preventDefault();if(!e.repeat)setFocusMode(!focusMode);return
 }
 if(pendingResult){
  if(e.metaKey||e.ctrlKey||e.altKey)return;
  if(e.key==='Tab')return;
  if(e.target.closest?.('#resultDetails summary,#actions button:focus-visible')&&
     (e.key==='Enter'||e.key===' ')&&!e.repeat&&!e.isComposing&&e.keyCode!==229)return;
  e.preventDefault();e.stopPropagation();
  const mode=completionAction(e);if(mode)advance(mode);
  return
 }
 if(practicePaused&&$('summary').open&&!e.repeat&&!e.isComposing&&e.keyCode!==229&&
    (e.key==='Enter'||e.key===' ')&&!e.target.closest?.('#actions button:focus-visible')){
  e.preventDefault();closeDialog();return;
 }
 if(onPage()&&e.key==='Backspace'&&(e.altKey||e.metaKey)&&!e.ctrlKey&&
    !e.isComposing&&!ime.composing&&e.keyCode!==229){
  e.preventDefault();e.stopPropagation();
  enableAudio();if(!e.repeat)keyDown(e.code);
  erase(e.metaKey?'line':'word');return;
 }
 if(!onPage()||e.metaKey||e.ctrlKey||e.altKey)return;
 if(e.key==='Tab')return;
 if(e.key==='Escape'&&!e.isComposing&&!ime.composing&&e.keyCode!==229){
  if(focusMode){e.preventDefault();if(!e.repeat)setFocusMode(false);return}
  if(document.fullscreenElement||document.webkitFullscreenElement)return;
  e.preventDefault();if(!e.repeat)pause();return
 }
 if(e.target.tagName==='BUTTON'&&e.target.matches(':focus-visible')&&(e.key==='Enter'||e.key===' '))return;
 if(run.idx===lesson.text.length&&e.key==='Enter'&&!e.repeat&&
    !e.isComposing&&!ime.composing&&e.keyCode!==229){
   e.preventDefault();completeRun();return
 }
 if(isZh(lesson)){
  if(!e.repeat&&byCode[e.code]){
   enableAudio();
   if(prefs.level==='both'&&e.code!=='Backspace'){
    clearTimeout(returnHands);
    hands.cue(e.code,null);
    returnHands=setTimeout(()=>hands.cue(null,null),240);
   }
   keyDown(e.code);
   if(run.idx<lesson.text.length&&e.code!=='Backspace'&&!e.code.startsWith('Shift'))countInput()
  }
  return
 }
 if(e.isComposing||e.keyCode===229||e.key==='Dead'){toast('请切换到 ABC 输入法');return}
 if(e.key!=='Shift'&&e.key!=='Enter'&&e.key!=='Backspace'&&e.key.length!==1)return;
 e.preventDefault();if(completed||e.repeat&&e.key!=='Backspace')return;
 if(e.target.tagName==='BUTTON')e.target.blur();
 enableAudio();
 if(e.key==='Backspace'){if(!e.repeat)keyDown(e.code);erase();return}
 if(e.key==='Shift'){keyDown(e.code);return}
 if(e.getModifierState?.('CapsLock'))toast('Caps Lock 已开启');
 attempt(e.key==='Enter'?'\n':e.key,e.code)
},true);
document.addEventListener('keyup',e=>{if(onPage())keyUp(e.code)});
document.addEventListener('click',e=>e.target.closest('button')?.blur());
function suspendTyping(){if(onPage()){freeze();flush()}}
window.addEventListener('blur',suspendTyping);
document.addEventListener('visibilitychange',()=>{if(document.hidden)suspendTyping()});

$('keyboard').addEventListener('pointerdown',e=>{
 const c=e.target.closest('.key')?.dataset.code;if(!c||c==='TouchID'||c==='Fn'||!onPage()||completed||isZh(lesson)&&c!=='Backspace')return;
 e.preventDefault();enableAudio();
 if(c.startsWith('Shift')){
  if(virtualShift)keyUp(virtualShift);
  virtualShift=c===virtualShift?null:c;if(virtualShift)keyDown(virtualShift);return
 }
 if(c==='Escape'){pause();return}
 if(c==='Backspace'){if(ime.composing)return;keyDown(c);erase();setTimeout(()=>keyUp(c),70);return}
 if(c==='Enter'&&run.idx===lesson.text.length){completeRun();return}
 const ch=typedKeyForCode(c,shiftSet.size>0);
 if(!ch){keyDown(c);setTimeout(()=>keyUp(c),65);return}
 attempt(ch,c);
 let v=virtualShift;virtualShift=null;setTimeout(()=>{keyUp(c);if(v)keyUp(v)},70)
});


function navigate(to){
 if(focusMode&&to!=='train')setFocusMode(false);
 $('styles').hidden=$('focus').hidden=to!=='train';
 ime.cancel();freeze();flush();page=to;
 for(let n of ['train','library','history'])$(n).hidden=n!==to;
 all('[data-go]').forEach(b=>b.classList.toggle('active',b.dataset.go===to));
 if(to==='library')listLessons();else if(to==='history')historyView();else{measure();highlight();tick();ime.sync()}
 syncInputSource();window.scrollTo(0,0)
}
all('[data-go]').forEach(b=>b.onclick=()=>navigate(b.dataset.go));
const searchText=text=>text.normalize('NFKC').toLowerCase().replace(/\s+/gu,' ').trim();
function listLessons(){
 drawDaily();const entries=library(),q=searchText($('query').value);
 const latest=latestResults(records);
 const done=new Map();
 for(const l of entries){
  const r=latest.get(l.id);
  if(matchesLesson(l,r))done.set(l.id,r);
 }
 $('libInfo').textContent=`内置 ${seedLessons.length} 条 · 自建 ${custom.length} 条 · 近 500 次已练 ${done.size} 条 · ${durable?'本地保存':'存储受限，请及时导出'}`;
 $('export').disabled=!custom.length;
 const pool=$('unseen').checked?entries.filter(l=>!done.has(l.id)):entries;
 const test=(l,t)=>t==='中文'?isZh(l):t==='全部'||t==='自建'&&!l.id.startsWith('s')||l.category===t;
 $('tabs').innerHTML=['全部',...cats,'中文','自建'].map(c=>`<button data-cat="${c}" class="${category===c?'active':''}">${c}<small>${pool.filter(l=>test(l,c)).length}</small></button>`).join('');
 const result=pool.filter(l=>test(l,category)&&(!q||searchText(l.title+'\n'+l.text).includes(q)));
 visibleIds=result.map(l=>l.id);
 $('list').innerHTML=result.map(l=>{
  const builtIn=l.id.startsWith('s');
  const last=done.get(l.id);
  return `<div class="item" data-id="${esc(l.id)}">
   <div class="book">${icon(l.category)}</div>
   <div><h3><span>${esc(l.title)}</span>${last?`<span class="last">上次 ${esc(last.acc)}</span>`:''}</h3>
    <p>${esc(l.text.slice(0,145))}</p></div>
   <span class="pill">${builtIn?'':'自建 · '}${esc(l.category)}</span><span class="number">${l.text.length} 字符</span>
   ${builtIn?'':`<button class="square del" title="删除此素材">${icon('trash')}</button>`}
   <button class="square go" title="开始练习">${icon('play')}</button></div>`;
 }).join('')||'<div class="empty">没有匹配的素材</div>'
}
$('tabs').onclick=e=>{let c=e.target.closest('button')?.dataset.cat;if(c){category=c;listLessons()}};
$('query').oninput=listLessons;
$('query').addEventListener('paste',e=>{
 const text=e.clipboardData?.getData('text/plain');
 if(!text||!/[\r\n\t]/u.test(text))return;
 e.preventDefault();
 const input=e.currentTarget;
 input.setRangeText(text.replace(/\s+/gu,' '),input.selectionStart,input.selectionEnd,'end');
 listLessons();
});
$('unseen').onchange=listLessons;
$('list').onclick=e=>{
 const id=e.target.closest('.item')?.dataset.id,l=library().find(v=>v.id===id);if(!l)return;
 if(e.target.closest('.del')){
 summary('删除自建素材？',l.title,'<p>已完成的练习记录会保留。</p>',[['取消'],['删除',()=>{
 custom=custom.filter(v=>v.id!==id);if(!put('custom',custom))toast('仅更新本次会话，未写入浏览器');if(lesson.id===id)loadLesson(seedLessons[0],[]);navigate('library')
 },true]]);return}
 const unseen=$('unseen').checked;
 loadLesson(l,!unseen&&category==='全部'&&!$('query').value.trim()?[]:visibleIds,unseen)
};
function historyView(){
 const available=new Map(library().concat(today).map(l=>[l.id,l]));
 $('clear').disabled=!records.length;
 $('records').innerHTML=records.map((r,i)=>{
  const item=available.get(r.id);
  const retry=canReview(item,r);
  const score=retry&&Number.isInteger(r.passed)?` · 复练通过 ${r.passed}/${r.points.length}`:'';
  return `<div class="record" data-record="${i}">
   <div>${esc(r.title)}<small>${new Date(r.at).toLocaleString('zh-CN')} · ${r.count} 字符${score}</small></div>
   <span>${esc(r.wpm)} ${esc(r.unit||'WPM')}</span>
   <span>${esc(r.acc)}<small>${r.miss} 次错键</small></span>
   <span>${r.t<1000?(r.t/1000).toFixed(2)+' s':clock(r.t)}</span>
   <div class="flex">${retry?'<button class="review">错处复练</button>':''}<button class="ghost" ${item?'':'disabled'}>再练</button></div></div>`;
 }).join('')||'<div class="empty">完成第一篇练习后，成绩会显示在这里。</div>'
}
$('records').onclick=e=>{
 const button=e.target.closest('button');
 if(!button)return;
 const r=records[button.closest('.record').dataset.record];
 const item=library().concat(today).find(l=>l.id===r.id);
 loadLesson(button.classList.contains('review')?reviewLesson(item,r):item,[])
};
$('clear').onclick=()=>summary('清空成绩？','此操作仅清空本机的练习记录。','',[['取消'],['清空',()=>{records=[];if(!put('records',[]))toast('未写入浏览器');historyView()},true]]);
function updateRule(){
 const cmd=$('kind').value==='命令';$('split').checked=cmd;
 $('paste').placeholder=cmd?'git status --short\nkubectl get pods -n demo-dev\nhelm list -A':'粘贴中文或英文正文…';
 $('rule').textContent='文章会合并段内换行，代码保留换行，Tab 转为 4 个空格。支持中文、英文和常见标点。JSON 文件支持自建库的导出格式。'
}
$('import').onclick=()=>{$('importNote').textContent='';$('kind').value=cats.includes(category)?category:'文章';updateRule();openDialog('importer')};
$('kind').onchange=updateRule;$('pick').onclick=()=>$('files').click();
$('files').onchange=()=>{$('fileNames').textContent=$('files').files.length?$('files').files.length+' 个文件':'TXT / MD / SH / JSON 等'};
function normalizeText(s){
 if(isZh({text:s}))return s.replace(/^\uFEFF/,'').replace(/\r\n?/g,'\n').replace(/\t/g,'    ').replace(/[ \u3000]+$/gm,'').replace(/^\n+|\n+$/g,'');
 return s.replace(/^\uFEFF/,'').replace(/\r\n?/g,'\n').replace(/[\u00a0\u202f]/g,' ').replace(/[“”]/g,'"').replace(/[’‘]/g,"'").replace(/[–—]/g,'-').replace(/…/g,'...').replace(/\t/g,'    ').replace(/ +$/gm,'').replace(/^\n+|\n+$/g,'')}
function uniqueId(){return 'u'+Date.now().toString(36)+Math.random().toString(36).slice(2,12)}
$('save').onclick=async()=>{
 let note=$('importNote'),kind=$('kind').value,batch=$('name').value.trim(),items=[],seen=new Set(library().map(l=>l.text)),dupes=0,files=[...$('files').files],paste=$('paste').value;
 note.textContent='';note.className='';$('save').disabled=true;
 function insert(title,cat,raw){
 if(!cats.includes(cat)||typeof raw!=='string')throw Error('JSON 每条需包含 title、category 和 text。');
 let body=normalizeText(raw);
 if(!body.trim())return;
 let unsupported=validateInput(body);
 if(unsupported.length)throw Error((title||'文本')+' 含未支持的字符 '+unsupported.slice(0,8).join(' ')+'。请清理后重新导入，本批尚未写入。');
 if(body.length>60000)throw Error('单条上限 60,000 字符，请分篇导入。');
 if(seen.has(body)){dupes++;return}
 seen.add(body);items.push({id:uniqueId(),title:String(title||body.trim().slice(0,55)).slice(0,110),category:cat,text:body})
 }
 function add(raw,label){
 let t=normalizeText(raw);
 if($('split').checked){
 let i=0;for(let l of t.split('\n'))if(l.trim()){i++;insert(label?label+' · '+i:l.trim().slice(0,60),kind,l.trim())}
 }else{
 if(kind==='文章')t=t.trim().replace(/\n[ \n]*\n/g,'\u0001').replace(/ *\n */g,' ').replace(/\u0001/g,'\n\n');
 insert(label,kind,t)
 }}
 try{
 if(paste.length+files.reduce((n,f)=>n+f.size,0)>2000000||files.length>200)throw Error('每批最多 200 个文件，合计约 2 MB。');
 if(paste.trim())add(paste,batch);
 for(let f of files){
 let raw=await f.text();
 if(/\.json$/i.test(f.name)){
 let data;try{data=JSON.parse(raw)}catch{throw Error(f.name+' 无法解析为 JSON。')}
 let arr=Array.isArray(data)?data:data?.lessons;
 if(!Array.isArray(arr))throw Error('JSON 格式应为练习数组，或包含 lessons 数组。');
 for(let l of arr)insert(l?.title,l?.category,l?.text);
 }else add(raw,[batch,f.name.replace(/\.[^.]+$/,'')].filter(Boolean).join(' · '))
 }
 if(items.length+custom.length>3000)throw Error('自建库上限 3,000 条，请精简本批素材。');
 if(!items.length)throw Error(dupes?'已跳过 '+dupes+' 条重复内容，无新增。':'请粘贴正文或选择文件。');
 let next=items.concat(custom);let ok=put('custom',next);custom=next;
 $('files').value='';$('name').value='';$('paste').value='';$('files').onchange();closeDialog();
 category='自建';$('query').value='';$('unseen').checked=false;listLessons();toast('新增 '+items.length+' 条，跳过重复 '+dupes+' 条'+(ok?'':' · 存储受限，仅本页有效，请导出'))
 }catch(e){note.className='error';note.textContent=e.message}finally{$('save').disabled=false}
};
$('export').onclick=()=>{
 if(native){host('export',JSON.stringify({version:1,lessons:custom.map(({title,category,text})=>({title,category,text}))},null,2));return}
 const blob=new Blob([JSON.stringify({version:1,lessons:custom.map(({title,category,text})=>({title,category,text}))},null,2)],{type:'application/json'});
 const a=document.createElement('a');a.href=URL.createObjectURL(blob);a.download='Luthier-Lessons.json';a.click();setTimeout(()=>URL.revokeObjectURL(a.href),5000)
};
function syncPrefs(){
 for(let [k,v] of Object.entries(prefs))if($(k)){$(k)[typeof v==='boolean'?'checked':'value']=v}
 $('sound').innerHTML=icon(prefs.tone==='off'||!prefs.volume?'mute':'sound')+'<span>'+(!prefs.volume?'静音':$('tone').selectedOptions[0].textContent)+'</span>';
 $('liveStatsGroup').hidden=!prefs.liveStats;
 $('keyboardBoard').hidden=!deviceLayoutVisible||!prefs.showKeyboard;
 if(lesson)highlight()
}
for(let k of Object.keys(prefs))if($(k))$(k).oninput=e=>{
 let el=e.target;prefs[k]=el.type==='checkbox'?el.checked:(el.type==='range'||el.type==='number'||k==='rows')?+el.value:el.value;
 put('prefs',prefs);syncPrefs();if(k==='rows'||k==='cheer'||k==='showKeyboard')measure();if(k==='tone'){enableAudio();clickKey('KeyA')}
};
let previewId=0;
$('audioSet').addEventListener('close',()=>{previewId++});
$('try').onclick=()=>{
 if(!prefs.volume||prefs.tone==='off')return;
 enableAudio();
 const id=++previewId,tone=prefs.tone;
 const sequence=[['KeyF',0],['KeyJ',105],['Space',235],['KeyF',395,true],['Backspace',565],['Enter',735]];
 const play=(code,delay,up,wrong)=>setTimeout(()=>{
  if(id===previewId&&tone===prefs.tone&&$('audioSet').open)clickKey(code,up,wrong);
 },delay);
 sequence.forEach(([code,ms,wrong])=>{
  play(code,ms,false,!!wrong);play(code,ms+58,true,false);
 });
};
$('sound').onclick=()=>openDialog('audioSet');
$('settings').onclick=()=>openDialog('prefs');


// Focus is a layout decision, independent of macOS fullscreen state.
function setFocusMode(enabled) {
  focusMode = enabled && page === 'train';
  document.body.classList.toggle('focusMode', focusMode);
  $('focus').setAttribute('aria-pressed', String(focusMode));
  $('focus').innerHTML = icon('focus')+'<span>'+(focusMode?'退出专注':'专注')+'</span>';
  $('focus').title = (focusMode?'退出专注':'专注模式')+'  ⇧⌘F';
  host('focus', String(focusMode));
  measure();
  requestAnimationFrame(() => {measure();ime.sync()});
}
$('focus').onclick = () => setFocusMode(!focusMode);
function syncFull(full) {
  document.body.classList.toggle('fullscreen',full);
  $('full').title = full?'退出全屏':'全屏';
  $('full').setAttribute('aria-label',$('full').title);
  $('full').innerHTML=icon(full?'shrink':'full');
  requestAnimationFrame(()=>{measure();ime.sync()})
}
window.typingFullscreen=syncFull;
window.typingActive=active=>{
  tabActive=active;
  if(!active){
    freeze();flush();ime.cancel();syncInputSource();
    if($('dailySettings').open) $('dailySettings').close();
  } else {
    requestAnimationFrame(()=>{measure();ime.sync();syncInputSource()});
  }
};
$('full').onclick=async()=>{
  if(native){host('fullscreen');return}
  try {
    if(document.fullscreenElement)await document.exitFullscreen();
    else if(document.webkitFullscreenElement)document.webkitExitFullscreen();
    else if(document.documentElement.requestFullscreen)await document.documentElement.requestFullscreen();
    else if(document.documentElement.webkitRequestFullscreen)document.documentElement.webkitRequestFullscreen();
    else throw new Error();
  } catch {toast('此预览不支持系统全屏，可切换到专注模式。')}
};
document.addEventListener('fullscreenchange',()=>syncFull(!!document.fullscreenElement));
document.addEventListener('webkitfullscreenchange',()=>syncFull(!!document.webkitFullscreenElement));
window.addEventListener('resize',measure);

function openHands(){
  openDialog('handPicker');
  const grid=$('handGrid');
  if(!grid.childElementCount){
    for(const style of window.typingHandStyles){
      const button=document.createElement('button');
      button.dataset.style=style.id;
      button.innerHTML=`<svg viewBox="130 112 685 385" aria-hidden="true"></svg><span>${esc(style.name)}</span>`;
      const svg=button.querySelector('svg');
      grid.append(button);
      const previewCenters=canDrawHands()?centers:Object.fromEntries(macBookGeometry.map(k=>[k.code,{x:k.x,y:k.y}]));
      const preview=makeHands(svg,previewCenters,style.id);
      preview.preview('KeyR');
      button.onclick=()=>{
        prefs.skin=style.id;
        put('prefs',prefs);
        hands.setStyle(style.id);
        highlight();
        updatePicker();
      };
    }
  }
  updatePicker();
}
function updatePicker(){
  for(const el of $('handGrid').children){
    el.setAttribute('aria-pressed',String(el.dataset.style===prefs.skin));
  }
  $('selectedHand').textContent=window.typingHandStyles.find(x=>x.id===prefs.skin)?.name||'';
}
$('styles').onclick=openHands;
$('handPicker').addEventListener('close',()=>{
  if(prefs.level!=='both'&&$('handPicker').dataset.changed==='yes'){
    prefs.level='both';put('prefs',prefs);syncPrefs()
  }
  delete $('handPicker').dataset.changed
});
$('handGrid').addEventListener('click',e=>{if(e.target.closest('button'))$('handPicker').dataset.changed='yes'});
document.body.classList.toggle('native',native);
