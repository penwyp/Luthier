/* Geometry uses one key pitch as its unit. Mirror the same drawing rig around F and J. */
(() => {
  const skins = [
    {id:'paper', name:'麦克笔', spread:.22, width:1.20, cap:1.26, bend:.025,
     fill:'#758da8', alpha:.52, rim:'#a2b8ce', line:.020, edge:.48, cue:'#c2e2ff'},
    // Spread controls palm rotation, cap controls fingertip curvature, bend controls finger bow.
    {id:'mist', name:'雾影', spread:.63, width:1.16, cap:1.37, bend:.12,
     fill:'#c4cbc9', alpha:.33, rim:'#dde6e9', line:.023, edge:.43, cue:'#72b7ff'},
    {id:'pearl', name:'贝母', spread:.52, width:1.01, cap:1.63, bend:.09,
     fill:'#ffd9c5', alpha:.31, rim:'#fff0dc', line:.017, edge:.71, cue:'#ffca91'},
    {id:'halo', name:'琉璃', spread:.41, width:1.10, cap:1.45, bend:.05,
     fill:'#82f6ed', alpha:.13, rim:'#b6fff3', line:.025, edge:.68, cue:'#65ffe9'},
    {id:'pencil', name:'速写', spread:.72, width:1.03, cap:1.3, bend:.14,
     fill:'#d8ceb7', alpha:.18, rim:'#fff9df', line:.019, edge:.84, cue:'#ffdc80'},
    {id:'knit', name:'针织', spread:.43, width:1.17, cap:1.14, bend:.08,
     fill:'#dc9577', alpha:.36, rim:'#ffd3b7', line:.028, edge:.67, cue:'#ffcb7f'},
    {id:'astral', name:'星河', spread:.55, width:1.07, cap:1.54, bend:.07,
     fill:'#9683ec', alpha:.37, rim:'#e2dbff', line:.021, edge:.72, cue:'#ffdd9a'},
    {id:'paws', name:'猫爪', spread:.39, width:1.19, cap:1.24, bend:.055,
     fill:'#fec0d2', alpha:.30, rim:'#ffe3ea', line:.036, edge:.63, cue:'#ff98be'},
    {id:'armor', name:'机甲', spread:.26, width:1.06, cap:.93, bend:0,
     fill:'#a9c4d9', alpha:.17, rim:'#d2eeff', line:.022, edge:.65, cue:'#63ddff'},
    {id:'fold', name:'折纸', spread:.48, width:1.09, cap:1.09, bend:0,
     fill:'#90d7c5', alpha:.29, rim:'#cdeedd', line:.018, edge:.68, cue:'#ffe091'},
    {id:'trace', name:'骨点', spread:.32, width:.98, cap:1.42, bend:.045,
     fill:'#9bcaff', alpha:.08, rim:'#aac8ea', line:.015, edge:.40, cue:'#9ceafb'},
    {id:'classic', name:'初代', spread:0, width:1, cap:1.42, bend:0,
     fill:'#99cbec', alpha:.25, rim:'#ecf8ff', line:.023, edge:.86, cue:'#6fffe0'}
  ];
  window.typingHandStyles = skins.map(({id, name}) => ({id, name}));
  const resolve = id => skins.find(s => s.id === id) || skins[0];
  const mapping = {};
  ['QAZ1','WSX2','EDC3','RFVTGB45','','P0','OL9','IK8','UJMYHN67',''].forEach((s,i)=>{
    for(const l of s) mapping[(/\d/.test(l)?'Digit':'Key')+l] = i;
  });
  Object.assign(mapping,{Space:9,Comma:7,Period:6,Slash:5,Backquote:0,Tab:0,CapsLock:0,ShiftLeft:0,ShiftRight:5,Escape:0});
  for(const c of 'Semicolon Quote Enter BracketLeft BracketRight Backslash Minus Equal Backspace'.split(' ')) mapping[c]=5;

  const pt = (x,y) => ({x,y});
  const sum = (a,b,r=1) => pt(a.x+b.x*r,a.y+b.y*r);
  const delta = (a,b) => sum(a,b,-1);
  const mix = (a,b,r) => sum(a,delta(b,a),r);
  const unit = p => { const n=Math.hypot(p.x,p.y)||1; return pt(p.x/n,p.y/n) };
  const fmt = p => p.x.toFixed(3)+' '+p.y.toFixed(3);
  const capR = [.236,.264,.275,.267,.306];
  const roots = [pt(-2.80,1.91),pt(-1.99,1.68),pt(-1.17,1.56),pt(-.34,1.70),pt(.07,2.87)];
  const sides = [[pt(-3.13,2.04),pt(-2.51,1.75)],[pt(-2.34,1.66),pt(-1.64,1.47)],
                 [pt(-1.52,1.46),pt(-.81,1.46)],[pt(-.70,1.45),pt(.02,1.71)],[pt(.17,2.29),pt(.76,2.77)]];

  const relaxed = [pt(-3,.36),pt(-2,.10),pt(-1,-.025),pt(0,.14),pt(.42,1.92)];
  const original = [pt(-3,.25),pt(-2,.13),pt(-1,.055),pt(0,.14),pt(.82,2.04)];

  function pose(i,to,skin) {
    const classic = skin.id==='classic';
    const homes = classic ? original : relaxed;
    const move=pt(0,0);
    if(i>=0 && i!==4) {
      const d=delta(to,homes[i]);
      const reach=d.x<0&&i===0?1.23:d.x>0&&i===3 ? .92 : .58;
      move.x=Math.sign(d.x)*Math.max(Math.abs(d.x)*.35,Math.abs(d.x)-reach);
      move.x=Math.min(.45,move.x);
      move.y=d.y>0?d.y*.62:Math.min(.40*d.y,d.y+(i===0 ? .92 : 1.13));
    }
    const follow = move.y>0 ? .61 : classic ? .76 : .94;
    const tips=homes.map((p,k)=>i===k?to:sum(p,move,k===4?1:follow));
    if(i!==4) tips[4].x=Math.min(1.24,.91+.65*Math.abs(tips[4].y-2),tips[4].x);
    // Stagger resting fingertips beside a raised finger to avoid crossing its outline.
    const gap = j => classic ? .76 : .90 + Math.max(0,tips[j].y-tips[j+1].y)*.43;
    for(let j=i-1;j>=0&&i!==4;j--) tips[j].x=Math.min(tips[j].x,tips[j+1].x-gap(j));
    for(let j=i+1;i>=0&&j<4;j++) tips[j].x=Math.max(tips[j].x,tips[j-1].x+gap(j-1));
    // Rotate the wrist inward for the lower row. Interpolate this offset with the
    // fingers so they stay apart while travelling between distant rows.
    const inward=skin.spread*Math.min(.90,Math.max(0,move.y)*1.9);
    move.x+=inward-skin.spread;
    if(i!==4)tips[4].x+=inward*.52;
    return [move,...tips];
  }

  const add=(p,n,a={})=>{
    const e=document.createElementNS('http://www.w3.org/2000/svg',n);
    for(const [k,v] of Object.entries(a)) e.setAttribute(k,v);
    p.append(e);
    return e;
  };
  function path(parent, stroke, width, fill='none', attrs={}) {
    return add(parent,'path',{stroke,'stroke-width':width,fill,...attrs});
  }
  // Gradients are resolved across the document, including all picker thumbnails.
  let nextPalette=0;
  function palette(svg,skin) {
    const id='typingHand'+(++nextPalette);
    const defs=add(svg,'defs');
    function grad(k,stops) {
      const g=add(defs,'linearGradient',{id:id+k,x1:'0%',y1:'0%',x2:'0%',y2:'100%'});
      for(const [offset,color,alpha] of stops) add(g,'stop',{offset,'stop-color':color,'stop-opacity':alpha});
    }
    const {fill,alpha,rim,edge,cue}=skin;
    if(skin.id==='classic') {
      grad('skin',[[0,'#cbebff',.20],[.38,'#99cbec',.25],[.68,'#7fadd5',.31],[1,'#a6daff',.12]]);
      grad('edge',[[0,'#ecf8ff',.86],[.4,'#cceaff',.74],[1,'#b9e1ff',.40]]);
      grad('nail',[[0,'#e9fbff',.3],[.9,'#c1edff',.05]]);
      grad('cue',[[0,'#50ffcf',.35],[.38,'#47ebcf',.47],[1,'#46ffdd',0]]);
    } else {
      grad('skin',[[0,fill,alpha*.80],[.30,fill,alpha],[.65,fill,alpha*1.18],[1,fill,alpha*.74]]);
      grad('edge',[[0,rim,edge],[.52,rim,edge*.84],[1,rim,edge*.28]]);
      grad('cue',[[0,cue,.25],[.52,cue,.23],[1,cue,0]]);
    }
    return key=>'url(#'+id+key+')';
  }
  // Each theme gets only the vector marks it needs. Coordinates for the wrist,
  // nail and finger panels are local, so they follow each joint as it moves.
  function details(base,skin,href) {
    const {id,rim,cue}=skin;
    const palm=add(base,'g');
    const ornament=(d,fill,stroke='none',width=.02,opacity=.75,extra={})=>
      path(palm,stroke,width,fill,{d,opacity,...extra});
    const star='M0 -1 Q.08 -.11 .75 0 Q.08 .11 0 1 Q-.08 .11 -.75 0 Q-.08 -.11 0 -1Z';
    const oval='M-.64 -.15 Q-.69 -.77 0 -.77 Q.69 -.77 .64 -.15 L.59 .38 Q.52 .79 0 .79 Q-.52 .79 -.59 .38 Z';
    const tipMarks=[];
    const nails=(d,fill,stroke,width,opacity,attrs={})=>{
      for(let i=0;i<5;i++) tipMarks.push(path(base,stroke,width,fill,{d,opacity,...attrs}));
    };
    const stripe='M-3.09 3.47 Q-2.04 3.86 -.31 3.28';
    let inner,accent,joints,lines,nodes;
    switch(id) {
      case 'pearl':
        nails('M-.58 .25 Q-.52 -1.13 .08 -.91 Q.78 -.67 .51 .48 Q.29 .98 -.36 .69 Q-.61 .61 -.58 .25Z M-.33 .05 Q-.38 -.44 -.10 -.55',
          '#fbd3bf',rim,.053,.58,{'fill-opacity':.63});
        joints=path(base,rim,.014,'none',{opacity:.47});
        ornament('M-3.08 3.27 Q-1.72 3.68 -.21 3.17','none','#ffe9b1',.044);
        ornament('M-2 3.41l.14-.14 .14.14-.14.14Z','#fff0ca',rim);
        break;
      case 'halo':
        inner=path(base,rim,.020,'none',{opacity:.46});
        nails('M-.68 .26 C-.84 -.56 -.09 -.92 .53 -.55','none',rim,.105,.84);
        ornament(stripe,'none',cue,.033,.75);
        break;
      case 'pencil':
        inner=path(base,rim,.017,'none',{opacity:.70,transform:'translate(-.042 .048)'});
        nails('M-.63 .13l.23-.49 M-.59 .39l.48-1 M-.36 .54l.48-1 M-.10 .57l.32-.68','none',rim,.055,.5);
        joints=path(base,rim,.016,'none',{opacity:.64});
        lines=path(base,rim,.017,'none',{opacity:.39,'stroke-dasharray':'.51 .09 .035 .08'});
        break;
      case 'knit':
        inner=path(base,rim,.022,'none',{opacity:.78,'stroke-dasharray':'.061 .07'});
        nails('M-.69 .03 Q0 -.22 .69 .03 M-.69 .27 Q0 .04 .69 .27','none',rim,.095,.65);
        ornament('M-3.05 3.14Q-1.85 3.59 -.04 2.98L-.75 3.96Q-1.87 4.33-3.04 3.93Z','#b8674a',rim,.021,.55);
        ornament('M-3.01 3.31Q-1.68 3.77-.23 3.14','none','#ffe1bc',.084);
        ornament('M-2.98 3.6Q-1.6 4.03-.48 3.43','none',rim,.23,.7,{'stroke-dasharray':'.01 .157','stroke-linecap':'butt'});
        break;
      case 'astral':
        nails(star,'#fff2bc','none',0,.76,{});
        ornament('M-2.85 2.26l.61.41.5-.5.51.83.63-.35M-2.24 2.67l.56.58','none',rim,.015,.68);
        for(const [x,y,r] of [[-2.85,2.26,.09],[-2.24,2.67,.13],[-1.74,2.17,.12],[-1.23,3,.16],[-.60,2.65,.09],[-1.68,3.25,.075]]){
          ornament(star,'#fff2be','none',0,.96,{transform:'translate('+x+' '+y+') scale('+r+')'});
        }
        break;
      case 'paws':
        nails('M-.60 -.04 Q0 -.94 .60 -.04 Q.79 .56 0 .54 Q-.79 .56 -.60 -.04Z','#ff9db4','#fff8fa',.07,.79);
        ornament('M-1.98 2.64 C-1.84 2.42 -1.56 2.42 -1.41 2.64 C-1.17 2.85 -1.25 3.07 -1.57 3 Q-1.68 2.96 -1.82 3 C-2.14 3.07 -2.22 2.85 -1.98 2.64Z',
           '#ffacc6','#fff3f7',.023,.9);
        for(const [cx,cy,angle] of [[-2.15,2.48,-22],[-1.86,2.28,-11],[-1.54,2.28,10],[-1.25,2.48,22]]){
          add(palm,'ellipse',{cx,cy,rx:.114,ry:.151,transform:'rotate('+angle+' '+cx+' '+cy+')',fill:'#ffacc6',stroke:rim,'stroke-width':.017,opacity:.94});
        }
        break;
      case 'armor':
        nails('M-.66 .34V-.5L-.4-.7H.4L.66-.5V.34L0 .75Z','#96c3d9',rim,.054,.72,{'fill-opacity':.48});
        joints=path(base,rim,.036,'none',{opacity:.85});
        lines=path(base,'#baddfc',.016,'#769bbf',{opacity:.68,'fill-opacity':.45});
        ornament('M-2.82 2.24L-.41 2.08-.60 3.13-1.45 3.53-2.67 3.26Z','#587c9a',rim,.026,.74);
        ornament('M-2.63 2.43l1.08.51.95-.65M-2.57 2.72l1.04.49.87-.58','none',cue,.065,.96);
        break;
      case 'fold':
        accent=path(base,rim,.011,'#fff9cf',{opacity:.42,'fill-opacity':.56});
        ornament('M-3.08 2.14L-.13 2.05-1.57 3.68Z','#e9ffd7',rim,.015,.39);
        ornament('M-1.57 3.68L-.13 2.05 .31 2.70Z','#448f83','none',0,.52);
        ornament('M-3.08 2.14L-1.57 3.68-2.92 3.34Z','#83beb6','none',0,.48);
        break;
      case 'trace':
        lines=path(base,rim,.037,'none',{opacity:.79});
        nodes=path(base,rim,.014,'#c6ecff',{opacity:.81});
        break;
      case 'classic':
        joints=path(base,'#daf3ff',.016,'none',{'stroke-opacity':.47});
        lines=path(base,'#dcf3ff',.014,'none',{'stroke-opacity':.26});
        nails(oval,href('nail'),'#e6f7ff',.014,1,{'stroke-opacity':.58});
        break;
    }
    function finger({j,p,root,v,n,r,a,l,h,chosen,knuckle,basePoint},paths) {
      if(tipMarks[j]) {
        const tip=tipMarks[j],center=sum(p,v,-.022);
        tip.setAttribute('transform','translate('+fmt(center)+') rotate('+
          (Math.atan2(v.x,-v.y)*180/Math.PI)+') scale('+(id==='astral'?r*.61:r)+')');
        tip.style.display=chosen&&id!=='classic'?'none':'';
        if(id==='classic')tip.setAttribute('opacity',chosen ? .28 : 1);
      }
      if(id==='fold')paths.accent+='M'+fmt(a)+'L'+fmt(l)+'L'+fmt(h)+'Z';
      if(id==='armor' || id==='trace') {
        const socket=basePoint(-1.66+(j-1.5)*.24,3.55);
        const dot=(q,size)=>'M'+fmt(sum(q,pt(-size,0)))+'a'+size+' '+size+' 0 1 0 '+(2*size)+' 0a'+size+' '+size+' 0 1 0 '+(-2*size)+' 0Z';
        if(id==='armor'){
          const panel=(q,rx,ry)=>[[-1,-.58],[-.62,-1],[.62,-1],[1,-.58],[1,.58],[.62,1],[-.62,1],[-1,.58]]
            .map(([x,y],i)=>(i?'L':'M')+fmt(sum(sum(q,n,x*rx),v,y*ry))).join('')+'Z';
          paths.lines+=panel(knuckle,r*.81,.24);
          paths.joints+='M'+fmt(sum(knuckle,n,-r*.59))+'L'+fmt(sum(knuckle,n,r*.59));
        }else{
          paths.lines+='M'+fmt(p)+'L'+fmt(knuckle)+'L'+fmt(root)+'L'+fmt(socket);
          paths.nodes+=dot(p,.048)+dot(knuckle,.061)+dot(root,.074)+dot(socket,.045);
        }
      }else if(joints) {
        for(const k of id==='pearl'?[0]:[0,.061]) {
          const center=sum(knuckle,v,k),e=k ? .085 : .137;
          paths.joints+='M'+fmt(sum(center,n,-e))+' Q'+fmt(sum(center,v,.049))+' '+fmt(sum(center,n,e));
        }
        if(j<4&&lines) {
          const begin=sum(root,pt(0,.44)), end=basePoint(-2.67+j*.52,3.93);
          paths.joints+='M'+fmt(sum(begin,pt(-.17,0)))+' q.13 -.10 .30 -.052';
          paths.lines+='M'+fmt(sum(begin,pt(.07,.17)))+' Q'+fmt(mix(sum(begin,pt(.04,.41)),end,.36))+' '+fmt(end);
        }
      }
    }
    function finish(paths,contour,offset) {
      palm.setAttribute('transform','translate('+fmt(offset)+')');
      inner?.setAttribute('d',id==='pencil'?contour:paths.inner);
      for(const [key,object] of Object.entries({accent,lines,joints,nodes})) if(object)object.setAttribute('d',paths[key]);
    }
    return {finger,finish};
  }
  window.makeHands=function(svg,centers,styleId='paper') {
    const unitKey=Math.abs(centers.KeyF.x-centers.KeyD.x);
    const reduced=window.matchMedia('(prefers-reduced-motion: reduce)');
    let currentSkin=resolve(styleId),targets=[null,null],frame=0,visible=true,disposed=false;
    function build(side,skin,href) {
      const origin=side?centers.KeyJ:centers.KeyF,dir=side?-1:1;
      const base=add(svg,'g',{'data-side':side?'right':'left',transform:'translate('+fmt(origin)+') scale('+(dir*unitKey)+' '+unitKey+')',
        'stroke-linecap':'round','stroke-linejoin':'round'});
      const body=path(base,href('edge'),skin.line,href('skin'));
      const glow=path(base,'none',0,href('cue'));
      const markings=details(base,skin,href);
      const classic=skin.id==='classic', clean=skin.id==='paper';
      const edge=path(base,skin.cue,classic ? .028 : .054);
      const mark=clean?add(base,'circle',{fill:'#c2e2ff',r:.085,opacity:.9}):null;
      const ring=add(base,'circle',{fill:'none',stroke:skin.cue,'stroke-width':.033});
      let code, start=pose(-1,null,skin),dest=start,current=start,finger=-1,since=-1000,
          duration=0,down=false,beat=-1e3,pending,until=-1e3;
      function set(c,now,immediate=false){
        pending=c;
        if(!immediate&&(code===c||now<until))return;
        if(immediate)until=-1e3;
        code=c;finger=c==null?-1:mapping[c]%5;
        const p=centers[c];
        start=current;dest=pose(finger,p?pt((p.x-origin.x)*dir/unitKey,(p.y-origin.y)/unitKey):null,skin);
        since=now;
        duration=(immediate||reduced.matches)?0:Math.min(175,84+25*Math.max(...start.map((v,k)=>Math.hypot(v.x-dest[k].x,v.y-dest[k].y))));
        down=false;beat=-1e3;
      }
      function draw(now) {
        if(now>=until&&code!==pending)set(pending,now);
        const t=duration?Math.max(0,Math.min(1,(now-since)/duration)):1;
        const w=t*t*(3-2*t);
        current=t===1?dest:start.map((p,j)=>mix(p,dest[j],w));
        const [offset,...tips]=current;
        // Keep the wrist behind the board's fade even at the number row.
        const wristEnd=(clean?4.2:6)-Math.min(offset.y,0);
        const rootAt=p=>sum(offset,p);
        const b=(x,y)=>rootAt(pt(x,y)),B=(x,y)=>fmt(b(x,y));
        const pressure=down?1:Math.max(0,1-Math.max(0,now-beat)/110);
        const paths={inner:'',joints:'',lines:'',nodes:'',accent:''};
        let d=classic?'M'+B(-3.32,6)+' C'+B(-3.10,4.08)+' '+B(-3.27,3.20)+' '+B(-3.13,2.04):
          'M'+B(-3.67,wristEnd)+' C'+B(-3.59,4.6)+' '+B(-3.01,4.12)+' '+B(-3.17,3.24)+
          ' C'+B(-3.24,2.88)+' '+B(-3.23,2.39)+' '+B(-3.13,2.04);
        edge.style.display=glow.style.display=ring.style.display=finger<0?'none':'';
        for(let j=0;j<5;j++){
          const [a,z]=sides[j].map(rootAt),p=tips[j],root=rootAt(roots[j]),thumb=j===4,chosen=j===finger;
          const v=unit(delta(p,root)),n=pt(-v.y,v.x),r=capR[j]*skin.width+(chosen?.021*pressure:0);
          const l=sum(p,n,-r),h=sum(p,n,r);
          if(j>0&&j<4){
            const q=rootAt(sides[j-1][1]);
            d+='C'+fmt(sum(q,pt(.022,.145)))+' '+fmt(sum(a,pt(-.035,.145)))+' '+fmt(a);
          }else if(thumb){
            d+='C'+B(.025,1.89)+' '+B(-.062,2.39)+' '+fmt(a);
          }
          const c1=thumb?sum(a,pt(.16,-.07)):sum(mix(a,l,.33),pt(-.035-skin.bend,.02));
          const c2=sum(l,v,-Math.min(.54,Math.hypot(a.x-l.x,a.y-l.y)*.43));
          const c3=sum(h,v,-Math.min(.54,Math.hypot(z.x-h.x,z.y-h.y)*.43));
          const c4=thumb?sum(z,pt(.11,-.19)):sum(mix(z,h,.33),pt(.035-skin.bend,.02));
          const cap=skin.id==='fold'?'L'+fmt(sum(sum(p,n,-r*.42),v,r))+'L'+fmt(sum(sum(p,n,r*.42),v,r))+'L'+fmt(h):
            'C'+fmt(sum(l,v,r*skin.cap))+' '+fmt(sum(h,v,r*skin.cap))+' '+fmt(h);
          const shape='C'+fmt(c1)+' '+fmt(c2)+' '+fmt(l)+cap+' C'+fmt(c3)+' '+fmt(c4)+' '+fmt(z);
          d+=shape;
          if(chosen) {
            const outline='M'+fmt(a)+shape;
            edge.setAttribute('d',outline);
            edge.setAttribute('opacity',clean?0:classic?1:.87+.13*pressure);
            glow.setAttribute('d',outline+'Z');
            ring.setAttribute('cx',p.x);ring.setAttribute('cy',p.y);ring.setAttribute('r',.349-.056*pressure);
            ring.setAttribute('stroke-width',.029+.030*pressure);
            ring.setAttribute('opacity',clean||classic||skin.id==='halo'||skin.id==='trace'?1:pressure*.7);
            glow.setAttribute('opacity',clean?0:.76+.24*pressure);
          }
          const knuckle=mix(p,root,thumb ? .62 : .57);
          if(skin.id==='knit'||skin.id==='halo'){
            const g=q=>fmt(mix(q,p,.18));
            paths.inner+='M'+g(a)+' C'+g(c1)+' '+g(c2)+' '+g(l)+' C'+g(sum(l,v,r*skin.cap))+' '+g(sum(h,v,r*skin.cap))+' '+g(h)+' C'+g(c3)+' '+g(c4)+' '+g(z);
          }
          markings.finger({j,p,root,v,n,r,a,l,h,chosen,knuckle,basePoint:b},paths);
        }
        d+=classic?'C'+B(.41,3.44)+' '+B(-.40,3.59)+' '+B(-.56,4.42)+' L'+B(-.77,6)+'Z':
          'C'+B(.44,3.33)+' '+B(-.62,3.54)+' '+B(-.94,4.25)+' C'+B(-1.05,4.48)+' '+B(-1.27,5.28)+' '+B(-1.48,wristEnd)+'Z';
        if(clean){
          // Original compact illustration: keep the hands below the letters.
          // The key-side ring travels; the hand never grows a finger across the board.
          const guide='M-2.55 4.18 C-2.58 3.82 -2.75 3.57 -2.92 3.23 L-3.26 2.60 C-3.39 2.35 -3.18 2.24 -3.03 2.43 L-2.71 2.79 L-2.90 2.10 C-2.97 1.85 -2.70 1.79 -2.62 2.02 L-2.38 2.65 L-2.48 1.89 C-2.51 1.61 -2.20 1.58 -2.16 1.86 L-2.03 2.61 L-1.98 1.94 C-1.95 1.70 -1.67 1.74 -1.68 1.99 L-1.71 2.88 C-1.65 3.09 -1.52 3.06 -1.32 2.87 C-.99 2.57 -.84 2.83 -1.05 3.07 L-1.54 3.69 C-1.66 3.86 -1.70 4.01 -1.69 4.18Z';
          body.setAttribute('d',guide);
          body.setAttribute('transform','translate(1.65 .37)');
          const points=[[-3.11,2.50],[-2.75,2.10],[-2.32,1.94],[-1.82,2.02],[-1.16,2.96]];
          mark.style.display=finger<0?'none':'';
          if(finger>=0){
            mark.setAttribute('cx',points[finger][0]+1.65);
            mark.setAttribute('cy',points[finger][1]+.37);
            mark.setAttribute('r',.080+.022*pressure);
          }
        }else body.setAttribute('d',d);

        markings.finish(paths,d,offset);
        return t<1||(pressure>0&&!down)||pending!==code;
      }
      return {set,draw,press(c,v){
        if(c==null||c!==code&&c!==pending)return;
        if(v) {
          // Land before acknowledging a keystroke even if it arrived mid-reach.
          const now=performance.now();
          until=0;set(c,now);duration=0;beat=now;
          until=now+(reduced.matches?0:37);
        }
        down=v;
      }};
    }
    let hands=[];
    function stop() {
      if(frame)cancelAnimationFrame(frame);
      frame=0;
    }
    function animate(now) {
      frame=0;
      if(!visible||disposed)return;
      const left=hands[0].draw(now),right=hands[1].draw(now);
      if(left||right)wake();
    }
    function wake(){if(!frame&&visible&&!disposed)frame=requestAnimationFrame(animate)}
    function update(immediate){
      const now=performance.now();
      if(immediate)stop();
      hands.forEach((h,j)=>{
        h.set(targets[j],now,immediate);
        if(immediate)h.draw(now);
      });
      if(!immediate)wake();
    }
    function mount(){
      svg.replaceChildren();
      const href=palette(svg,currentSkin);
      hands=[build(0,currentSkin,href),build(1,currentSkin,href)];
      update(true);
    }
    function cue(c,s,immediate=false) {
      if(disposed)return;
      targets=[null,null];
      for(const k of [s,c])if(k&&centers[k]&&Object.hasOwn(mapping,k))targets[Math.floor(mapping[k]/5)]=k;
      update(immediate);
    }
    mount();
    return {
      cue(c,s){cue(c,s)},
      preview(c,s){cue(c,s,true)},
      setStyle(id){
        const next=resolve(id);
        if(next===currentSkin||disposed)return;
        currentSkin=next;
        mount();
      },
      press(c){hands.forEach(h=>h.press(c,true));wake()},
      release(c){hands.forEach(h=>h.press(c,false));wake()},
      show(v){visible=!!v;svg.style.display=v?'':'none';if(v)wake();else stop()},
      destroy(){disposed=true;stop();hands=[];svg.replaceChildren()}
    };
  };
})();
