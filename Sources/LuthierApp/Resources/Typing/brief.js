// Credentials are transient. Only the macOS host may contact a provider.
const defaults = ['AI','开发工具','系统工程'];
const originalSubscription = get('daily', null);
let subscription = {
  enabled:false, language:'en', topics:defaults, limit:2,
  mode:originalSubscription ? 'folder' : 'api', ...originalSubscription
};
let defaultPrompt = '你是打字练习的新闻编辑。优先选择用户关注主题中的新事实、重要发布或可验证的数据。\n合并同一事件，过滤营销稿、传言和旧闻。若缺乏足够证据，宁可留空。\n用自然流畅的短文说明谁做了什么、关键证据以及实际影响。保留日期、版本、数字、单位及限制。\n用自己的话改写，移除署名、导航、广告、链接和引用标记。不要添加来源未提及的事实。';
let dailyStatus = '', tags = [], discovery = 0, infoRequest = 0;
let saving = false;
const roles = ['search','model'];
const removal = new Set();
const status = (message, error=false) => {
  $('dailyState').classList.toggle('error', error);
  $('dailyState').textContent = message;
};
function drawDaily() {
  const panel=$('dailyPanel');
  panel.hidden=!today.length||$('unseen').checked||category!=='全部'||!!$('query').value;
  panel.innerHTML=`<p class="accent">每日精选</p>`+today.map((item,i)=>
    `<button class="card" data-brief="${i}">${icon('news')}<div><strong>${esc(item.title)}</strong>
    <small>${esc(item.source)} · ${esc(item.publishedAt.slice(0,10))} · ${esc(item.topic)}</small></div>${icon('next')}</button>`).join('');
}
$('dailyPanel').onclick=e=>{
  const item=today[e.target.closest('button')?.dataset.brief];
  if(item)loadLesson(item,today.map(i=>i.id));
};
$('source').onclick=()=>{
  if(!lesson.url)return;
  summary('来源',lesson.title,`<p>${esc(lesson.source)} · ${esc(lesson.publishedAt.slice(0,10))}</p><p class="note">${esc(lesson.url)}</p>`,
    [['关闭'],['打开原文',()=>host('source',lesson.url),true]]);
};
window.typingDaily=info=>{
  today=info.items.map(i=>({...i,category:'文章'}));
  dailyStatus=({waiting:subscription.mode==='folder'?'等待本地素材。':'等待更新。',ready:`今天收录 ${today.length} 篇，新设置从明天生效。`,
               empty:'今天没有符合条件的素材。',disabled:'每日更新已关闭。'})[info.status]||'';
  if($('dailySettings').open&&!saving) status(dailyStatus);
  showToday();
  if(page==='library')drawDaily();
  if(page==='history')historyView();
};
window.typingProviderStatus=info=>{
  dailyStatus=info.message;
  if($('dailySettings').open)status(info.message,info.failed);
};
window.typingPrompt=value=>{
  defaultPrompt=value;
  if(!$('prompt').value) $('prompt').value=value;
};
function showToday(){
  const list=$('todayList');
  list.hidden=!today.length;
  list.replaceChildren(...today.map(item=>{
    const b=document.createElement('button');
    b.innerHTML=icon('文章')+'<span>'+esc(item.title)+'</span>'+icon('play');
    b.onclick=()=>{closeDialog();loadLesson(item,today.map(i=>i.id))};
    return b;
  }));
  $('briefButton').classList.toggle('hasToday',!!today.length);
}
function sheet(name) {
  for(const p of all('#dailySettings .pane'))p.hidden=p.id!==name;
  for(const b of all('[data-sheet]'))b.setAttribute('aria-pressed',String(b.dataset.sheet===name));
  if(name==='servicePane')refreshKeyInfo();
  status(dailyStatus);
}
$('dailyTabs').onclick=e=>{
  const name=e.target.closest('button')?.dataset.sheet;
  if(name)sheet(name);
};
function chipLabel(word,remove) {
  const button=document.createElement('button');
  button.className=remove?'topic':'suggest';
  button.textContent=remove?word:'＋ '+word;
  if(remove) button.insertAdjacentHTML('beforeend',icon('close'));
  button.title=(remove?'移除 ':'添加 ')+word;
  button.onclick=()=>{
    if(remove) tags=tags.filter(v=>v!==word);
    else if(!addWords(word))return;
    renderTags();status('');$('topics').focus();
  };
  return button;
}
function renderTags() {
  $('chips').replaceChildren(...tags.map(t=>chipLabel(t,true)));
  $('topicTotal').textContent=tags.length+' / 5';
  $('suggestions').replaceChildren(...['AI','开发工具','系统工程','芯片','开源项目','科学']
    .filter(t=>!tags.includes(t)).slice(0,4).map(t=>chipLabel(t,false)));
  $('suggestions').hidden=tags.length>=5;
}
function addWords(raw) {
  try{tags=parseTopics(tags,raw);return true}
  catch(error){status(error.message,true);return false}
}
function submitTopic(){
  if(!addWords($('topics').value))return false;
  $('topics').value='';renderTags();status('');return true;
}
$('topics').onkeydown=e=>{
  if(e.isComposing||e.keyCode===229)return;
  if(['Enter',',','，','、',';','；'].includes(e.key)){e.preventDefault();submitTopic()}
  if(e.key==='Backspace'&&!e.target.value){tags.pop();renderTags()}
};
$('addTopic').onclick=()=>{submitTopic();$('topics').focus()};
$('restore').onclick=()=>{$('prompt').value=defaultPrompt};
$('folder').onclick=()=>host('folder');
function serviceMode(){
  const api=$('delivery').value==='api';
  $('serviceFields').hidden=!api;
  $('folderBox').hidden=api;
  $('checkDaily').hidden=!api||!native;
  $('folder').disabled=!native;
  $('discover').disabled=!native;
  if(!native){
    for(const role of roles)$(role+'Key').disabled=true;
    $('securityNote').textContent='离线 HTML 只预览配置。请在 Mac 应用中保存密钥、发现模型和联网更新。';
  }
}
$('delivery').onchange=serviceMode;
function urls(){return {modelURL:$('modelURL').value.trim(),searchURL:$('searchURL').value.trim()}}
function refreshKeyInfo(){
  if(native)host('keyInfo',JSON.stringify({...urls(),ticket:++infoRequest}));
}
function keyDisplay(role,stored){
  const field=$(role+'Key'), button=document.querySelector('[data-remove="'+role+'"]');
  button.hidden=!stored;
  button.textContent=removal.has(role)?'撤销':'移除';
  field.placeholder=removal.has(role)?'保存后从钥匙串移除':stored?'已保存 · 留空不变，输入可替换':(role==='model'?'模型':'搜索')+'服务 API Key（可选）';
}
window.typingKeys=info=>{
  if(info.ticket===infoRequest&&$('dailySettings').open)for(const role of roles)keyDisplay(role,info[role]);
};
function resetDiscovery(){
  discovery++;
  $('modelSelect').hidden=true;
  $('models').replaceChildren();
  $('discover').disabled=!native;
  $('discover').textContent='发现模型';
}
for(const role of roles){
  const key=$(role+'Key'),url=$(role+'URL');
  url.oninput=()=>{
    infoRequest++;removal.delete(role);key.value='';keyDisplay(role,false);
    if(role==='model'){resetDiscovery();$('model').value=''}
  };
  url.onchange=refreshKeyInfo;
  key.oninput=()=>{
    if(removal.delete(role))keyDisplay(role,true);
    if(role==='model')resetDiscovery();
  };
  document.querySelector('[data-remove="'+role+'"]').onclick=()=>{
    key.value='';
    if(!removal.delete(role))removal.add(role);
    if(role==='model')resetDiscovery();
    keyDisplay(role,true);
  };
}
$('discover').onclick=()=>{
  if(!native)return;
  if(removal.has('model')){status('请先保存密钥移除操作，或撤销移除。',true);return}
  if(!urls().modelURL){status('请填写模型服务 Base URL。',true);return}
  $('discover').disabled=true;$('discover').textContent='发现中…';
  status('正在获取可用模型…');
  host('discover',JSON.stringify({ticket:++discovery,modelURL:urls().modelURL,
    key:$('modelKey').value.trim()}));
};
window.typingModels=info=>{
  if(info.ticket!==discovery||!$('dailySettings').open)return;
  resetDiscovery();
  if(info.error||!info.ids.length){status(info.error||'未发现模型，可手动填写模型 ID。',true);return}
  $('models').replaceChildren(...info.ids.map(id=>new Option(id,id)));
  $('modelSelect').replaceChildren(new Option('从 '+info.ids.length+' 个模型中选择',''),...info.ids.map(id=>new Option(id,id)));
  $('modelSelect').hidden=false;
  if(info.ids.length===1)$('model').value=info.ids[0];
  status('已发现 '+info.ids.length+' 个模型，请选择支持对话的模型。');
};
$('modelSelect').onchange=()=>{if($('modelSelect').value)$('model').value=$('modelSelect').value};
function openBrief(){
  if(saving)return;
  const config=subscription.provider||{};
  tags=subscription.topics.length?[...subscription.topics]:[...defaults];
  $('topics').value='';renderTags();
  $('dailyOn').checked=subscription.enabled;
  $('lang').value=subscription.language;
  $('amount').value=subscription.limit;
  $('delivery').value=subscription.mode;
  $('prompt').value=config.prompt||defaultPrompt;
  $('model').value=config.model||'';
  for(const role of roles){
    $(role+'URL').value=config[role+'URL']||'';
    $(role+'Key').value='';
    keyDisplay(role,false);
  }
  resetDiscovery();serviceMode();showToday();
  openDialog('dailySettings');sheet('topicsPane');
}
$('digest').onclick=openBrief;
$('briefButton').onclick=openBrief;
$('dailySettings').addEventListener('close',()=>{
  for(const role of roles)$(role+'Key').value='';
  removal.clear();discovery++;infoRequest++;
});
function busy(value){
  saving=value;
  $('saveDaily').disabled=$('checkDaily').disabled=value;
  $('saveDaily').textContent=value?'保存中…':'保存';
}
function saveBrief(manual) {
  if(saving)return;
  if(!submitTopic()||!tags.length){
    sheet('topicsPane');status('请添加 1–5 个有效话题。',true);$('topics').focus();return
  }
  const mode=$('delivery').value, enabled=$('dailyOn').checked;
  const provider={...urls(),model:$('model').value.trim(),prompt:$('prompt').value.trim()||defaultPrompt};
  if((enabled||manual)&&mode==='api'&&(!provider.modelURL||!provider.searchURL||!provider.model)){
    sheet('servicePane');status('请填写搜索地址、模型地址和模型 ID。',true);return
  }
  const settings={enabled,language:$('lang').value,topics:tags,limit:+$('amount').value,mode,provider};
  if(!native){
    if([provider.modelURL,provider.searchURL].some(url=>/[?#@]/.test(url))){
      sheet('servicePane');status('服务地址中不能包含凭据、查询参数或片段。',true);return
    }
    if(!put('daily',settings)){status('浏览器存储不可用。',true);return}
    subscription=settings;closeDialog();toast('偏好已保存。联网更新仅在 Mac 版提供。');return
  }
  const credentials={};
  for(const role of roles){
    const value=$(role+'Key').value.trim();
    if(mode==='api'&&(value||removal.has(role)))credentials[role]=value;
  }
  busy(true);
  host('configure',JSON.stringify({settings,credentials,manual}));
}
window.typingSaved=reply=>{
  busy(false);
  if(reply.error){
    if($('dailySettings').open){sheet('servicePane');status(reply.error,true)}
    else toast(reply.error);
    return;
  }
  subscription=reply.settings;
  if(!subscription.enabled&&!reply.manual){today=[];showToday();dailyStatus='已关闭每日更新。'}
  if(page==='library'){category='全部';$('query').value='';listLessons()}
  if(reply.manual){
    for(const role of roles)$(role+'Key').value='';
    removal.clear();sheet('topicsPane');status('正在检查今日精选…');
  }else {
    if($('dailySettings').open)closeDialog();
    toast('每日精选设置已保存');
  }
};
$('saveDaily').onclick=()=>saveBrief(false);
$('checkDaily').onclick=()=>saveBrief(true);


// All host callbacks must be installed before ready.
syncPrefs();loadLesson(seedLessons[0]);
if(native)host('ready');
