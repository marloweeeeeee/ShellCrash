// Offline interaction tests, no browser, network or router required.
const {readFileSync}=require('node:fs');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const html=readFileSync(__dirname+'/web/index.html','utf8');
const ids=[...html.matchAll(/id="([^"]+)"/g)].map(m=>m[1]);
function element(){
  return {children:[],classList:{toggle(){},remove(){}},append(...items){this.children.push(...items);},
    setAttribute(k,v){this[k]=v;},replaceChildren(){this.children=[];},get lastChild(){return this.children.at(-1);}};
}
const elements=Object.fromEntries(ids.map(id=>[id,element()]));
let active=0, peak=0;
const dialog={showModal(){this.open=true;},close(){this.open=false;}};
const form={}, calls=[];
let offline=false;
const window={}; window.self=window.top=window;
const context={
  window, TextEncoder,
  document:{createElement:element,getElementById:id=>elements[id],querySelector:s=>s==='form'?form:dialog},
  fetch:async (url,opts)=>{
    const op=url.split('?')[1];
    calls.push(op);
    assert.equal(opts.method,'POST');
    assert.equal(opts.headers['Content-Type'],'application/x-shellcrash');
    assert.ok(!url.includes('private'));
    if(offline)throw Error('offline');
    if(op==='measure'){
      peak=Math.max(peak,++active); await new Promise(resolve=>setImmediate(resolve));active--;
    }
    if(op==='select')assert.equal(opts.body,'节点选择\n东京 & 1\n');
    if(op==='apply')assert.equal(opts.body,'https://example.org/private\n');
    return {ok:op!=='apply',json:async()=>({
      groups:{groups:[{name:'节点选择',now:'A',choices:['A','东京 & 1','C','D']}]},
      measure:{delay:52},select:{result:'selected'},
      status:{slot:'a',running:true,can_rollback:true,applied_at:1700000000},
      apply:{error:'validation'},refresh:{result:'unchanged'},rollback:{result:'applied'}
    })[op]};
  }
};
vm.runInNewContext(readFileSync(__dirname+'/web/app.js','utf8'),context);
const tick=()=>new Promise(resolve=>setImmediate(resolve));
(async()=>{
  await tick();
  assert.equal(elements.running.textContent,'运行中');
  elements.refresh.onclick();elements.refresh.onclick();await tick();
  assert.deepEqual(calls,['status','groups','refresh','status','groups']);
  assert.match(elements.message.textContent,/未变/);
  elements.url.value='http://example.org';form.onsubmit({preventDefault(){}});
  assert.equal(calls.length,5);
  assert.equal(elements.choices.children.length,4);
  await elements.choices.children[1].onclick();
  assert.equal(elements.choices.children[1]['aria-pressed'],'true');
  await elements.measure.onclick();
  assert.equal(peak,3);
  assert.equal(elements.choices.children[2].lastChild.textContent,'52 ms');
  elements.url.value='https://example.org/private';form.onsubmit({preventDefault(){}});
  await tick();
  assert.equal(elements.url.value,'');
  assert.match(elements.message.textContent,/校验失败/);
  elements.rollback.onclick();assert.equal(dialog.open,true);
  elements.cancel.onclick();assert.ok(!calls.includes('rollback'));
  elements.rollback.onclick();elements.confirm.onclick();await tick();
  assert.equal(dialog.open,false);assert.match(elements.message.textContent,/已恢复/);
  offline=true;elements.check.onclick();await tick();
  assert.ok(elements.apply.disabled && elements.rollback.disabled);
  offline=false;elements.check.onclick();await tick();
  assert.equal(elements.apply.disabled,false);
  console.log('Panel interactions OK');
})().catch(e=>{console.error(e);process.exitCode=1;});
