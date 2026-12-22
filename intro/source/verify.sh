#!/bin/sh
# Run in intro/ after rendering the movie and poster.
set -eu
mkdir -p frames .work
film=horizon-lens-intro.mp4
ff=/opt/homebrew/bin/ffmpeg
probe=/opt/homebrew/bin/ffprobe
"$probe" -v error -show_entries stream=codec_name,profile,duration,width,height,r_frame_rate,nb_frames,color_space,sample_rate,channels,channel_layout,bit_rate,start_time:format=size,duration -of json "$film" > .work/streams.json
"$probe" -v error -show_entries stream=codec_name,width,height -of json poster.png > .work/still.json
cat .work/streams.json .work/still.json
node --input-type=module <<'JS'
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const [video,audio] = JSON.parse(readFileSync('.work/streams.json')).streams;
const [poster] = JSON.parse(readFileSync('.work/still.json')).streams;
assert.deepEqual([video.width,video.height,video.r_frame_rate,+video.nb_frames,+video.duration],[1920,1080,'60/1',1200,20]);
assert.deepEqual([audio.codec_name,audio.channels,audio.channel_layout],['aac',2,'stereo']);
assert(Math.abs(+audio.duration-20)<1/60);
assert(Math.abs(+video.start_time-Number(audio.start_time))<1/60);
assert.deepEqual([poster.codec_name,poster.width,poster.height],['png',3840,2160]);
JS
"$ff" -hide_banner -nostats -i "$film" -af ebur128=peak=true -vn -f null - 2> .work/loudness.log
tail -14 .work/loudness.log
for stamp in 00.98 01.27 02.45 04.20 05.33 06.20 07.23 08.23 08.90 09.60 12.82 13.86 15.17 16.56 17.12 19.25; do
  "$ff" -v error -y -ss "$stamp" -i "$film" -frames:v 1 "frames/${stamp}.png"
done
"$ff" -v error -y -pattern_type glob -i 'frames/*.png' -vf 'scale=570:-2,tile=4x4:padding=4' -frames:v 1 .work/keyframes.png
# Full decode with contact strips for the suction, hover, ripple and whip-pan.
"$ff" -xerror -v error -y -i "$film" -vf "select='between(n,60,90)*not(mod(n,5))+between(n,200,248)*not(mod(n,6))+between(n,383,449)*not(mod(n,6))+between(n,477,513)*not(mod(n,4))+between(n,548,574)*not(mod(n,5))',scale=352:-2,tile=6x7:padding=3" -fps_mode passthrough -frames:v 1 .work/cuts.png
"$ff" -xerror -v error -y -i "$film" -vf "select='eq(n,591)+eq(n,663)+eq(n,714)+between(n,780,800)*not(mod(n,5))+between(n,861,910)*not(mod(n,6))+between(n,942,978)*not(mod(n,9))+between(n,1020,1080)*not(mod(n,10))+eq(n,1199)',scale=408:-2,tile=5x6:padding=3" -fps_mode passthrough -frames:v 1 .work/features.png
# Check the actual decoded signal against the score at three sync points.
node --input-type=module <<'JS'
import {execFileSync} from 'node:child_process';
function samples(path) {
  const b=execFileSync('/opt/homebrew/bin/ffmpeg',['-v','error','-i',path,'-map','0:a:0','-ac','1','-ar','48000','-f','f32le','-'],{maxBuffer:5000000});
  return new Float32Array(b.buffer,b.byteOffset,b.byteLength/4);
}
const master=samples('assets/pacific.wav'), mix=samples('horizon-lens-intro.mp4');
for(const time of [1.44,7.22,17]){
  let best=-1,lag;
  const start=Math.round(time*48000);
  for(let offset=-800;offset<=800;offset++){
    let ab=0,aa=0,bb=0;
    for(let i=start;i<start+9600;i+=4){
      const a=master[i], b=mix[i+offset];
      ab+=a*b;aa+=a*a;bb+=b*b;
    }
    const similarity=ab/Math.sqrt(aa*bb);
    if(similarity>best){best=similarity;lag=offset;}
  }
  console.log(time+'s, audio offset '+lag+' samples, correlation '+best.toFixed(4));
  if(Math.abs(lag)>48 || best<.95)throw new Error('Review audio alignment');
}
JS
