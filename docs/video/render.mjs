// node render.mjs out.mp4 [audio.wav]      draws scene.html frame by frame in headless Chrome and encodes with ffmpeg
// node render.mjs --stills dir 2 6 13 ...  saves single frames
import {spawn} from 'node:child_process';import {mkdtempSync,rmSync,writeFileSync} from 'node:fs';import {tmpdir} from 'node:os';import {join} from 'node:path';import {fileURLToPath} from 'node:url'
const CHROME=process.env.CHROME||'/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',FPS=30,SECONDS=46,a=process.argv.slice(2)
const dir=mkdtempSync(join(tmpdir(),'echopoint-')),chrome=spawn(CHROME,['--headless=new','--remote-debugging-port=0',`--user-data-dir=${dir}`,'--no-first-run',new URL('scene.html',import.meta.url).href],{stdio:['ignore','ignore','pipe']})
const port=await new Promise(r=>{let s='';chrome.stderr.on('data',d=>{s+=d;const m=s.match(/127\.0\.0\.1:(\d+)/);if(m)r(m[1])})})
let page;while(!page){page=(await(await fetch(`http://127.0.0.1:${port}/json`)).json()).find(p=>p.type==='page'&&p.url.includes('scene.html'))}
const ws=new WebSocket(page.webSocketDebuggerUrl);await new Promise(r=>ws.onopen=r);let id=0;const wait=new Map();ws.onmessage=e=>{const m=JSON.parse(e.data);wait.get(m.id)?.(m);wait.delete(m.id)}
const frame=t=>new Promise((ok,no)=>{wait.set(++id,m=>m.result?.result?.value?ok(Buffer.from(m.result.result.value.split(',')[1],'base64')):no(new Error(JSON.stringify(m))));ws.send(JSON.stringify({id,method:'Runtime.evaluate',params:{expression:`frame(${t})`}}))})
await new Promise(r=>setTimeout(r,800))
try{
 if(a[0]==='--stills'){for(const t of a.slice(2))writeFileSync(join(a[1],`still-${String(t).padStart(5,'0')}.jpg`),await frame(+t))}
 else{const ff=spawn('ffmpeg',['-y','-loglevel','error','-f','image2pipe','-framerate',FPS,'-c:v','mjpeg','-i','-',...(a[1]?['-i',a[1],'-c:a','aac','-b:a','160k','-shortest']:[]),'-c:v','libx264','-preset','slow','-crf','20','-pix_fmt','yuv420p','-movflags','+faststart',a[0]],{stdio:['pipe','inherit','inherit']})
  for(let i=0;i<FPS*SECONDS;i++)if(!ff.stdin.write(await frame(i/FPS)))await new Promise(r=>ff.stdin.once('drain',r))
  ff.stdin.end();const code=await new Promise(r=>ff.on('close',r));if(code)throw new Error('ffmpeg '+code)}
}finally{ws.close();chrome.kill();await new Promise(r=>chrome.on('close',r));rmSync(dir,{recursive:true,force:true,maxRetries:5,retryDelay:200})}
