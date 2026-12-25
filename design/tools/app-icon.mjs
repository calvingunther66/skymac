// Draws design/icon/AppIcon.icon and app-icon.svg on one grid of 48 px cells.
//   node design/tools/app-icon.mjs site design
import fs from 'node:fs'; import vm from 'node:vm';
const [,, S, D]=process.argv; const mq=()=>({matches:false,addEventListener(){}});
const P=vm.runInNewContext(fs.readFileSync(S+'/js/pixels.js','utf8')+';Pixels',{matchMedia:mq,Float32Array,Math,Map,Set});
const C=48, O=-16; // 22 cells of 48 cover the 1024 canvas, 16 over on each side
const paths=(cells)=>{const by={};for(const [x,y,c] of cells)(by[c]??=[]).push([x,y]);return Object.entries(by).map(([c,l])=>{l.sort((a,b)=>a[1]-b[1]||a[0]-b[0]);let d='';for(let i=0;i<l.length;){let n=1;while(l[i+n]&&l[i+n][1]===l[i][1]&&l[i+n][0]===l[i][0]+n)n++;const x0=Math.max(0,O+l[i][0]*C),x1=Math.min(1024,O+(l[i][0]+n)*C),y0=Math.max(0,O+l[i][1]*C),y1=Math.min(1024,O+(l[i][1]+1)*C);d+='M'+x0+' '+y0+'H'+x1+'V'+y1+'H'+x0+'z';i+=n}return '  <path fill="'+c+'" d="'+d+'"/>'}).join('\n')};
const svg=(inner)=>'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'+inner+'\n</svg>\n';
const cur=P.cursorCells('acting',0).map(([x,y,c])=>[x+4,y+4,c]);
const rim=cur.filter(c=>c[2]==='#ffffff'), arrow=cur.filter(c=>c[2]!=='#ffffff');
// clouds: two paler tones over the violet to blue fill, thickest at the lower left
const sky=[];for(let y=0;y<22;y++)for(let x=0;x<22;x++){
  const bump=(cx,cy,r)=>Math.max(0,1-Math.hypot((x-cx)/1.5,y-cy)/r);
  const v=1.5*Math.max(bump(3,20,6),bump(10,22,6.5),bump(18,21.5,5),bump(18,4,2.6)*.8,bump(22,5,3)*.8);
  const l=Math.floor(v*2+P.at(x,y)); if(l>=2)sky.push([x,y,'#C9C2FF']);else if(l>=1)sky.push([x,y,'#A093F7'])}
const out=D+'/icon/AppIcon.icon';fs.mkdirSync(out+'/Assets',{recursive:true});
// the white goes under the arrow too, so the two layers cannot show a gap
fs.writeFileSync(out+'/Assets/rim.svg',svg(paths([...rim,...arrow.map(([x,y])=>[x,y,'#ffffff'])])));
fs.writeFileSync(out+'/Assets/arrow.svg',svg(paths(arrow)));
fs.writeFileSync(out+'/Assets/sky.svg',svg(paths(sky)));
const layer=(n,fill)=>({...(fill?{'fill-specializations':[{appearance:'dark',value:fill}]}:{}),'glass':false,'image-name':n+'.svg','name':n});
fs.writeFileSync(out+'/icon.json',JSON.stringify({'fill-specializations':[{value:{'linear-gradient':['srgb:0.48627,0.41176,0.94902,1.00000','srgb:0.25490,0.34902,0.91765,1.00000']}},{appearance:'dark',value:{'linear-gradient':['srgb:0.06275,0.05098,0.14902,1.00000','srgb:0.21176,0.15686,0.54902,1.00000']}}],groups:[
 {layers:[layer('arrow'),layer('rim',{solid:'srgb:1.00000,1.00000,1.00000,1.00000'})],shadow:{kind:'neutral',opacity:.5},translucency:{enabled:false,value:.5}},
 {layers:[layer('sky')],shadow:{kind:'none',opacity:.5},translucency:{enabled:false,value:.5}}],'supported-platforms':{squares:['macOS']}},null,2)+'\n');
// one flat drawing, for places that take a plain SVG
fs.writeFileSync(D+'/icon/app-icon.svg','<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">\n<defs><linearGradient id="g" x2="0" y2="1"><stop stop-color="#7c69f2"/><stop offset="1" stop-color="#4159ea"/></linearGradient><clipPath id="c"><rect width="1024" height="1024" rx="230"/></clipPath></defs>\n<g clip-path="url(#c)"><rect width="1024" height="1024" fill="url(#g)"/>\n'+paths(sky)+'\n'+paths([...rim,...arrow])+'\n</g></svg>\n');
