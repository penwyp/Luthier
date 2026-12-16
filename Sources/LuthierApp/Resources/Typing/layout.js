// [code, x, row, width, label, macLabel] in key units. Source: asus.rog.azoth-extreme-se.ansi.json
const physicalKeys = [
  ["Escape", 0, 0, 1, "Esc", null],
  ["F1", 1.25, 0, 1, "F1", null],
  ["F2", 2.25, 0, 1, "F2", null],
  ["F3", 3.25, 0, 1, "F3", null],
  ["F4", 4.25, 0, 1, "F4", null],
  ["F5", 5.5, 0, 1, "F5", null],
  ["F6", 6.5, 0, 1, "F6", null],
  ["F7", 7.5, 0, 1, "F7", null],
  ["F8", 8.5, 0, 1, "F8", null],
  ["F9", 9.75, 0, 1, "F9", null],
  ["F10", 10.75, 0, 1, "F10", null],
  ["F11", 11.75, 0, 1, "F11", null],
  ["F12", 12.75, 0, 1, "F12", null],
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
  ["Insert", 15, 1, 1, "Ins", null],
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
  ["Delete", 15, 2, 1, "Del", null],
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
  ["PageUp", 15, 3, 1, "PgUp", null],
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
  ["ShiftRight", 12.25, 4, 1.75, "Shift", null],
  ["ArrowUp", 14, 4, 1, "↑", null],
  ["PageDown", 15, 4, 1, "PgDn", null],
  ["ControlLeft", 0, 5, 1.25, "Ctrl", "⌃"],
  ["MetaLeft", 1.25, 5, 1.25, "Win", "⌘"],
  ["AltLeft", 2.5, 5, 1.25, "Alt", "⌥"],
  ["Space", 3.75, 5, 6.25, "Space", null],
  ["AltRight", 10, 5, 1, "Alt", "⌥"],
  ["Fn", 11, 5, 1, "Fn", null],
  ["ControlRight", 12, 5, 1, "Ctrl", "⌃"],
  ["ArrowLeft", 13, 5, 1, "←", null],
  ["ArrowDown", 14, 5, 1, "↓", null],
  ["ArrowRight", 15, 5, 1, "→", null]
];

const centers={}, keys=[], byCode={}, byChar={};
const shifted = "~!@#$%^&*()_+{}|:\"<>?";
const baseSymbols = "`1234567890-=[]\\;',./";
for(const [code,left,row,width,legend,mac] of physicalKeys){
  const label=({Backspace:'⌫',ShiftLeft:'⇧ Shift',ShiftRight:'Shift ⇧',Escape:'esc'})[code]||legend;
  const pos=legend.length===1?baseSymbols.indexOf(legend):-1;
  const high=pos<0?'':shifted[pos];
  const x=60+(left+width/2)*60, y=row?47+60*row:38;
  const key={code,label,high,mac,x,y,w:60*width-5,h:row?55:49};
  keys.push(key); byCode[code]=key;centers[code]={x,y};
  if(legend.length===1&&legend.charCodeAt(0)<127){
    byChar[legend.toLowerCase()]=[code,false];
    if(high)byChar[high]=[code,true];
    if(code.startsWith('Key'))byChar[legend]=[code,true];
  }
}
byChar[' ']=['Space',false];byChar['\n']=['Enter',false];
