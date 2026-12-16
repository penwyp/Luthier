/* Local coordinates run from little finger to thumb in key-pitch units. */
window.makeHands=function(svg,centers) {
  const ns='http://www.w3.org/2000/svg', id='hand'+Math.random().toString(36).slice(2), href=k=>'url(#'+id+k+')';
  const add=(p,n,a={})=>{const e=document.createElementNS(ns,n);for(const k in a)e.setAttribute(k,a[k]);p.append(e);return e;};
  svg.replaceChildren();
  const defs=add(svg,'defs');
  function grad(k,stops,atts={x1:'0%',y1:'0%',x2:'0%',y2:'100%'}){
    let g=add(defs,'linearGradient',{id:id+k,...atts});
    for(let [offset,color,alpha] of stops)add(g,'stop',{offset,'stop-color':color,'stop-opacity':alpha});
  }
  grad('skin',[[0,'#cbebff',.20],[.38,'#99cbec',.25],[.68,'#7fadd5',.31],[1,'#a6daff',.12]]);
  grad('edge',[[0,'#ecf8ff',.86],[.4,'#cceaff',.74],[1,'#b9e1ff',.40]]);
  grad('nail',[[0,'#e9fbff',.3],[.9,'#c1edff',.05]]);
  grad('cue',[[0,'#50ffcf',.35],[.38,'#47ebcf',.47],[1,'#46ffdd',0]]);
  const u=Math.abs(centers.KeyF.x-centers.KeyD.x),active='#6fffe0';
  const mapping={};
  ['QAZ1','WSX2','EDC3','RFVTGB45','','P0','OL9','IK8','UJMYHN67',''].forEach((s,i)=>{
    for(let l of s)mapping[(/\d/.test(l)?'Digit':'Key')+l]=i;
  });
  Object.assign(mapping,{Space:9,Comma:7,Period:6,Slash:5,Backquote:0,Tab:0,CapsLock:0,ShiftLeft:0,ShiftRight:5,Escape:0});
  for(let c of 'Semicolon Quote Enter BracketLeft BracketRight Backslash Minus Equal Backspace'.split(' '))mapping[c]=5;
  const reduced=window.matchMedia('(prefers-reduced-motion: reduce)');
  const pt=(x,y)=>({x,y}), sum=(a,b,r=1)=>pt(a.x+b.x*r,a.y+b.y*r), delta=(a,b)=>sum(a,b,-1), mix=(a,b,r)=>sum(a,delta(b,a),r),
    unit=p=>{let n=Math.hypot(p.x,p.y)||1;return pt(p.x/n,p.y/n)}, fmt=p=>p.x.toFixed(3)+' '+p.y.toFixed(3);
  const capR=[.236,.264,.275,.267,.306],roots=[pt(-2.80,1.91),pt(-1.99,1.68),pt(-1.17,1.56),pt(-.34,1.70),pt(.07,2.87)];
  const homes=[pt(-3,.25),pt(-2,.13),pt(-1,.055),pt(0,.14),pt(.82,2.04)];
  function pose(i,to){
    let move=pt(0,0);
    if(i>=0&&i!==4){
      let d=delta(to,homes[i]);
      const reach=d.x<0&&i===0?1.23:d.x>0&&i===3 ? .92:.58;
      move.x=Math.sign(d.x)*Math.max(Math.abs(d.x)*.35,Math.abs(d.x)-reach);
      move.x=Math.min(.45,move.x);
      move.y=d.y>0?d.y*.62:Math.min(.40*d.y,d.y+(i===0 ? .92:1.13));
    }
    const tips=homes.map((p,k)=>i===k?to:sum(p,move,k===4?1:(move.y>0 ? .61:.76)));
    if(i!==4)tips[4].x=Math.min(1.24,.91+.65*Math.abs(tips[4].y-2),tips[4].x);
    for(let j=i-1;j>=0&&i!==4;j--)tips[j].x=Math.min(tips[j].x,tips[j+1].x-.76);
    for(let j=i+1;i>=0&&j<4;j++)tips[j].x=Math.max(tips[j].x,tips[j-1].x+.76);
    return [move,...tips];
  }
  function build(side){
    const origin=side?centers.KeyJ:centers.KeyF, dir=side?-1:1;
    let base=add(svg,'g',{transform:'translate('+fmt(origin)+') scale('+(dir*u)+' '+u+')','stroke-linecap':'round','stroke-linejoin':'round'});
    const path=(p,stroke,width,fill='none',a={})=>add(p,'path',{stroke,'stroke-width':width,fill,...a});
    const body=path(base,href('edge'),.023,href('skin'));
    const glow=path(base,'none',0,href('cue'));
    const edge=path(base,active,.028);
    const tendon=path(base,'#dcf3ff',.014,'none',{'stroke-opacity':.26});
    const joints=path(base,'#daf3ff',.016,'none',{'stroke-opacity':.47});
    const nails=Array.from({length:5},()=>path(base,'#e6f7ff',.014,href('nail'),{d:'M-.64 -.15 Q-.69 -.77 0 -.77 Q.69 -.77 .64 -.15 L.59 .38 Q.52 .79 0 .79 Q-.52 .79 -.59 .38 Z','stroke-opacity':.58}));
    const ring=add(base,'circle',{fill:'none',stroke:active,'stroke-width':.033});
    let code, start=pose(-1), dest=start, current=start, finger=-1, since=-1000, duration=0, down=false,beat=-1e3, pending, until=-1e3;
    function set(c,now){
      pending=c;
      if(code===c||now<until)return;
      code=c;finger=c==null?-1:mapping[c]%5;
      const p=centers[c];
      start=current;dest=pose(finger,p?pt((p.x-origin.x)*dir/u,(p.y-origin.y)/u):null);
      since=now; duration=reduced.matches?0:Math.min(175,84+25*Math.max(...start.map((v,k)=>Math.hypot(v.x-dest[k].x,v.y-dest[k].y))));
      down=false;beat=-1e3;
    }
    function draw(now){
      if(now>=until&&code!==pending)set(pending,now);
      const t=duration?Math.max(0,Math.min(1,(now-since)/duration)):1;
      const w=t*t*(3-2*t);
      current=t===1?dest:start.map((p,j)=>mix(p,dest[j],w));
      const [m,...tips]=current;
      const b=(x,y)=>sum(m,pt(x,y)), B=(x,y)=>fmt(b(x,y));
      const sides=[[b(-3.13,2.04),b(-2.51,1.75)],[b(-2.34,1.66),b(-1.64,1.47)],[b(-1.52,1.46),b(-.81,1.46)],[b(-.70,1.45),b(.02,1.71)],[b(.17,2.29),b(.76,2.77)]];
      let d='M'+B(-3.32,6)+' C'+B(-3.10,4.08)+' '+B(-3.27,3.20)+' '+fmt(sides[0][0]), detail='',line='';
      const pressure=down?1:Math.max(0,1-Math.max(0,now-beat)/110);
      edge.style.display=glow.style.display=ring.style.display=finger<0?'none':'';
      for(let j=0;j<5;j++){
        const [a,z]=sides[j], p=tips[j], root=sum(roots[j],m),thumb=j===4,chosen=j===finger;
        const v=unit(delta(p,root)), n=pt(-v.y,v.x),r=capR[j]+(chosen ? .021*pressure:0);
        const l=sum(p,n,-r),h=sum(p,n,r);
        if(j>0&&j<4){
          let q=sides[j-1][1];
          d+='C'+fmt(sum(q,pt(.022,.145)))+' '+fmt(sum(a,pt(-.035,.145)))+' '+fmt(a);
        }else if(thumb){
          d+='C'+B(.025,1.89)+' '+B(-.062,2.39)+' '+fmt(a);
        }
        const c1=thumb?sum(a,pt(.16,-.07)):sum(mix(a,l,.33),pt(-.035,.02));
        const c2=sum(l,v,-Math.min(.54,Math.hypot(a.x-l.x,a.y-l.y)*.43));
        const c3=sum(h,v,-Math.min(.54,Math.hypot(z.x-h.x,z.y-h.y)*.43));
        const c4=thumb?sum(z,pt(.11,-.19)):sum(mix(z,h,.33),pt(.035,.02));
        const shape='C'+fmt(c1)+' '+fmt(c2)+' '+fmt(l)+' C'+fmt(sum(l,v,r*1.42))+' '+fmt(sum(h,v,r*1.42))+' '+fmt(h)+' C'+fmt(c3)+' '+fmt(c4)+' '+fmt(z);
        d+=shape;
        if(chosen){
          let outline='M'+fmt(a)+shape;
          edge.setAttribute('d',outline);glow.setAttribute('d',outline+'Z');
          ring.setAttribute('cx',p.x);ring.setAttribute('cy',p.y);ring.setAttribute('r',.349-.056*pressure);
          ring.setAttribute('stroke-width',.029+.030*pressure);
          glow.setAttribute('opacity',.76+.24*pressure);
        }
        let nailCenter=sum(p,v,-.022);
        nails[j].setAttribute('transform','translate('+fmt(nailCenter)+') rotate('+(Math.atan2(v.x,-v.y)*180/Math.PI)+') scale('+r+')');
        nails[j].setAttribute('opacity',chosen ? .28:1);
        const knuckle=mix(p,root,thumb ? .62:.57);
        for(let k of [0,.061]){
          const center=sum(knuckle,v,k), e=k ? .085:.137;
          detail+='M'+fmt(sum(center,n,-e))+' Q'+fmt(sum(center,v,.049))+' '+fmt(sum(center,n,e));
        }
        if(!thumb){
          const begin=sum(root,pt(0,.44));
          detail+='M'+fmt(sum(begin,pt(-.17,0)))+' q.13 -.10 .30 -.052';
          const end=b(-2.67+j*.52,3.93);
          line+='M'+fmt(sum(begin,pt(.07,.17)))+' Q'+fmt(mix(sum(begin,pt(.04,.41)),end,.36))+' '+fmt(end);
        }
      }
      d+='C'+B(.41,3.44)+' '+B(-.40,3.59)+' '+B(-.56,4.42)+' L'+B(-.77,6)+'Z';
      body.setAttribute('d',d);joints.setAttribute('d',detail);tendon.setAttribute('d',line);
      return t<1||pressure>0&&!down||pending!==code;
    }
    draw(0);
    return {set,draw,press(c,v){
      if(c==null||c!==code&&c!==pending)return;
      const now=performance.now();
      if(v){
        // Land before acknowledging a keystroke even if it arrived mid-reach.
        until=0;set(c,now);duration=0;beat=now;
        until=now+(reduced.matches?0:37);
      }
      down=v;
    }};
  }
  const hands=[build(0),build(1)];
  let af=0,visible=true;
  function animate(now){
    af=0;if(!visible)return;
    const a=hands[0].draw(now),b=hands[1].draw(now);
    if(a||b)wake();
  }
  function wake(){if(!af&&visible)af=requestAnimationFrame(animate)}
  return {
    cue(c,s){
      const targets=[null,null];
      for(let k of [s,c])if(k&&centers[k]&&Object.hasOwn(mapping,k))targets[Math.floor(mapping[k]/5)]=k;
      const now=performance.now();hands.forEach((h,j)=>h.set(targets[j],now));wake();
    },
    press(c){hands.forEach(h=>h.press(c,true));wake()},
    release(c){hands.forEach(h=>h.press(c,false));wake()},
    show(v){visible=!!v;svg.style.display=v?'':'none';if(v)wake()}
  };
};
