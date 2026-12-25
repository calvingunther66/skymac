// Draws the SVGs in site/assets and the menu bar glyphs from the same code that draws the page.
//   node design/tools/site-assets.mjs site design
import fs from 'node:fs'; import vm from 'node:vm'; import zlib from 'node:zlib';
const [,, S, D]=process.argv;
const mq=()=>({matches:false,addEventListener(){}});
const P=vm.runInNewContext(fs.readFileSync(S+'/js/pixels.js','utf8')+';Pixels',{matchMedia:mq,Float32Array,Math,Map,Set});
const rects=(cells,ox=0,oy=0,s=1)=>{ // merge runs per colour
  const by={}; for(const [x,y,c] of cells)(by[c]??=[]).push([x,y]);
  return Object.entries(by).map(([c,l])=>{l.sort((a,b)=>a[1]-b[1]||a[0]-b[0]);let d='';for(let i=0;i<l.length;){let n=1;while(l[i+n]&&l[i+n][1]===l[i][1]&&l[i+n][0]===l[i][0]+n)n++;d+='M'+(ox+l[i][0]*s)+' '+(oy+l[i][1]*s)+'h'+n*s+'v'+s+'h-'+n*s+'z';i+=n}return '<path fill="'+c+'" d="'+d+'"/>'}).join('')};
const svg=(w,h,inner,extra='')=>'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 '+w+' '+h+'"'+extra+' shape-rendering="crispEdges">'+inner+'</svg>\n';
const cur=P.cursorCells('acting',0);
fs.writeFileSync(S+'/assets/cursor.svg',svg(15,15,rects(cur)));
// favicon: arrow on violet, 16 x 16
const bg=[];for(let y=0;y<16;y++)for(let x=0;x<16;x++){if((x===0||x===15)&&(y===0||y===15))continue;const v=y/16+(P.at(x,y)-.5)*.5;bg.push([x,y,v<.35?'#7c69f2':v<.75?'#5d50ea':'#4159ea'])}
fs.writeFileSync(S+'/assets/favicon.svg',svg(16,16,rects(bg)+rects(cur.map(([x,y,c])=>[x+1,y+1,c]).filter(([x,y])=>x<16&&y<16))));
// dissolve: 8 x 16 cells, empty at the top and full at the bottom
const dis=[];for(let y=0;y<16;y++)for(let x=0;x<8;x++)if((y+.6)/16.4>P.at(x,y))dis.push([x,y,'#000']);
fs.writeFileSync(S+'/assets/dissolve.svg',svg(8,16,rects(dis),' width="32" height="64"'));
const out=dis.map(([x,y])=>[x,15-y,'#000']);fs.writeFileSync(S+'/assets/dissolve-out.svg',svg(8,16,rects(out),' width="32" height="64"'));fs.writeFileSync(S+'/assets/dissolve-right.svg',svg(16,8,rects(out.map(([x,y,c])=>[y,x,c])),' width="64" height="32"'));
// menu bar glyph 16 x 16: 1 colour. Outline and filled.
const body=new Set(P.body.map(([x,y])=>x+','+y));
const solid=P.body.map(([x,y])=>[x+2,y+2,'#000']);
fs.writeFileSync(D+'/icon/menubar-working.svg',svg(16,16,rects(solid),' width="16" height="16"'));
const big=[];for(let y=0;y<16;y++)for(let x=0;x<16;x++){const inB=body.has((x-2)+','+(y-2));let near=false;for(const [a,b] of [[1,0],[-1,0],[0,1],[0,-1],[1,1],[-1,-1],[1,-1],[-1,1]])near||=body.has((x-2+a)+','+(y-2+b));if(!inB&&near)big.push([x,y,'#000'])}
fs.writeFileSync(D+'/icon/menubar-idle.svg',svg(16,16,rects(big),' width="16" height="16"'));
fs.writeFileSync(S+'/assets/glyph.svg',svg(16,16,rects(big),' width="16" height="16"'));
// a cloud tile, 128 x 64 cells, that repeats
const N=(x,y,px,py,s)=>{const t=(i,j)=>{const n=Math.sin(((i%px+px)%px)*127.1+((j%py+py)%py)*311.7+s)*43758.5453;return n-Math.floor(n)};const x0=Math.floor(x),y0=Math.floor(y);let u=x-x0,v=y-y0;u=u*u*(3-2*u);v=v*v*(3-2*v);return (t(x0,y0)*(1-u)+t(x0+1,y0)*u)*(1-v)+(t(x0,y0+1)*(1-u)+t(x0+1,y0+1)*u)*v};
const tile=[];for(let y=0;y<64;y++)for(let x=0;x<128;x++){const n=.65*N(x/32,y/12.8,4,5,1)+.25*N(x/12.8,y/6.4,10,10,4)+.1*N(x/4,y/4,32,16,8);const v=(n-.42)*3.1;const l=Math.floor(v*2+P.at(x,y));if(l>=2)tile.push([x,y,'#a093f7']);else if(l>=1)tile.push([x,y,'#7c69f2'])}
fs.writeFileSync(S+'/assets/cloud.svg',svg(128,64,rects(tile),' width="512" height="256"'));
console.log(fs.readdirSync(S+'/assets').map(f=>f+' '+fs.statSync(S+'/assets/'+f).size+' gz '+zlib.gzipSync(fs.readFileSync(S+'/assets/'+f)).length).join('\n'));
