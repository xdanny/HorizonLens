// On Cue • 135 BPM, 48 kHz. Render interleaved stereo floats to stdout.
// The first two seconds use short notification tones and a reverse suction hit.
const sr=48000,frames=sr*20,stereo=[new Float32Array(frames),new Float32Array(frames)];
const {PI,sin,cos,pow,exp,round,sqrt,max,min}=Math,tau=2*PI;
let seed=37;
function noise(){seed=(Math.imul(seed,1664525)+1013904223)>>>0;return seed/2147483648-1;}
function sound(at,duration,pan,amplitude,synth){
 const start=round(at*sr),n=min(frames-start,round(duration*sr));
 for(let j=0;j<n;j++){
   let x=synth(j/sr,j/n)*amplitude;
   stereo[0][start+j]+=x*sqrt(1-pan);stereo[1][start+j]+=x*sqrt(1+pan);
 }
}
function note(at,n,amplitude,pan=0,vel=1){
 const f=440*pow(2,(n-69)/12),d=1.28+f*.0011;
 sound(at,5.6,pan,amplitude,(t,u)=>{
  let w=tau*f*t,decay=exp(-d*t),attack=1-exp(-t*135*vel);
  return attack*(1-u)*decay*(.75*sin(w+.36*exp(-19*t)*sin(w*2.004))+.23*sin(w*1.0018)+.22*sin(2.001*w)*exp(-4*t)+.095*vel*sin(3.008*w)*exp(-5*t)+.042*sin(5.03*w)*exp(-13*t)+.04*noise()*exp(-147*t));
 });
}
function chord(at,dur,notes,volume){
 notes.forEach((n,i)=>{
  let f=440*pow(2,(n-69)/12),p=(i%2?.46:-.46);
  sound(at+.032*i,dur,p,volume*(i?.4:1),(t,u)=>{
   const w=tau*f*t+.023*sin(t*6.92);
   return pow(sin(PI*u),1.6)*(.58*sin(w)+.26*sin(w*.997)+.23*sin(w*1.002)+.085*sin(w*2.001));
  });
 });
}
function air(at,d,amp,p){
 let slow=0,fast=0;
 sound(at,d,p,amp,(t,u)=>{
  let v=noise();slow+=.022*(v-slow);fast+=.061*(v-fast);
  return (fast-slow)*pow(sin(u*PI),3)*(.5+u*.58);
 });
}
const beat=4/9, hz=n=>440*2**((n-69)/12);
function ping(at,n,gain,pan){
 const f=hz(n);
 sound(at,.82,pan,gain,(t,u)=>{
  const w=tau*f*t,env=(1-exp(-t*1420))*exp(-7*t)*(1-u);
  return env*(sin(w)+.26*sin(w*2.013)*exp(-6*t)+.18*sin(w*3.92)*exp(-13*t)+.21*sin(w*1.005));
 });
}
function pluck(at,n,gain,pan,d){
 const f=hz(n);
 sound(at,d,pan,gain,(t,u)=>{
  const w=tau*f*t;
  return (1-exp(-t*610))*exp(-3.9*u)*(1-u)*(
   sin(w+.52*exp(-19*t)*sin(2*w))+.28*sin(w*1.006)+.24*sin(w*2.003)+.11*sin(3*w)+.054*sin(5*w));
 });
}
function bass(at,n,gain,d){
 const f=hz(n);
 sound(at,d,0,gain,(t,u)=>{
  let w=tau*f*t+.22*(1-exp(-58*t));
  return (1-exp(-68*t))*min(1,(1-u)*10)*exp(-1.28*u)*Math.tanh(1.33*sin(w)+.32*sin(2*w)+.14*sin(3*w));
 });
}
function kick(at,gain){
 sound(at,.36,0,gain,(t,u)=>{
  const w=tau*(49*t+2.86*(1-exp(-44*t)));
  return (1-exp(-1720*t))*exp(-10*t)*(1-u)*(.93*sin(w)+.19*sin(w*2)+noise()*.36*exp(-440*t));
 });
}
function brush(at,gain,pan,d=.082){
 let old=0;
 sound(at,d,pan,gain,(t,u)=>{
  let cur=noise(),b=cur-old;old=cur;
  return b*exp(-4*u)*(1-u);
 });
}
function snare(at,gain){
 let low=0;
 sound(at,.27,.04,gain,(t,u)=>{
  let n=noise();low+=.47*(n-low);
  const w=tau*(187*t+.69*(1-exp(-87*t)));
  return (1-u)*(sin(w)*exp(-33*t)+.83*(n-low)*exp(-15*t)*(.77+.21*cos(t*556)));
 });
 brush(at+.012,.044,-.34,.12);brush(at+.021,.047,.39,.128);
}
function tick(at,f,pan,gain){
 sound(at,.076,pan,gain,(t,u)=>{
  let w=tau*f*t;
  return (1-u)*((sin(w)+.65*sin(w*2.36)+.33*sin(w*3.64))*exp(-121*t)+noise()*.64*exp(-310*t));
 });
}
function whoosh(at,d,gain,pan){
 air(at,d,gain,pan);air(at+d*.14,d*.93,gain*.91,-pan);
}
// A rising five-note interruption, with the playback field following each window.
[74,78,81,85,88].forEach((n,i)=>{
 const pan=[-.53,.51,-.61,.62,0][i],at=i*beat/2;
 ping(at,n,.092,pan);pluck(at,n-24,.138,pan*.57,.28);tick(at,380+i*76,pan,.1);
});
whoosh(.76,.71,.67,.67);
sound(.84,.584,0,.128,(t,u)=>sin(tau*(82*t+240*t*t))*u**3*min(1,(1-u)*17));
for(const [at,dur,notes,gain] of [
 [1.435,2.4,[38,50,57,64,66],.117],[3.57,2.2,[35,47,54,62,69],.141],
 [5.26,2.2,[31,43,50,59,66],.12],[7.06,2.1,[33,45,57,62,64],.126],
 [8.78,2.1,[38,50,57,64,66],.124],[10.61,2.1,[35,47,54,62,69],.118],
 [12.42,1.96,[31,43,50,59,66],.132],[14.08,1.91,[33,45,57,62,64],.127],
 [15.48,1.83,[33,45,52,61,64],.134],[16.91,3.54,[38,45,54,61,66],.152]
])chord(at,dur,notes,gain);
// Offbeat plucked bass, dry pulse, answering upper voices. Each feature gets three beats.
const motifs=[
 [35,59,66,69,74],[31,55,62,66,71],[33,57,64,69,74],[38,62,69,76,78],
 [35,59,66,69,74],[31,55,62,66,71],[33,57,64,69,74],[33,57,64,69,76]
];
for(let i=0;i<30;i++){
 const at=17+(i-30)*beat,bar=Math.floor(i/4),[root,...notes]=motifs[bar];
 const accent=i===0||i===10||i===12||i>=21&&i%3===0;
 if(i!==9&&i!==20&&i!==29)kick(at,accent?.49:.348);
 if(i%2&&i!==9&&i!==29)snare(at,.158);
 if(i!==29){
  bass(at+.066,root,.178,beat*.69);
  if(i%4===2||i%4===3)bass(at+beat*.755,root+12,.109,beat*.24);
 }
 for(let k=0;k<4;k++){
  const time=at+beat*k/4;
  if(i<29)brush(time,[.021,.014,.055,.022][k],k%2?-.32:.33,k===2?.148:.052);
  if(k===1||k===3||i%3===0&&k===2){
   const tone=notes[([1,0,2,1,3,1,2,3][(2*i+Number(k===3))%8]+Number(k===2))%4];
   pluck(time,tone,k===1?.066:.052,k===1?-.34:.41,.324);
  }
 }
}
kick(1.442,.51);tick(1.428,330,0,.24);bass(1.46,38,.246,.78);
note(1.445,66,.126,-.17);note(1.78,69,.139,.24);
for(let i=0;i<4;i++){pluck(2.11+i*beat/2,[57,62,66,69][i],.091,i%2?.28:-.24,.39);}
for(const v of [[2.88,.59,.312,-.61],[3.29,.65,.53,-.42],[4.62,.35,.152,.52],[5.61,.35,.138,.42],[6.36,.74,.18,.77],[7.04,.52,.245,-.47],[7.77,.763,.84,.83],[8.93,.48,.344,-.44],[12.52,.68,.362,-.6],[14.11,.36,.33,.6],[15.42,.43,.313,-.6],[16.45,.82,.59,.48]])whoosh(...v);
bass(3.667,35,.208,1.27);
for(const [time,n,p,g] of [[3.663,78,-.31,.126],[3.775,81,0,.093],[3.89,86,.4,.074],[5,78,.32,.076],[5.889,79,.39,.08],[7.222,81,-.55,.137],[7.32,88,-.28,.074],[8.55,81,.25,.085],[9.2,86,-.41,.108],[13,79,-.38,.118],[13.108,83,.06,.085],[13.222,86,.34,.077],[15.667,81,-.39,.102],[15.89,85,0,.092],[16.111,88,.43,.08]])ping(time,n,g,p);
for(const [time,p] of [[3.56,-.1],[4.69,.55],[4.998,.58],[5.886,.52],[7.215,-.58],[9.19,0],[14.119,0],[14.48,-.41],[14.7,-.14],[14.92,.1],[15.14,.42]]){
 tick(time,421,p,.188);tick(time+.051,664,p,.087);
}
for(let i=0;i<4;i++)tick(9.69+i,1032,.45,.116);
// Return to D major and let the last glass partials resolve into the room.
kick(17,.443);bass(17,38,.225,1.74);
[50,57,66,69,76,81].forEach((n,i)=>note(17+[0,.045,.086,.19,.376,.621][i],n,.161-i*.014,(i%2?.31:-.31)));
ping(17.54,86,.061,.16);ping(17.86,90,.049,-.14);
// Four staggered diffuse combs per side, followed by short allpass stages.
for(let ch=0;ch<2;ch++){
 let wet=new Float32Array(frames);
 for(let d of [1759,1961,2179,2411,2683,2963]){
  let size=d+ch*57,buf=new Float32Array(size),q=0;
  for(let i=0;i<frames;i++){
   let j=i%size;q+=.65*(buf[j]-q);
   buf[j]=stereo[ch][i]+q*.69;wet[i]+=q*.054;
  }
 }
 for(let len of [821,523,337,109]){
  let buf=new Float32Array(len);
  for(let i=0;i<frames;i++){let j=i%len,delayed=buf[j];buf[j]=wet[i]+.66*delayed;wet[i]=delayed-.66*buf[j];}
 }
 for(let i=0;i<frames;i++)stereo[ch][i]+=wet[i];
}
const mix=new Float32Array(frames*2);
for(let i=0;i<frames;i++)for(let k=0;k<2;k++)mix[2*i+k]=.86*Math.tanh(1.78*stereo[k][i])*Math.min(1,(frames-i)/sr/.65);
process.stdout.write(Buffer.from(mix.buffer));
