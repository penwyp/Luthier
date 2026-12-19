// ANSI MacBook Pro Magic Keyboard. Coordinates are illustrative key pitches, not device discovery.
const physicalKeys = [
  ["Escape", 0, 0, 1.4, "Esc", null],
  ["F1", 1.400, 0, 1.025, "F1", null],
  ["F2", 2.425, 0, 1.025, "F2", null],
  ["F3", 3.450, 0, 1.025, "F3", null],
  ["F4", 4.475, 0, 1.025, "F4", null],
  ["F5", 5.500, 0, 1.025, "F5", null],
  ["F6", 6.525, 0, 1.025, "F6", null],
  ["F7", 7.550, 0, 1.025, "F7", null],
  ["F8", 8.575, 0, 1.025, "F8", null],
  ["F9", 9.600, 0, 1.025, "F9", null],
  ["F10", 10.625, 0, 1.025, "F10", null],
  ["F11", 11.650, 0, 1.025, "F11", null],
  ["F12", 12.675, 0, 1.025, "F12", null],
  ["TouchID", 13.7, 0, 1.3, "◉", null],
  ["Backquote", 0, 1, 1, "`", null],
  ["Digit1", 1, 1, 1, "1", null],
  ["Digit2", 2, 1, 1, "2", null],
  ["Digit3", 3, 1, 1, "3", null],
  ["Digit4", 4, 1, 1, "4", null],
  ["Digit5", 5, 1, 1, "5", null],
  ["Digit6", 6, 1, 1, "6", null],
  ["Digit7", 7, 1, 1, "7", null],
  ["Digit8", 8, 1, 1, "8", null],
  ["Digit9", 9, 1, 1, "9", null],
  ["Digit0", 10, 1, 1, "0", null],
  ["Minus", 11, 1, 1, "-", null],
  ["Equal", 12, 1, 1, "=", null],
  ["Backspace", 13, 1, 2, "Backspace", null],
  ["Tab", 0, 2, 1.5, "Tab", null],
  ["KeyQ", 1.5, 2, 1, "Q", null],
  ["KeyW", 2.5, 2, 1, "W", null],
  ["KeyE", 3.5, 2, 1, "E", null],
  ["KeyR", 4.5, 2, 1, "R", null],
  ["KeyT", 5.5, 2, 1, "T", null],
  ["KeyY", 6.5, 2, 1, "Y", null],
  ["KeyU", 7.5, 2, 1, "U", null],
  ["KeyI", 8.5, 2, 1, "I", null],
  ["KeyO", 9.5, 2, 1, "O", null],
  ["KeyP", 10.5, 2, 1, "P", null],
  ["BracketLeft", 11.5, 2, 1, "[", null],
  ["BracketRight", 12.5, 2, 1, "]", null],
  ["Backslash", 13.5, 2, 1.5, "\\", null],
  ["CapsLock", 0, 3, 1.75, "Caps", null],
  ["KeyA", 1.75, 3, 1, "A", null],
  ["KeyS", 2.75, 3, 1, "S", null],
  ["KeyD", 3.75, 3, 1, "D", null],
  ["KeyF", 4.75, 3, 1, "F", null],
  ["KeyG", 5.75, 3, 1, "G", null],
  ["KeyH", 6.75, 3, 1, "H", null],
  ["KeyJ", 7.75, 3, 1, "J", null],
  ["KeyK", 8.75, 3, 1, "K", null],
  ["KeyL", 9.75, 3, 1, "L", null],
  ["Semicolon", 10.75, 3, 1, ";", null],
  ["Quote", 11.75, 3, 1, "'", null],
  ["Enter", 12.75, 3, 2.25, "Enter", null],
  ["ShiftLeft", 0, 4, 2.25, "Shift", null],
  ["KeyZ", 2.25, 4, 1, "Z", null],
  ["KeyX", 3.25, 4, 1, "X", null],
  ["KeyC", 4.25, 4, 1, "C", null],
  ["KeyV", 5.25, 4, 1, "V", null],
  ["KeyB", 6.25, 4, 1, "B", null],
  ["KeyN", 7.25, 4, 1, "N", null],
  ["KeyM", 8.25, 4, 1, "M", null],
  ["Comma", 9.25, 4, 1, ",", null],
  ["Period", 10.25, 4, 1, ".", null],
  ["Slash", 11.25, 4, 1, "/", null],
  ["ShiftRight", 12.25, 4, 2.75, "Shift", null],
  ["Fn", 0, 5, 1, "fn 🌐", null],
  ["ControlLeft", 1, 5, 1, "⌃", null],
  ["AltLeft", 2, 5, 1, "⌥", null],
  ["MetaLeft", 3, 5, 1.25, "⌘", null],
  ["Space", 4.25, 5, 5.5, "space", null],
  ["MetaRight", 9.75, 5, 1.25, "⌘", null],
  ["AltRight", 11, 5, 1, "⌥", null],
  ["ArrowLeft", 12, 5.2, 1, "←", null],
  ["ArrowUp", 13, 5.1, 1, "↑", null],
  ["ArrowDown", 13, 5.2, 1, "↓", null],
  ["ArrowRight", 14, 5.2, 1, "→", null]
];

const centers=Object.create(null),keys=[],byCode=Object.create(null),byChar=Object.create(null);
const shifted = "~!@#$%^&*()_+{}|:\"<>?";
const baseSymbols = "`1234567890-=[]\\;',./";
for(const [code,left,row,width,legend,mac] of physicalKeys){
  const label=({Backspace:'delete ⌫',Enter:'return ↵',ShiftLeft:'⇧ shift',ShiftRight:'shift ⇧',Escape:'esc',Tab:'tab',CapsLock:'caps lock'})[code]||legend;
  const pos=legend.length===1?baseSymbols.indexOf(legend):-1;
  const high=pos<0?'':shifted[pos];
  const half=!Number.isInteger(row);
  const x=90+(left+width/2)*60, y=half?(row===5.1?334:361):row?47+60*row:38;
  const key={code,label,high,mac,x,y,w:60*width-5,h:half?26:row?55:49};
  keys.push(key); byCode[code]=key;centers[code]={x,y};
  if(legend.length===1&&legend.charCodeAt(0)<127){
    byChar[legend.toLowerCase()]=[code,false];
    if(high)byChar[high]=[code,true];
    if(code.startsWith('Key'))byChar[legend]=[code,true];
  }
}
byChar[' ']=['Space',false];byChar['\n']=['Enter',false];

// Keep the character model independent of the detected hardware geometry.
// Browser key/code events still score normally when the device is unknown.
const macBookGeometry=keys.map(key=>({...key}));
const macBookBoard={x:75,y:6,w:930,h:380,screen:null,dials:[]};
function installTypingGeometry(layout=null){
  let geometry=macBookGeometry,board=macBookBoard;
  if(layout){
    const rectOk=r=>r&&[r.x,r.y,r.w,r.h].every(Number.isFinite)&&r.x>=0&&r.y>=0&&r.w>0&&r.h>0&&
      r.x+r.w<=layout.width+.001&&r.y+r.h<=layout.height+.001;
    const ids=new Set();
    if(!Number.isFinite(layout.width)||!Number.isFinite(layout.height)||layout.width<=0||layout.height<=0||
       !Array.isArray(layout.keys)||layout.keys.length<1||layout.keys.length>160||
       !layout.keys.every(k=>{
         if(!rectOk(k)||typeof k.label!=='string'||typeof k.id!=='string'||!k.id||ids.has(k.id))return false;
         ids.add(k.id);return true;
       }))return null;
    const pitch=Math.min(60,900/layout.width,365/layout.height);
    const left=(1080-layout.width*pitch)/2,top=14+(365-layout.height*pitch)/2;
    const map=r=>rectOk(r)?{x:left+r.x*pitch,y:top+r.y*pitch,w:r.w*pitch,h:r.h*pitch}:null;
    const legends=new Map(macBookGeometry.map(k=>[k.code,k]));
    geometry=layout.keys.map(k=>{
      const r=map(k),legend=legends.get(k.id);
      return {code:k.id,label:(k.macLegend||k.label).slice(0,14),high:legend?.high||'',
        x:r.x+r.w/2,y:r.y+r.h/2,w:Math.max(1,r.w-5),h:Math.max(1,r.h-4),
        angle:Number.isFinite(k.rotation)?k.rotation:0};
    });
    const faces=Array.isArray(layout.knobs)?layout.knobs.slice(0,8):layout.knob?[layout.knob]:[];
    board={x:left-10,y:top-9,w:layout.width*pitch+20,h:layout.height*pitch+18,
      screen:map(layout.oledRect),dials:faces.map(k=>map(k?.rect)).filter(Boolean)};
  }
  keys.splice(0,keys.length,...geometry);
  for(const key of Object.keys(byCode))delete byCode[key];
  for(const key of Object.keys(centers))delete centers[key];
  for(const k of keys){byCode[k.code]=k;centers[k.code]={x:k.x,y:k.y}}
  return board;
}
// Original printable labels, rather than legends that vary by hardware.
const keyInputByCode=Object.create(null);
for(const [char,[code,shift]] of Object.entries(byChar)){
  (keyInputByCode[code]??=[])[shift?1:0]=char;
}
function typedKeyForCode(code,shift){
  const chars=keyInputByCode[code];
  return (shift?chars?.[1]:null)??chars?.[0]??'';
}
