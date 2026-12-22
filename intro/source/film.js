(() => {
'use strict';
const film=document.getElementById('film'), sky=document.getElementById('sky');
const dpr=2; // Render type and fillets at 2x even for 1080p delivery.
film.width=1920*dpr; film.height=1080*dpr;
const g=film.getContext('2d',{alpha:false});
const {sin,cos,PI,abs,max,min,sqrt,pow,exp,round}=Math;
const clamp=t=>max(0,min(1,t)), mix=(a,b,f)=>a+(b-a)*f, smooth=f=>f*f*(3-2*f);
const white=a=>'rgba(255,255,255,'+clamp(a)+')', black=a=>'rgba(0,0,0,'+clamp(a)+')';
let t=0;
const lin=(a,b)=>clamp((t-a)/(b-a)), ease=(a,b)=>smooth(lin(a,b)), out=(a,b)=>1-pow(1-lin(a,b),4);
function layer(x,y,s,alpha,fn){
 if(alpha<=0||s<=0)return;
 g.save();g.translate(x,y);g.scale(s,s);g.globalAlpha*=clamp(alpha);fn();g.restore();
}
function gradient(gr,stops){for(let [p,c] of stops)gr.addColorStop(p,c);return gr;}
const grad=(x,y,X,Y,...stops)=>gradient(g.createLinearGradient(x,y,X,Y),stops);
const glow=(x,y,r,...stops)=>gradient(g.createRadialGradient(x,y,0,x,y,r),stops);
function box(x,y,w,h,r=0){g.beginPath();g.roundRect(x,y,w,h,r);}
function fill(style,p){g.fillStyle=style;p?g.fill(p):g.fill();}
function rect(x,y,w,h,r,c){box(x,y,w,h,r);fill(c);}
function line(c,w,p){g.strokeStyle=c;g.lineWidth=w;p?g.stroke(p):g.stroke();}
function dot(x,y,r,c){g.beginPath();g.arc(x,y,r,0,2*PI);fill(c);}
function text(msg,x,y,size,weight=500,color='#fff',align='left',space=0){
 g.font=weight+' '+size+'px -apple-system, BlinkMacSystemFont, "SF Pro Display", system-ui, sans-serif';
 g.textBaseline='middle';g.textAlign=align;g.letterSpacing=space+'px';g.fillStyle=color;g.fillText(msg,x,y);
}
function shadow(blur,offset,color,fn){
 const tr=g.getTransform().a;
 g.save();g.shadowBlur=blur*tr;g.shadowOffsetY=offset*tr;g.shadowColor=color;fn();g.restore();
}
const green='#38db69',blue='#2b9aff',amber='#ffad24';
function live(x,y,c){dot(x,y,8,glow(x,y,8,[0,c+'90'],[1,c+'00']));dot(x,y,3.25,c);}
function camera(x,y,r){
 dot(x,y,r+1.3,'#050508');dot(x,y,r+.38,'#272933');
 dot(x,y,r,glow(x-r*.32,y-r*.62,r*1.52,[0,'#4261a2'],[.31,'#152341'],[.59,'#080c19'],[.84,'#12203a'],[1,'#08090d']));
 dot(x,y,r*.54,'#040714bb');dot(x-r*.24,y-r*.56,r*.14,'#adcaff77');
}
function notch(amount,service){
 let w=mix(118,236,amount),h=26+amount;
 let x=w/2,y=-.5;
 layer(0,y,1,1,()=>{
   // The two fillets at each shoulder meet the bezel and side wall tangentially.
    g.beginPath();g.moveTo(-x-10,0);g.arcTo(-x,0,-x,10,10);g.lineTo(-x,h-12);g.arcTo(-x,h,-x+12,h,12);
    g.lineTo(x-12,h);g.arcTo(x,h,x,h-12,12);g.lineTo(x,10);g.arcTo(x,0,x+10,0,10);g.closePath();
   shadow(5,1.8,black(.3),()=>fill('#000'));camera(0,h/2,3.35);
   layer(0,h/2,1,smooth(clamp((amount-.43)/.57)),()=>{
    live(-x+14,0,service==='Meet'?green:blue);
    text(service,-x+22,.2,11.5,560);text('2m',x-12,.2,11.5,550,white(.88),'right');
   });
 });
}
// Low-pass optical source for the concave edge. Each sample is tied to the
// wallpaper's coordinates and displaced along the roundrect surface normal.
const field=document.createElement('canvas'), pane=document.createElement('canvas');
field.width=768;field.height=432;
const px=pane.getContext('2d'),src=field.getContext('2d',{willReadFrequently:true});
let rgb,lightRGB;const day=document.getElementById('day');
function lens(w,h,r,W,H,Y,sweep,light=false){
 const data=light?lightRGB:rgb;
 const a=w/2,b=h/2,B=min(12,b*.45),S=2;
 pane.width=round(w*S);pane.height=round(h*S);
 const img=px.createImageData(pane.width,pane.height),arr=img.data;
 for(let j=0,k=0;j<pane.height;j++){
  let y=(j+.5)/pane.height*h-b,vy=abs(y)-b+r;
  for(let i=0;i<pane.width;i++,k+=4){
   let x=(i+.5)/pane.width*w-a,vx=abs(x)-a+r,dx=max(0,vx),dy=max(0,vy),l=sqrt(dx*dx+dy*dy);
   let z=r-l-min(0,max(vx,vy));
   if(z< -2)continue;
   let nx=(x<0?-1:1)*(l?dx/l:+(vx>vy)),ny=(y<0?-1:1)*(l?dy/l:+(vy>=vx));
   let edge=1-smooth(clamp(z/B)),bend=edge*B*2.35;
   let u=(.5+(x*1.08+nx*bend)/W)*767,v=((y+b+Y+ny*bend)/H)*431;
   let idx=4*(max(0,min(431,round(v)))*768+max(0,min(767,round(u))));
   let lum=.25*data[idx]+.57*data[idx+1]+.18*data[idx+2];
   let density=.45+.37*edge;
   let spec=edge*(.42+.26*(nx+ny))*39+48*exp(-abs(z-1.6)*1.12)*(.58-.24*(nx+ny));
   for(let c=0;c<3;c++)arr[k+c]=light?119+data[idx+c]*.53+spec-42*edge:(lum+(data[idx+c]-lum)*1.34)*density+7+c*3+spec;
   arr[k+3]=255;
  }
 }
 px.putImageData(img,0,0);
 box(-a,0,w,h,r);
 shadow(24,12,light?'#041e4466':'#03081f98',()=>fill('#172538'));
 shadow(5,2,light?'#00235447':'#030b2166',()=>fill('#172538'));
 g.save();g.clip();g.drawImage(pane,-a,0,w,h);
 rect(-a,0,w,h,r,grad(0,0,0,h,[0,white(.19)],[.19,white(.033)],[.58,white(0)],[1,light?'#8597af10':'#17133224']));
 g.restore();
 box(-a+.48,.48,w-.96,h-.96,r-.48);
 line(grad(-a,0,b,h/2+a,[0,white(.89)],[.36,white(.19)],[.65,white(.09)],[1,white(.6)]),.96);
 if(sweep>0&&sweep<1){
  const u=mix(-a-125,a+125,sweep);
  line(grad(u-110,0,u+85,39,[0,white(0)],[.48,white(.91)],[1,white(0)]),1.4);
  const a1=sweep*2*PI-PI;
  const X=(a-2)*Math.sign(cos(a1))*pow(abs(cos(a1)),.43),Z=b+(b-1)*Math.sign(sin(a1))*pow(abs(sin(a1)),.43);
  const shine=glow(X,Z,106,[0,white(1)],[.43,white(.84)],[1,white(0)]);
  // One continuous caustic that runs along the actual rounded perimeter.
  const path=2*(w+h-4*r)+2*PI*r;
  g.save();g.setLineDash([58,path-58]);g.lineDashOffset=-path*sweep;
  g.globalAlpha*=sin(PI*sweep);
  shadow(7,0,'#79dcff',()=>line('#e9fcff',1.8));g.restore();
  shadow(5,0,'#e1faff',()=>line(shine,1.55));
  if(!light){
   const strength=pulse(3.82,.81);
   layer(-a+19,2,1,strength,()=>{
    g.scale(1,.052);
    dot(0,0,114,glow(0,0,114,[0,'#e9ffffe8'],[.32,'#83dfff72'],[1,'#56acff00']));
   });
   box(-a+.48,.48,w-.96,h-.96,r-.48);
  }
  g.save();g.clip();g.globalCompositeOperation='screen';
  rect(-a,0,w,h,0,grad(u-80,0,u+65,-56,[0,white(0)],[.44,white(.09)],[.7,white(.02)],[1,white(0)]));g.restore();
 }
}
function icon(name,x,y){
 dot(x,y,15,white(.115));
 layer(x,y,1,1,()=>{
  g.beginPath();
  const shapes={copy:'M-2 2L2 -2M-2.1 -1.5L-4.9 1.3A3 3 0 0 0-.65 5.55L2.1 2.8 M2.1 1.5L4.9 -1.3A3 3 0 0 0 .65 -5.55L-2.1 -2.8',
   clock:'M0 -2.8V.5L2.5 2M-5.8 -4.4L-3.85 -6.1M5.8 -4.4L3.85 -6.1',plus:'M0 -5.5V5.5M-5.5 0H5.5',up:'M-4.4 1.9L0 -2.4L4.4 1.9',x:'M-4 -4L4 4M-4 4L4 -4'};
  if(name==='gear'){
   for(let i=0;i<8;i++){
    let p=i*PI/4;
    for(let [ang,rad] of [[-.40,5],[-.23,5.23],[-.145,6.65],[.145,6.65],[.23,5.23]]){
     g.lineTo(rad*cos(p+ang),rad*sin(p+ang));
    }
   }g.closePath();g.moveTo(2.15,0);g.arc(0,0,2.15,0,2*PI);line('#fff',1.19);
  }else{
   if(name==='clock'){g.arc(0,.7,5.35,0,2*PI);line('#fff',1.35);}
   line('#fff',name==='copy'?1.5:1.55,new Path2D(shapes[name]));
  }
 });
}
function button(x,y,w,h,primary=true){
 const color=primary?grad(0,y-h/2,0,y+h/2,[0,'#138bff'],[1,'#0065db']):white(.12);
 box(x,y-h/2,w,h,h/2);
 if(primary){shadow(10,3,'#0066ef55',()=>fill(color));line(grad(0,y-h/2,0,y,[0,white(.35)],[1,white(0)]),.58);}
 else fill(color);
}
function join(x,y,f){
 const w=104+3*f;
 button(x,y,w,30);
 layer(x+18,y,1,1,()=>{let p=new Path2D('M-3 -4L4 0L-3 4Z');fill('#fff',p);line('#fff',1.08,p);});
 const amt=f<.5?1-f*2:(f-.5)*2;
 layer(x+30,y+(f<.5?-1:1)*3*(1-amt),1,amt,()=>text(f<.5?'Join Meet':'Join Zoom',0,0,12.7,610,'#fff','left',-.1));
}
function hardware(W,H,b,isStudio){
 let x=W/2, R=isStudio?4:b*2.7;
 box(-x-b,-b,W+b*2,H+b,R);
 fill(grad(-x,-b,x,0,[0,'#44444a'],[.11,'#abaeb6'],[.31,'#64646b'],[.61,'#26262c'],[.93,'#73767e'],[1,'#c7c9cb']));
 line(white(.49),.75);
 rect(-x-b+2,-b+2,W+b*2-4,H+b,R-2,'#0e0e10');
 rect(-x-b+3.4,-b+3.1,W+b*2-6.8,H+b,max(1,R-3.1),'#010102');
 rect(-x-b+4,-b+3.5,W+b*2-8,H+b,max(1,R-4),grad(-x,-b,x,-b,[0,white(.031)],[.35,white(0)],[1,white(.012)]));
 if(isStudio)camera(0,-b/2,b*.115);
 box(-x,0,W,H,isStudio?1:R-b);g.clip();
}
// Shots are evaluated from absolute seconds. All UI coordinates are in points.
const pulse=(a,d=.2)=>sin(PI*lin(a,a+d))**2;
function background(light=0){
 rect(0,0,1920,1080,0,glow(1030,510,1110,[0,'#23304a'],[.58,'#101524'],[1,'#040509']));
 layer(0,0,1,light,()=>rect(0,0,1920,1080,0,grad(300,0,1500,1080,[0,'#e7edf5'],[.44,'#ffffff'],[1,'#c6d4e5'])));
}
// Browser windows arrive on offbeats. The banners overlap only empty chrome.
function scatter(top){
 const cards=[
  [602,339,'Architecture Review','meet.google.com','Now',green],
  [1305,521,'1:1 with Maya','zoom.us','4m',blue],
  [485,660,'Design QA Sync','Zoom','19m','#aa64fc'],
  [1390,767,'Release Huddle','Teams','18:00','#796cff'],
  [875,906,'Q4 Board Prep','Calendar','Tomorrow','#ff5e55']
 ];
 cards.forEach(([X,Y,title,source,timing,c],i)=>{
  let start=i*2/9-.054,a=out(start,start+.26),exit=1.008+.032*i;
  const fly=ease(exit,1.445),vanish=ease(exit-.046,1.429);
  const dir=i%2?1:-1;
  let x=mix(X+dir*86*(1-a),960,fly**1.25),y=mix(Y+52*(1-a)-26*(t-start),top+20,fly);
  let size=(.78+.22*a+.053*pulse(start+.04,.21))*(1-vanish**.67);
  layer(x,y,size,ease(start,start+.075)*(1-ease(1.34,1.436)),()=>{
   g.rotate(dir*(.05*(1-a)+.034+.21*fly));
   let browser=i<2;
   let width=browser?755:638,height=browser?246:146;
   box(-width/2,-height/2,width,height,browser?27:36);
   shadow(54,24,'#02091c74',()=>fill(grad(-160,-60,110,66,[0,'#fcfdff'],[1,'#e4e9f4'])));
   line(white(.92),1.5);
   if(browser){
    ['#fc6159','#ffbd43','#32c54b'].forEach((col,k)=>dot(-339+29*k,-86,9,col));
    rect(-190,-108,380,44,12,'#dbe1ec');
    text(source,0,-86,23,520,'#445166','center',-.2);
    rect(-377,-49,754,1,0,'#c7cddd');
    g.translate(0,29);
   }
   layer(browser?-294:-250,0,1,1,()=>{
    rect(-38,-38,76,76,20,grad(0,-38,0,40,[0,c],[1,i===4?'#ec3923':i===0?'#089b66':'#3558da']));
    if(i===4){
     rect(-21,-18,42,38,5,'#fff');rect(-19,-8,38,3,1,c);
     text('22',0,6,20,700,c,'center');
    }else{
     rect(-23,-14,31,28,6,'#fff');fill('#fff',new Path2D('M11 -6 L23 -14 L23 14 L11 6 Z'));
    }
   });
   const left=browser?-230:-186;
   text(title,left,-17,browser?36:32,635,'#0c1120','left',-.8);
   text(browser?(i?'Zoom':'Google Meet'):source,left,24,25,475,'#525e74','left',-.26);
   if(browser){
    rect(190,-32,145,64,32,'#086be0');
    text('Join',262,0,28,620,'#fff','center');
   }else text(timing,289,-15,21,500,'#576070','right',-.3);
  });
 });
}

function hook(){
 const v=1-ease(2.94,3.21);
 if(!v)return;
 layer(0,0,1,v,()=>{
  rect(0,105,1920,975,0,glow(960,534,850,[0,'#0316349e'],[.6,'#09183044'],[1,'#07102100']));
  [['Meetings.',1.425,436,154],['Without the noise.',1.765,592,145]].forEach(([s,start,y,size])=>{
   let q=out(start,start+.38),off=ease(2.94,3.235);
   layer(960,y+86*(1-q)-65*off,.82+.18*q+.13*off,ease(start,start+.145),()=>{
    text(s,0,0,size,655,'white','center',-6.4);
   });
  });
 });
}
const rows=[
 ['14:00','Architecture Review',green,'Live · 4m left','14:00–14:45 · Google Meet · Engineering'],
 ['14:45','1:1 with Maya',blue,'Starts in 4m','14:45–15:15 · Zoom · Engineering'],
 ['15:00','Design QA Sync','#d77aff','Starts in 19m','15:00–15:30 · Zoom · Design'],
 ['18:00','Release Huddle',amber]
];
function agenda(){
 let a=out(5,5.34),b=out(5.889,6.229),n=a+b;
 let change=ease(4.99,5.15)+ease(5.88,6.04);
 let idx=round(change),v=1-2*abs(change-idx),focus=rows[idx];
 layer(-270,17+(idx-change)*12,1,v,()=>{
  live(3.5,8,focus[2]);text(focus[3],14,8,12,520,white(.96));
  text(focus[1],0,34,19,635,'#fff','left',-.52);
  text(focus[4],0,57,12,450,white(.92),'left',-.07);
 });
 let progress=.898-.66*a+.115*b+.024*lin(3.67,8.2);
 rect(-270,94,279,2.5,1.25,white(.24));rect(-270,94,279*progress,2.5,1.25,white(.95));
 rect(25,16,.55,97,0,white(.22));
 rect(39,13+26.5*n,232,25,9,white(.16+.075*(pulse(4.96)+pulse(5.84))));
 rows.forEach(([time,title,color],i)=>{
  let y=25.5+26.5*i;
  dot(50,y,3,color);text(time,61,y,11.6,470,white(.9));text(title,103,y,12.6,535,'#fff','left',-.07);
 });
 rect(-271,124,542,.55,0,white(.22));
 const push=pulse(7.145,.166);
 layer(-218,148,1-.063*push,1,()=>join(-53,0,min(1,change)));
 icon('copy',-144+3*a,148);icon('clock',-106+3*a,148);
 icon('plus',180,148);icon('gear',218,148);icon('up',256,148);
}
function pointer(){
 let a=ease(3.11,3.548),c=ease(4.68,4.963),d=ease(5.54,5.866);
 let f=ease(7.37,7.86);
 const press=pulse(4.936,.124)+pulse(5.826,.124)+pulse(7.145,.166);
 let x=mix(mix(218,-43,a),247,ease(3.66,4.52))+6*sin(PI*d),y=mix(234,18,a)-45*sin(PI*a);
 // Cross the inter-row gap and enter from the clear end of the pill.
 x=mix(x,-172,ease(6.51,7.045))-5*ease(7.145,7.21)-24*f;
 y=mix(y,63,ease(4.54,4.7))+26.5*(c+d)+32*ease(6.38,6.51)+39*ease(7.04,7.147)+58*f;
 let alpha=ease(3.105,3.27)*(1-ease(7.48,7.79))*(1-ease(3.72,3.89)+ease(4.51,4.68));
 layer(x,y,.91-.14*press,alpha,()=>{
  let p=new Path2D('M0 0L0 18.8L4.85 14.3L8.4 22.2L12.1 20.55L8.45 12.85L15.1 12.8Z');
  shadow(2.7,1,'#0009',()=>line('#fff',2.45,p));fill('#050508',p);
 });
}
function expanded(W,H,Y){
 let grow=out(3.667,4.26);
 if(!grow)return;
 const m=grow+.017*pulse(3.88,.43),h=mix(16,176,m),w=mix(112,576,m),r=mix(8,28,m);
 layer(0,34,1,1,()=>{
   lens(w,h,r,W,H,34-Y,lin(3.78,5.17));
   layer(0,4*(1-m),m,ease(3.86,4.11),agenda);
   let q=lin(7.22,7.94);
   if(q>0&&q<1){
    box(-w/2,0,w,h,r);g.clip();
    const rad=30+540*(1-(1-q)**1.5);
    // Re-sample a narrow annulus of the rendered glass with a changing focal length.
    const mtx=g.getTransform(),cx=-177,cy=153;
    g.beginPath();g.arc(cx,cy,rad,0,PI*2);g.arc(cx,cy,rad-19,0,PI*2,true);
    g.save();g.clip();g.translate(cx,cy);g.scale(1+1.25*(1-q)/rad,1+1.25*(1-q)/rad);g.translate(-cx,-cy);
    g.drawImage(film,-mtx.e/mtx.a,-mtx.f/mtx.d,film.width/mtx.a,film.height/mtx.d);g.restore();
    g.beginPath();g.arc(cx,cy,rad,0,2*PI);
    shadow(6,0,'#b4e6ff99',()=>line(white(.56*(1-q)),1.2));
   }
 });
}
function studio(W,H,Y){
 const m=out(9.18,9.66),h=mix(36,108,m);
 layer(0,34,1,1,()=>{
  lens(mix(316,436,m),h,mix(18,26,m),W,H,34-Y,lin(9.27,10.36),true);
  const ink='#0b1c34',muted='#2c425c';
  layer(0,18,1,1-ease(9.14,9.25),()=>{
    live(-141,0,'#006deb');text('1:1 with Maya',-128,0,13,613,ink);
    text('4m',88,0,12,550,muted,'right');
    button(100,0,52,24);text('Join',126,0,12,620,'#fff','center');
  });
  layer(0,0,.76+.24*m,ease(9.26,9.42),()=>{
   const step=max(0,min(4,Math.floor(t-8.69+1e-6))),warm=ease(10.98,12.2);
   const accent='rgb('+round(3+225*warm)+','+round(105+25*warm)+','+round(235-222*warm)+')';
   live(-197,18,step<3?'#0071ec':'#ef900f');text('Starting soon · Zoom',-186,18,11.5,565,muted);
   text('1:1 with Maya',-200,38,17.4,650,ink,'left',-.32);
   text('14:45–15:15 · Engineering',-200,55,11.25,485,muted);
   let bump=step?pulse(8.69+step-.063,.16):0;
   layer(150,33,1+.04*bump,1,()=>{
    [...('00:'+(15-step))].forEach((ch,i)=>text(ch,[-34,-15,0,15,34][i],0,29,640,ink,'center',-.25));
   });
   join(-201,80,1);
   rect(-85,65,94,30,15,'#253c581a');text('Snooze 5m',-38,80,12.2,560,ink,'center');
   dot(186,80,15,'#253c581a');line(ink,1.55,new Path2D('M182 76L190 84M182 84L190 76'));
   rect(-190,100,380,2.5,1.25,'#17335521');
   rect(-190,100,380*(1-.94*lin(9.28,13)),2.5,1.25,accent);
  });
 });
}
function macs(){
 let intro=out(0,1.58),dolly=ease(3.02,4.24),p=lin(4.16,7.98);
 let whip=ease(7.925,8.55),pull=ease(7.85,8.19),push=ease(8.2,8.64),alert=ease(9.18,9.76);
 let tilt=(ease(3.06,4.11)-ease(4.24,5.65))-.38*(ease(5.64,6.57)-ease(6.76,7.87));
 film.style.transform=tilt?'perspective(3100px) scale('+(1+.18*abs(tilt))+') rotateY('+(12*tilt)+'deg) rotateX('+(-5*tilt)+'deg) rotateZ('+(-2.6*tilt)+'deg)':'none';
 const z=mix(1.92+.34*intro+.16*lin(1.4,3.2)+.18*dolly+.29*p-.16*abs(tilt),1.72,pull);
 const top=mix(153-54*intro+104*dolly-17*p+23*abs(tilt)+10*pulse(1.36,.2),234,pull);
 const w=mix(1842+174*intro+380*dolly,1540,pull);
 const we=mix(1680,2340,push),extZ=2+2.32*push-1.11*alert+.26*lin(9.72,13);
 const extTop=227+64*push-48*alert-20*lin(9.55,13);
 let pitch=w/2+we/2+95;
 background(ease(8.08,8.43));
 if(whip<1)layer(960-pitch*whip,top,z,1,()=>{
  let W=w/z,H=max(W*.5625,(1092-top)/z/(.993-.257*dolly+.034*p)),Y=-H*(.007+.257*dolly-.034*p);
  hardware(W,max(H,1200/z),8,false);g.drawImage(sky,-W/2,Y,W,H);
  if((Y+H)*z+top<1080)rect(-W/2,Y+H-.2,W,560,0,'#071526');
  layer(0,0,1,.28*(1-ease(1.11,1.57)),()=>rect(-W/2,0,W,H,0,'#091637'));
  notch(out(1.25,1.59)*(1-ease(3.54,3.79)),'Meet');expanded(W,H,Y);pointer();
 });
 if(whip>0)layer(960+pitch*(1-whip),extTop,extZ,1,()=>{
  let W=we/extZ,H=max(W*.5625,(1092-extTop)/extZ/.925),Y=-H*(.075+.095*alert+.016*lin(9.36,13));
  hardware(W,max(H,1200/extZ),15,true);
  g.drawImage(day,-W/2,Y,W,H);studio(W,H,Y);
 });
 // Short directional shutter across the gap between the two monitors.
 let speed=pulse(8.013,.44);
 if(speed){
  g.save();g.scale(1/dpr,1/dpr);g.globalAlpha=.24*speed;
  for(let i=0;i<5;i++)g.drawImage(film,round((i+1)*11*speed),0);
  g.restore();
 }
 if(t<1.46)scatter(top);
 if(t>=1.416&&t<3.25)hook();
}
// Three-beat inserts. Only the real product has a glass shell.
function headline(s,y,light=false,size=110){
 text(s,960,y,size,655,light?'#10131c':'#fafdff','center',-size*.044);
}
function services(){
 const u=lin(13,14+1/3),home=out(13,13.32),R=628+34*u,B=283+14*u;
 background();
 layer(960,185+33*(1-home),.92+.08*home,1,()=>{
  text('Every major platform. One click.',0,0,99,655,'white','center',-4.1);
 });
 layer(960,618,.98+.02*home,1,()=>{
  g.save();g.scale(R,B);g.beginPath();g.arc(0,0,1,0,PI*2);g.restore();line(white(.24*home),1.5);
  const labels=[
   ['Zoom',205,'#50a5ff'],['Teams',223,'#a59aff'],['Webex',222,'#29c5ff'],
   ['FaceTime',260,'#4fd870'],['Slack',197,'#ffb960'],['Discord',240,'#8390ff'],
   ['Whereby',260,'#68e2df'],['Jitsi Meet',267,'#77c3ff'],['Google Meet',304,'#4ed890']
  ];
  labels.forEach(([name,w,col],i)=>{
   const a=i*PI*2/9-PI/2+(.18*u-.09),begin=13+i*.014;
   const m=out(begin,begin+.44),fan=(1-m)*-.46;
   const x=cos(a+fan)*R*m,y=sin(a+fan)*B*m;
   const k=(1+sin(a)*.06)*m,lit=pulse(begin+.22+i*.056,.39);
   layer(x,y,k,ease(begin+.079,begin+.17),()=>{
    box(-w/2,-43,w,86,43);
    shadow(25,11,'#01061390',()=>fill(grad(-60,-43,60,43,[0,'#45536e'],[.46,'#293348'],[1,'#1c2435'])));
    line(grad(-w/3,-43,w/3,43,[0,white(.66)],[.36,white(.19)],[.77,white(.1)],[1,white(.46)]),1.8);
    line(glow(-w/2+36,-40,122,[0,white(lit)],[1,white(0)]),3);
    shadow(12+15*lit,0,col,()=>dot(-w/2+37,0,7.6+1.5*lit,col));
    text(name,14,0,36,555,'white','center',-.88);
   });
  });
  const z=1+.09*pulse(13,.31)-.065*pulse(14.03,.185);
  layer(0,0,z,1,()=>{
   button(-142,0,284,133);
   const p=new Path2D('M-80 -18L-50 0L-80 18Z');line('#fff',5,p);fill('white',p);
   text('Join',23,-1,64,605,'#fff','center',-2);
  });
 });
}

function key(x,y,w,label,i){
 const start=14.45+i*.22,press=pulse(start-.055,.179),light=ease(start-.066,start+.018)*(1-ease(start+.1,start+.47));
 layer(x,y-33*(1-out(14.333+i*.029,14.61+i*.029)),1,1,()=>{
  box(-w/2-5,-76,w+10,170,32);
  shadow(30,18,'#07142466',()=>fill('#111724'));
  layer(0,press*11,1,1,()=>{
   box(-w/2,-81,w,163,29);
   shadow(23,1,'rgba(63,155,255,'+light+')',()=>fill(grad(0,-82,0,82,[0,'#737982'],[.76,'#2d3239'],[1,'#16191d'])));
   box(-w/2+2,-80,w-4,151,28);
   fill(glow(0,-11,w*.82,[0,'#151921'],[.6,'#282d38'],[1,'#505462']));
   line(grad(0,-80,0,66,[0,white(.43)],[.47,white(.055)],[1,white(.33)]),2);
   layer(0,0,1,light,()=>{rect(-w/2+2,-80,w-4,151,28,'#1569ab73');line('#a1dcff',3)});
   shadow(13*light,0,'#6dcaff',()=>text(label,0,-6,i===3?59:72,490,'#f5f9ff','center',0));
  });
 });
}
function privacy(){
 background(1);
 headline('Instant privacy. Keyboard speed.',211,true,98);
 const q=ease(14.68,14.947),m=abs(1-2*q),open=q<.5;
 const w=mix(696,475,q);
 layer(960,468,1,1,()=>{
  box(-w/2,-80,w,160,80);
  shadow(41,15,'#2c417023',()=>fill('#fff'));
  line('#c4ced9',1.8);
  layer(-w/2+87,-2,1,1,()=>{
   const p=new Path2D('M-17 18V-13A17 17 0 0 1 17 -13V-4');
   layer(0,-16*(1-q),1,1,()=>line('#0f1722',6,p));
   rect(-25,-5,50,37,9,'#0f1722');dot(0,12,4,'#fff');
  });
  layer(41,(open?-1:1)*13*(1-m),1,1,()=>{
   g.scale(1,m);text(open?'Q4 Board Prep':'Meeting',0,0,71,585,'#0e1828','center',-2.8);
  });
 });
 [['↑',-399,188],['↓',-183,188],['⏎',33,188],['⌥⌘J',341,368]].forEach(([s,x,w],i)=>key(960+x-16,781,w,s,i));
}
function languages(){
 const m=out(15+2/3,15.994),q=lin(15+2/3,17);
 background();
 layer(960,345+51*(1-m),.92+.08*m,1,()=>{
  text('23 Languages',0,0,151,660,grad(0,-70,0,78,[0,'white'],[1,'#cfdefb']),'center',-6.3);
 });
 const locales=['English','Українська','日本語','Deutsch','Français','Español'];
 const centers=[-711,-389,-80,186,459,730];
 locales.forEach((s,i)=>{
  let start=15+2/3+.066*i,a=out(start,start+.268),u=pulse(start+.036,.56);
  layer(960+centers[i]+43*(1-a)+14-28*q,560+46*(1-a)-10*u,1+.06*u,ease(start,start+.117),()=>{
   text(s,0,0,52,525,grad(-110,-19,108,32,[0,'#a2bce5'],[.45,white(.93+.07*u)],[1,'#dfecff']),'center',-1.6);
  });
 });
 layer(960,767+28*(1-out(15.91,16.28)),1,ease(15.91,16.14),()=>{
  text('Built for macOS 26 Tahoe',0,0,56,545,'#b3caf3','center',-1.4);
 });
}
function features(){
 if(t<14+1/3)services();
 else if(t<15+2/3)privacy();
 else languages();
}
// Orthographic ray through both faces of a sphere. Cache Snell angles and the
// front reflection vectors, then turn the environment and studio strips.
const ball=document.createElement('canvas'),bc=ball.getContext('2d');
const N=688;ball.width=ball.height=N;
let geometry,orbImage,environment;
function buildSphere(){
 src.filter="none";src.drawImage(sky,0,0,768,432);environment=src.getImageData(0,0,768,432).data;
 geometry=new Float32Array(N*N*6);orbImage=bc.createImageData(N,N);
 for(let j=0,k=0;j<N;j++)for(let i=0;i<N;i++,k+=6){
  const x=(i+.5)*2/N-1,y=(j+.5)*2/N-1,r=sqrt(x*x+y*y);
  if(r>1)continue;
  const z=sqrt(1-r*r),bend=2*(Math.asin(r)-Math.asin(r/1.49));
  geometry[k]=x*sin(bend)/r;geometry[k+1]=y*sin(bend)/r;geometry[k+2]=cos(bend);
  geometry[k+3]=2*x*z;geometry[k+4]=2*y*z;geometry[k+5]=z;
  orbImage.data[4*(j*N+i)+3]=255;
 }
}
const sq=x=>x*x;
function sphere(turn){
 if(!geometry)buildSphere();
 let dst=orbImage.data,ct=cos(turn),st=sin(turn),hue=.13+.33*sin(turn*1.6);
 let cr=cos(hue),sr=sin(hue),rx=cos(.8+turn*.72),ry=sin(.8+turn*.72);
 for(let k=0,d=0;k<geometry.length;k+=6,d+=4){
  const z=geometry[k+5];if(!z)continue;
  let tx=geometry[k],ty=geometry[k+1],tz=geometry[k+2];
  let x=cr*tx-sr*ty,y=sr*tx+cr*ty,ax=geometry[k+3],ay=geometry[k+4];
  let u=.5+.43*(x*ct+tz*st),v=.51+.41*y+.068*(tz-.52);
  let idx=4*(round(clamp(v)*431)*768+round(u*767));
  let fres=.04+.96*pow(1-z,5);
  let belt=y-.02*tz+.028;
  let a=ax*rx+ay*ry,b=-ax*ry+ay*rx;
  let boxLight=exp(-sq((a+.85)*16))*exp(-sq(b*1.58))*smooth(clamp((z-.57)*5));
  let strip=exp(-sq((a-.87)*27))*exp(-sq((b-.14)*3))*smooth(clamp((.69-z)*5));
  let rim=exp(-sq((z-.24)*16))*(.36+.44*abs(a));
  let line=exp(-sq(belt*83))*(.52+.45*x);
  let blue=exp(-sq((x+.735)*3.2)-sq((y-.14)*2.6)),orange=exp(-sq((x-.735)*3.1)-sq((y+.03)*3.2));
  let spec=127*boxLight+201*strip+123*rim+140*line+142*fres;
  let band=exp(-sq((z-.328)*11));
  let fire=band*(.21+.79*sq(ax*ry-ay*rx));
  let edge=exp(-sq((z-.158)*29))*146;
  let atten=(1-.77*fres)*(.52+.47*tz)*(1-.69*band);
  dst[d]=environment[idx]*atten*1.15+spec+155*orange+fire*74+edge;
  dst[d+1]=environment[idx+1]*atten*.97+spec+75*orange+28*blue+fire*104+edge;
  dst[d+2]=environment[idx+2]*atten*1.14+spec+126*blue+fire*161+edge;
 }
 bc.putImageData(orbImage,0,0);
}
function finale(){
 const q=out(17,17.92),s=lin(17,20),alpha=ease(17.36,17.81);
 let r=158+348*(1-q)-10*s,y=323+218*(1-q)-6*s;
 let turn=-.67+q*.53+.52*s;
 sphere(turn);
 rect(0,0,1920,1080,0,glow(960,y,976,[0,'#1c263c'],[.58,'#090d17'],[1,'#020305']));
 layer(960,y,1,1,()=>{
  g.save();g.scale(1,.54);
  for(let k of [-1,1]){
   const X=k*(r*.95+62),R=680+310*(1-q),color=k<0?'#1562ff':'#fe7b38';
   dot(X,0,R,glow(X,0,R,[0,color+'51'],[.34,color+'1c'],[1,color+'00']));
   g.save();g.scale(1,.1);rect(-960,-400,1920,800,0,glow(X,0,414,[0,color+'42'],[1,color+'00']));g.restore();
  }g.restore();
  g.drawImage(ball,-r,-r,r*2,r*2);
  g.beginPath();g.arc(0,0,r-.7,0,2*PI);
  line(grad(-r,-r,r,r,[0,'#fbfcff'],[.32,'#aad4ff'],[.5,'#737faa5a'],[.75,'#ffb283'],[1,'#ffffff']),2.7);
  const a=turn*3.1-2;
  line(glow(cos(a)*r,sin(a)*r,91,[0,'white'],[1,white(0)]),4);
 });
 layer(960,620+66*(1-q),.924+.076*q+.028*s,alpha,()=>{
  text('HorizonLens',0,0,166,655,grad(0,-75,0,81,[0,'#fff'],[.65,'#f8faff'],[1,'#cad7ee']),'center',-7.3);
 });
 layer(960,773+30*(1-out(17.73,18.42)),1,ease(17.72,18.16),()=>{
  text('Your next meeting, on Liquid Glass.',0,0,53,475,'#d7e1f4','center',-1.48);
 });
}
function draw(second){
 t=second;
 if(!rgb||!lightRGB)return;
 g.setTransform(dpr,0,0,dpr,0,0);g.lineCap='round';g.lineJoin='round';
 film.style.transform='none';
 if(t<13)macs();
 else if(t<17)features();
 else finale();
}
function sample(image){
 src.filter='blur(8px)';src.drawImage(image,-6,-4,780,440);
 return src.getImageData(0,0,768,432).data;
}
const clock={get timecode(){return t},set timecode(q){draw(q)}};
function prepare(){
 if(!sky.naturalWidth||!day.naturalWidth)return;
 rgb=sample(sky);lightRGB=sample(day);draw(t);
}
for(const img of [sky,day])if(!img.complete)img.addEventListener('load',prepare,{once:true});
prepare();
const tl=gsap.timeline({paused:true});
tl.to(clock,{timecode:20,duration:20,ease:'none'},0);
window.__timelines=window.__timelines||{};
window.__timelines['root']=tl;
})();
