"""Embed the three synthetic Korean previews in a self-contained local timing exercise."""
from base64 import b64encode
from pathlib import Path
import sys

screens = Path(sys.argv[1])
images = []
for name in ('choice', 'risk', 'unknown'):
    content = (screens / f'focus-{name}-ko.png').read_bytes()
    if not content.startswith(b'\x89PNG\r\n\x1a\n'):
        raise ValueError('Expected preview PNG')
    images.append('data:image/png;base64,' + b64encode(content).decode('ascii'))
html = r'''<!doctype html>
<html lang="ko"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<title>Dash Island 첫 화면 테스트</title>
<style>
*{box-sizing:border-box}body{background:#0d0e11;color:#f2f4f8;font:15px -apple-system,BlinkMacSystemFont,sans-serif;margin:0}
main{max-width:900px;padding:20px 22px;margin:auto}header,footer{display:flex;align-items:center;justify-content:space-between;gap:12px}
header{color:#a8b3c3;font-size:13px}header strong{color:#71e1cb;letter-spacing:.04em}
h1{font-size:clamp(20px,3vh,26px);letter-spacing:-.04em;margin:16px 0 8px}p{line-height:1.6;color:#b9c3cf;margin:6px 0 12px}
#frame{width:min(100%,calc((100vh - 240px)*1.574));min-width:min(100%,540px);margin:16px auto;aspect-ratio:850/540;display:grid;place-items:center;background:#181b21;border-radius:17px;overflow:hidden;border:1px solid #30343b}
#frame img{width:100%;display:block}#frame img[hidden],section[hidden],button[hidden],div[hidden]{display:none}
button{color:inherit;background:#1d222a;border:1px solid #373d46;border-radius:12px;font:inherit;font-weight:550;padding:14px 16px;cursor:pointer}
button:hover:not(:disabled),button:focus-visible{border-color:#63dfcb;background:#26363b}
#begin,#again{color:#082c27;background:#74e3cc;min-width:150px}
button:disabled{opacity:.65;cursor:default}#answers{display:grid;grid-template-columns:1fr 1fr 1fr 1fr;gap:8px}
#answers button{font-size:14px;padding:14px 4px}small{font-size:12px;color:#8f9aaa}footer{margin-top:12px}
table{border-collapse:collapse;margin:16px 0 28px;width:100%}td,th{text-align:left;border-bottom:1px solid #30343b;padding:14px 6px}
th{color:#adbac7;font-weight:500}td:last-child{font-variant-numeric:tabular-nums}
@media(max-width:650px){#answers{grid-template-columns:1fr 1fr}}
</style>
<main>
<header><strong>Dash Island</strong><span id="count">첫 화면 테스트</span></header>
<section id="task">
<h1>회사에서 Claude로 90분 동안 작업하려고 합니다.</h1>
<p>Studio의 한도를 다 썼습니다. 화면을 보고 지금 할 수 있는 판단을 고르세요.</p>
<div id="frame"><button id="begin" disabled>화면 준비 중</button><img id="screen" hidden alt="계정 12개의 대시보드 예시"></div>
<div id="answers">
<button disabled>개인 Atlas 사용</button><button disabled>회사 Atlas 사용</button>
<button disabled>회사 Atlas도 소진 예상</button><button disabled>회사 Atlas 상태 미확인</button>
</div>
<footer><small id="hint">먼저 선택지를 읽으세요. 화면이 나타나면 측정을 시작합니다.</small><small>예시 데이터</small></footer>
</section>
<section id="result" hidden>
<h1>첫 응답 결과</h1><p>이번 참여자의 결과입니다. 페이지를 닫으면 사라집니다.</p>
<table><thead><tr><th>과제</th><th>첫 선택</th><th>정답 여부</th><th>응답 시간</th></tr></thead><tbody id="rows"></tbody></table>
<p id="outcome"></p><button id="again">새로 시작</button>
</section></main>
<script>
const images=IMAGES,byId=id=>document.getElementById(id);
const frame=byId("screen"),begin=byId("begin"),buttons=Array.from(document.querySelectorAll("#answers button"));
const tasks=["계정 찾기","소진 위험 구분","확인 보류"],answers=[1,2,3],limits=[3000,10000,null];
let index,order,records,startTime,phase;
function reset(){
  index=0; order=Math.random()<.5?[0,1,2]:[0,2,1];records=[];
  byId("task").hidden=false; byId("result").hidden=true; prepare();
}
function prepare(){
  phase="ready";frame.hidden=true;begin.hidden=false;begin.disabled=false;
  begin.textContent=index===0?"시작":"다음 화면 보기";
  byId("count").textContent=(index+1)+" / 3";
  buttons.forEach(b=>b.disabled=true);
  byId("hint").textContent="먼저 선택지를 읽으세요. 화면이 나타나면 측정을 시작합니다.";
}
begin.onclick=async()=>{
  if(phase!=="ready")return;
  phase="loading";begin.disabled=true;frame.src=images[order[index]];
  try{await frame.decode()}catch{prepare();byId("hint").textContent="예시 화면을 읽지 못했습니다. 다시 시도하세요.";return}
  requestAnimationFrame(()=>{
    if(phase!=="loading"||document.hidden)return;
    begin.hidden=true;frame.hidden=false;buttons.forEach(b=>b.disabled=false);
    byId("hint").textContent="첫 번째 선택만 기록합니다.";
    startTime=performance.now();phase="answer";
  });
};
document.addEventListener("visibilitychange",()=>{
  if(document.hidden&&(phase==="answer"||phase==="loading")){
    prepare();byId("hint").textContent="화면이 가려져 측정을 중단했습니다. 이 과제는 연습으로만 사용하세요.";
    interrupted=true;
  }
});
let interrupted=false;
buttons.forEach((b,n)=>b.onclick=()=>{
  if(phase!=="answer")return;
  phase="done";const elapsed=performance.now()-startTime;
  const id=order[index];records[id]={n,elapsed,ok:n===answers[id]};
  if(++index<3){prepare();return}
  frame.hidden=true;byId("task").hidden=true;byId("result").hidden=false;
  byId("count").textContent="결과";byId("rows").replaceChildren();
  records.forEach(({n,elapsed,ok},i)=>{
    const row=byId("rows").insertRow();
    for(const value of [tasks[i],buttons[n].textContent,ok?"정답":"오답",(elapsed/1000).toFixed(3)+"초"]){
      row.insertCell().textContent=value;
    }
  });
  const passed=records.every((r,i)=>r.ok&&(limits[i]===null||r.elapsed<=limits[i]));
  byId("outcome").textContent=interrupted?"측정이 중단된 회차입니다. 결과에서 제외하세요.":
    (passed?"세 과제의 기준을 충족했습니다.":"기준을 충족하지 못한 과제가 있습니다.")+
    " 계정 찾기의 목표는 3초, 위험 구분의 목표는 10초입니다. 상태 미확인은 정답만 평가합니다.";
});
byId("again").onclick=()=>{interrupted=false;reset()};reset();
</script></html>'''
Path(sys.argv[2]).write_text(html.replace('IMAGES', repr(images)), encoding='utf-8')
