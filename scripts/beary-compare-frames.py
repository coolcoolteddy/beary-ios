"""Offline preview vs. native visual review. No network. Use approved, synthetic PNGs only.
python3 scripts/beary-compare-frames.py evidence/ reference/ checklist.json output.html
A checklist pins commit, appearance/language/fixture/signoff of each frame; matching
filenames alone are not proof. Never read simulator containers or unlisted images.
"""
import base64
import hashlib
import html
import json
from pathlib import Path
import re
import sys
import struct

def read_png(root, filename, sha):
    if not re.fullmatch(r"[a-zA-Z0-9_-]+\.png", filename):
        raise ValueError("Only flat, named PNG frames")
    file = root / filename
    if file.is_symlink():
        raise ValueError("No symlinks")
    if not file.is_file():
        return None
    b = file.read_bytes()
    if b[:8] != b"\x89PNG\r\n\x1a\n" or b[12:16] != b"IHDR" or len(b) > 16_000_000:
        raise ValueError("Invalid frame")
    if sha and hashlib.sha256(b).hexdigest() != sha:
        raise ValueError("Frame does not match the pinned file")
    return struct.unpack(">II", b[16:24]), "data:image/png;base64," + base64.b64encode(b).decode()

def build(native, approved, checklist, out):
    commit = (native / "commit.txt").read_text().strip()
    if not re.fullmatch("[0-9a-f]{40}", commit) or commit != checklist["commit"]:
        raise ValueError("Wrong commit")
    if checklist.get("synthetic_only") is not True:
        raise ValueError("Require synthetic frames")
    rows = []
    hashes = set()
    for job in checklist["changes"]:
        title = html.escape(job["name"])
        if not job.get("reference_sha256"):
            raise ValueError("Pin the approved reference")
        ref = read_png(approved, job["reference"], job["reference_sha256"])
        shot = read_png(native, job["native"], job.get("native_sha256"))
        if not (ref and shot):
            which = "缺定稿" if not ref else "未取得原生图"
            rows.append(f"<article><h2>{title}</h2><p>{which}，未验</p></article>")
            continue
        key = (job["reference"], job["native"], title)
        if key in hashes:
            raise ValueError("Duplicated check")
        hashes.add(key)
        exact = ref[0] == shot[0] and job.get("same_state") is True
        status = "待人工核对" if exact else "尺寸或状态不同，仅供查看"
        if exact and ref[1] == shot[1]:
            status = "图像文件相同，需核实来源"
        def figure(label, data):
            return f'<figure><figcaption>{label}</figcaption><img src="{data[1]}" alt="{label}"></figure>'
        rows.append(f'<article data-match="{int(exact)}"><h2>{title}</h2><p>{status}</p><section>' +
                    figure("定稿",ref) + figure("原生",shot) + '</section></article>')
    if not rows:
        raise ValueError("Empty checklist")
    out.write_text("""<!doctype html><html lang="zh"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
<title>Beary · 原生对稿</title><style>
body{background:#fcfbf8;color:#25231f;max-width:840px;margin:auto;font:16px system-ui;padding:18px}h1{font-size:23px}h2{font-size:18px;margin-bottom:4px}p,figcaption{color:#645e54;font-size:14px}
section{display:flex;gap:12px}figure{position:relative;margin:0;flex:1;min-width:0}img{display:block;width:100%;cursor:zoom-in}
canvas{position:absolute;inset:auto 0 0;width:100%;pointer-events:none}article{border-top:1px solid #dedbd6;padding:10px 0 24px}
.focus img{position:fixed;inset:0;width:100vw;height:100vh;object-fit:contain;background:#242321;z-index:3;cursor:zoom-out}
.hidden{display:none}button{background:#242321;color:white;border:0;border-radius:18px;padding:9px 16px}
</style><h1>Beary · 原生对稿</h1><p>版本 """ + commit[:8] + """ · 点图看原图。橙框只标出像素变化，不代表设计错误。缺图项不会隐藏。</p>
<button id="all">显示全部</button>""" + "".join(rows) + """
<script>
let all=false;document.getElementById('all').onclick=function(){all=!all;this.textContent=all?'只看有变化的':'显示全部';document.querySelectorAll('.same').forEach(x=>x.classList.toggle('hidden',!all))};
document.querySelectorAll('img').forEach(x=>x.onclick=()=>x.parentNode.classList.toggle('focus'));
async function compare(row){
 const [a,b]=row.querySelectorAll('img'); await Promise.all([a.decode(),b.decode()]);
 const w=a.naturalWidth,h=a.naturalHeight;if(w*h>12000000||w!==b.naturalWidth||h!==b.naturalHeight)return;
 const c=document.createElement('canvas');c.width=w;c.height=h;let ctx=c.getContext('2d',{willReadFrequently:true});
 function pixels(x){ctx.clearRect(0,0,w,h);ctx.drawImage(x,0,0);return ctx.getImageData(0,0,w,h).data}
 const A=pixels(a),B=pixels(b);ctx.clearRect(0,0,w,h);let delta=0;
 const q=Math.max(12,Math.round(w/18));ctx.strokeStyle='#ed7900';ctx.lineWidth=Math.max(2,w/500);
 for(let y=0;y<h;y+=q)for(let x=0;x<w;x+=q){let n=0;
 for(let i=y;i<Math.min(h,y+q);i++)for(let j=x;j<Math.min(w,x+q);j++){let k=(i*w+j)*4;
 let d=Math.max(...[0,1,2,3].map(t=>Math.abs(A[k+t]-B[k+t])));if(d>0)delta++;if(d>38)n++}
 if(n>q*q*.07)ctx.strokeRect(x+1,y+1,q-2,q-2)}
 b.parentNode.appendChild(c);
 if(delta===0&&a.src!==b.src){row.classList.add('same');if(!all)row.classList.add('hidden')}
}
(async()=>{for(const r of document.querySelectorAll('article[data-match="1"]'))try{await compare(r)}catch{r.querySelector('p').textContent='图片读取失败，未验'}})();
</script></html>""", encoding="utf8")

if __name__ == "__main__":
    native, approved, checklist, out = map(Path, sys.argv[1:])
    build(native, approved, json.loads(checklist.read_text()), out)
