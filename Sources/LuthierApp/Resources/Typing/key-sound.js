// Original synthesized cues; no third-party waveform or network dependency.
(function(root){
 const groups=['key','space','enter','erase','modifier','release','wrong'];
 // Durations are in seconds. A wrong key replaces the normal hit, never adds
 // a second one; it has a duller attack and does not play a beep.
 const shapes={
  key:[.022,2200,4150,.004,.17,.48],
  space:[.036,510,2050,.009,.35,.52],
  enter:[.030,835,2750,.007,.26,.53],
  erase:[.023,1250,3650,.004,.21,.43],
  modifier:[.021,995,2900,.004,.17,.37],
  release:[.013,3400,5200,.003,.09,.19],
  wrong:[.052,360,1120,.011,.33,.46]
 };
 function groupFor(code,up,wrong){
  if(up)return 'release';
  if(wrong)return 'wrong';
  if(code==='Space')return 'space';
  if(code==='Enter'||code==='NumpadEnter')return 'enter';
  if(code==='Backspace'||code==='Delete')return 'erase';
  if(/^(Shift|Alt|Control|Meta|CapsLock)/.test(code??''))return 'modifier';
  return 'key';
 }
 function makeHit(group,variant,rate){
  const [duration,low,high,decay,body,peak]=shapes[group];
  const samples=new Float32Array(Math.ceil(duration*rate));
  const variation=(variant-1)*.065;
  let seed=(0x9e3779b9 ^ ((groups.indexOf(group)+1)*7919+variant*16777619))>>>0;
  let bandLow=0,bandHigh=0,maximum=0;
  const pole=f=>1-Math.exp(-2*Math.PI*f*(1+variation)/rate);
  const a=pole(low),b=pole(high),tau=Math.PI*2;
  for(let i=0;i<samples.length;i++){
   seed^=seed<<13;seed^=seed>>>17;seed^=seed<<5;
   const t=i/rate,n=(seed>>>0)/2147483648-1;
   bandLow+=a*(n-bandLow);bandHigh+=b*(n-bandHigh);
   const attack=Math.min(1,t/.0012);
   const end=Math.max(0,Math.min(1,(samples.length-1-i)/(rate*.004)));
   const knock=(Math.sin(tau*low*.92*(1+variation)*t)+.28*Math.sin(tau*low*1.43*t))*Math.exp(-t/(decay*.57));
   const rebound=t>.003 ? .19*Math.exp(-(t-.003)/.0023)*(bandHigh-bandLow) : 0;
   const value=attack*end*((bandHigh-bandLow)*Math.exp(-t/decay)*1.4+body*knock+rebound);
   samples[i]=value;maximum=Math.max(maximum,Math.abs(value));
  }
  for(let i=0;i<samples.length;i++)samples[i]*=peak/Math.max(maximum,1e-9);
  return samples;
 }
 function create(ctx){
  const bank={};let bus,voices=[];
  function prepare(){
   if(bus)return;
   bus=ctx.createGain();bus.connect(ctx.destination);
   for(const group of groups)bank[group]={previous:-1,buffers:[0,1,2].map(i=>{
    const sample=makeHit(group,i,ctx.sampleRate),buffer=ctx.createBuffer(1,sample.length,ctx.sampleRate);
    buffer.getChannelData(0).set(sample);
    return buffer;
   })};
  }
  return {prepare,play(code,{up=false,wrong=false,volume=0}={}){
   if(!volume)return;
   prepare();
   const {currentTime:now}=ctx;
   voices=voices.filter(voice=>voice.end>now);
   // Dense repeat events cannot spawn an unlimited number of voices.
   if(voices.length>=4)return;
   const slot=bank[groupFor(code,up,wrong)];
   const next=slot.previous<0?Math.floor(Math.random()*3):(slot.previous+1+Math.floor(Math.random()*2))%3;
   slot.previous=next;
   const source=ctx.createBufferSource(),gain=ctx.createGain();
   source.buffer=slot.buffers[next];
   gain.gain.value=Math.min(100,Math.max(0,volume))*.01*.44;
   source.connect(gain);gain.connect(bus);
   source.onended=()=>{source.disconnect();gain.disconnect()};
   source.start(now);voices.push({end:now+source.buffer.duration});
  }};
 }
 root.typingPracticeAudio={create,makeHit,groupFor};
})(globalThis);
