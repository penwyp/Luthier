'use strict';
const fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const {test}=require('node:test');
const assert=require('node:assert/strict');
function rig(goal='美好') {
 const events=[];
 class El {
  constructor(){this.style={};this.value='';this.handlers={};this.hidden=false;}
  append(...nodes){for(let n of nodes){n.parentNode=this;document.ids[n.id]=n}}
  setAttribute(key,v){this[key]=v}
  addEventListener(k,fn){(this.handlers[k]??=[]).push(fn)}
  fire(event,props={}){
   const e={cancelable:true,preventDefault(){this.defaultPrevented=true},...props};
   for(const fn of this.handlers[event]||[])fn(e);
   return e
  }
  focus(){document.activeElement=this}
  blur(){document.activeElement=document.body;this.fire('blur')}
  getBoundingClientRect(){return {left:20,top:100,bottom:134}}
 }
 let document=Object.assign(new El(),{body:new El(),activeElement:null,ids:{paper:new El()},querySelector(){return null},getElementById(id){return this.ids[id]},createElement(){return new El()}});
 const window=new El(),context={document,window,performance,queueMicrotask,innerWidth:960,innerHeight:640};
 vm.runInNewContext(fs.readFileSync(path.join(__dirname,'../Sources/LuthierApp/Resources/Typing/ime.js'),'utf8'),context);
 let active=true,errors=0,idx=0,blocked=0;
 const ime=context.makeIME({active:()=>active&&idx<goal.length,attempt:ch=>{events.push(ch);if(ch!==goal[idx++]){errors++;return false}return true},backspace:()=>{idx=Math.max(0,idx-1)},blocked:()=>blocked++});
 ime.sync();
 const field=document.ids.imeCapture,draft=document.ids.imeDraft,fire=field.fire.bind(field);
 return {ime,field,draft,document,window,fire,events,get idx(){return idx},get errors(){return errors},get blocked(){return blocked},leave(){active=false;ime.sync()}}
}
test('composition interim events neither count nor suppress typing',()=>{
 const r=rig();
 assert.equal(r.document.activeElement,r.field);
 r.fire('compositionstart');
 r.fire('compositionupdate',{data:'mei'});
 r.fire('input',{isComposing:true,inputType:'insertCompositionText',data:'mei'});
 assert.equal(r.ime.composing,true);assert.equal(r.draft.hidden,false);assert.equal(r.draft.textContent,'mei');
 assert.equal(r.idx,0);assert.equal(r.errors,0);
 r.fire('input',{isComposing:true,inputType:'insertCompositionText',data:'美好'});
 r.fire('compositionend',{data:'美好'});
 assert.deepEqual(r.events,['美','好']);assert.equal(r.draft.hidden,true);
});
test('trailing Safari duplicate discarded while identical next character accepted',()=>{
 const r=rig('美美好');
 r.fire('compositionstart');r.fire('compositionend',{data:'美'});
 r.fire('input',{isComposing:false,inputType:'insertFromComposition',data:'美'});
 assert.equal(r.idx,1);
 r.fire('keydown',{key:'m'});r.fire('compositionstart');r.fire('compositionend',{data:'美'});
 r.fire('input',{inputType:'insertText',data:'美'});
 assert.equal(r.idx,2);assert.equal(r.errors,0)
});
test('a multi-character commit advances through errors and can be corrected',()=>{
 const r=rig('天气很好。');
 r.fire('compositionstart');r.fire('compositionend',{data:'天气不好'});
 assert.equal(r.idx,4);assert.equal(r.errors,1);assert.deepEqual(r.events,['天','气','不','好']);
 const back=r.fire('keydown',{key:'Backspace'});assert.equal(back.defaultPrevented,true);
 r.fire('keydown',{key:'Backspace',repeat:true});assert.equal(r.idx,2);
 r.fire('compositionstart');
 assert.notEqual(r.fire('keydown',{key:'Backspace',isComposing:true}).defaultPrevented,true);
 assert.equal(r.idx,2);
 r.fire('compositionend',{data:'很好。'});
 assert.equal(r.idx,5);assert.equal(r.errors,1);
});
test('cancelled composition and stale event do not score',()=>{
 const r=rig();
 r.fire('compositionstart');r.fire('compositionupdate',{data:'mei'});r.fire('compositionend',{data:''});
 r.fire('compositionstart');r.ime.cancel();r.fire('compositionend',{data:'美'});r.fire('input',{data:'美'});
 assert.equal(r.idx,0);assert.equal(r.ime.composing,false);assert.equal(r.field.hidden,true)
});
test('paste/drop keyboard and mobile edit menus rejected',()=>{
 const r=rig();
 for(const e of [r.fire('keydown',{metaKey:true,key:'v'}),r.fire('keydown',{ctrlKey:true,key:'V'}),r.fire('keydown',{shiftKey:true,key:'Insert'}),r.fire('beforeinput',{inputType:'insertFromPaste'}),r.fire('paste'),r.fire('drop')])assert.equal(e.defaultPrevented,true);
 r.fire('input',{inputType:'insertFromPaste',data:'美好'});assert.equal(r.idx,0);assert.equal(r.blocked,6)
});
test('newline, plain text, full screen movement and focus',()=>{
 const r=rig('A\n美好');
 r.fire('input',{inputType:'insertText',data:'A'});r.fire('input',{inputType:'insertLineBreak',data:null});
 assert.equal(r.idx,2);
 r.document.fullscreenElement=r.document.ids.paper;r.document.fire('fullscreenchange');assert.equal(r.field.parentNode,r.document.ids.paper);assert.equal(r.document.activeElement,r.field);
 r.window.fire('blur');assert.equal(r.field.hidden,true);r.window.fire('focus');assert.equal(r.field.hidden,false);
 r.leave();assert.equal(r.field.hidden,true);
});
