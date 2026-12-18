'use strict';
const assert = require('node:assert/strict');
const { createApi, applySelected, applyMode, poolFor, measurePool, init, validUrl, PANEL_VERSION } = require('./app');
const json = (body, status = 200) => ({ ok: status < 400, status, json: async () => body });
const status = { slot:'a', running:true, applied_at:1760000000, can_rollback:true };
const groups = [
  { name:'视频', now:'常用', choices:['常用','东京','东京','东京 '],
    kinds:{'常用':'node','东京':'node','东京 ':'node'} },
  { name:'AI 专线', now:'专线', choices:['专线','东京'], kinds:{'专线':'node','东京':'node'} },
  { name:'消息', now:'专线', choices:['专线','东京','默认','DIRECT','待分类'],
    kinds:{'专线':'node','东京':'node','默认':'group',DIRECT:'action','待分类':'unknown'} },
  { name:'GLOBAL', now:'常用', choices:['常用','东京'], kinds:{'常用':'node','东京':'node'} },
  { name:'默认', now:'东京', choices:['常用','东京'], kinds:{'常用':'node','东京':'node'} }
];
const ruleList = [
  { name:'国内站点', updatedAt:'2026-12-18T06:10:01.009Z', ruleCount:0, updatable:true },
  { name:'流媒体', updatedAt:'2026-12-18T05:22:11+08:00', ruleCount:240, updatable:true },
  { name:'自定义', updatedAt:'0001-01-01T00:00:00Z', ruleCount:11, updatable:false },
  { name:'特殊业务', updatedAt:'2026-12-18T06:12:10Z', ruleCount:31, updatable:true }
];
const updatedRules = {updated:['国内站点'], failed:['流媒体'], skipped:['自定义'], uncertain:['特殊业务']};
const alpha = {current:'alpha-7b88c8', channel:'alpha', official:'alpha-7b88c9', status:'alpha_different'};

async function transport() {
  const replies = {
    status, groups:{groups}, select:{result:'selected_not_saved'}, measure:{delay:41},
    mode:{mode:'rule'}, 'set-mode':{mode:'global'}, 'core-version':{version:'Mihomo 1.19.17'},
    apply:{result:'applied'}, refresh:{result:'unchanged'}, rules:{rules:ruleList},
    'update-rules':updatedRules, 'core-check':alpha
  };
  const calls = [];
  const api = createApi(async (url, opts) => {
    calls.push([url, opts]);
    return json(replies[url.split('?')[1]] || {error:'restore'}, url.endsWith('rollback') ? 409 : 200);
  });
  await api('status');
  const g = await api('groups');
  assert.deepEqual(g[0].choices,['常用','东京','东京 ']);
  assert.equal(await api('select',{group:'视频',node:'东京 '}),'selected_not_saved');
  assert.equal(await api('measure',{group:'消息',node:'东京'}),41);
  assert.equal(await api('mode'),'rule');
  assert.equal(await api('set-mode','global'),'global');
  assert.equal(await api('core-version'),'Mihomo 1.19.17');
  const token='https://fixture.invalid/s?key=NO-ECHO';
  assert.equal(await api('apply',token),'applied');
  assert.equal(await api('refresh'),'unchanged');
  assert.deepEqual(await api('rules'),ruleList);
  assert.deepEqual(await api('update-rules'),updatedRules);
  assert.deepEqual(await api('core-check'),alpha);
  await assert.rejects(api('rollback'),{code:'restore'});
  assert.deepEqual(calls.map(([url,o]) => [url,o.body]),[
    ['status',''], ['groups',''], ['select','视频\n东京 \n'], ['measure','消息\n东京\n'],
    ['mode',''], ['set-mode','global\n'], ['core-version',''], ['apply',token+'\n'], ['refresh',''],
    ['rules',''], ['update-rules',''], ['core-check',''], ['rollback','']
  ].map(([op,b])=>['/cgi-bin/profile?'+op,b]));
  for (const [,o] of calls) {
    assert.equal(o.method,'POST');
    assert.equal(o.headers['Content-Type'],'application/x-shellcrash');
    assert.equal(o.credentials,'omit');
    assert.equal(o.mode,'same-origin');
    assert.equal(o.redirect,'error');
    assert.equal(o.cache,'no-store');
  }
  const base='https://fixture.invalid/';
  assert.ok(validUrl(base+'a'.repeat(4095-base.length)));
  for (const invalid of ['http://fixture.invalid','https:///','https://x.invalid/a\nb','https://x.invalid/a b',
    'https://x.invalid/a"','https://x.invalid/a\\b',base+'a'.repeat(4096-base.length),base+'日'.repeat(1400)])
    assert.ok(!validUrl(invalid),invalid);
  const n = calls.length;
  await assert.rejects(api('refresh-provider'),{code:'invalid'});
  await assert.rejects(api('apply','http://fixture.invalid'),{code:'invalid'});
  await assert.rejects(api('set-mode','rule\ndirect'),{code:'invalid'});
  await assert.rejects(api('select',{group:'x\ny',node:'n'}),{code:'invalid'});
  await assert.rejects(api('select',{group:'x',node:'界'.repeat(342)}),{code:'invalid'});
  await assert.rejects(api('status','body'),{code:'invalid'});
  await assert.rejects(api('update-rules','rule-name'),{code:'invalid'});
  await assert.rejects(api('core-check','unstable'),{code:'invalid'});
  assert.equal(calls.length,n);
  await assert.rejects(createApi(async()=>json({groups:[groups[0],groups[0]]}))('groups'),{code:'malformed'});
  await assert.rejects(createApi(async()=>json({mode:'invented'}))('mode'),{code:'malformed'});
  await assert.rejects(createApi(async()=>json({delay:0}))('measure',{group:'x',node:'n'}),{code:'malformed'});
  await assert.rejects(createApi(async()=>json({rules:[{...ruleList[0],ruleCount:-1}]}))('rules'),{code:'malformed'});
  await assert.rejects(createApi(async()=>json({...updatedRules,uncertain:['国内站点']}))('update-rules'),{code:'malformed'});
  await assert.rejects(createApi(async()=>json({...alpha,status:'update_available'}))('core-check'),{code:'malformed'});
  const newerAlpha = {current:'alpha-aabbccd',channel:'alpha',official:'alpha-112233a',status:'update_available'};
  assert.deepEqual(await createApi(async()=>json(newerAlpha))('core-check'), newerAlpha);
  const unread = {current:'',channel:'unknown',official:null,status:'unavailable'};
  assert.deepEqual(await createApi(async()=>json(unread))('core-check'), unread);
  await assert.rejects(createApi(async()=>({ok:false,status:403,json:async()=>{throw Error();}}))('status'),{code:'forbidden'});
  await assert.rejects(createApi(async()=>json({error:'PRIVATE-RAW-RESPONSE'},500))('apply',token),
    e=>e.code==='failed' && !e.message.includes('PRIVATE'));
  await assert.rejects(createApi((_u,o)=>new Promise((_,reject)=>
    o.signal.addEventListener('abort',()=>reject(Error('aborted')))),{deadline:()=>2})('status'),{code:'timeout'});
  // Cancellation is optional at the transport level, never for the caller's
  // deadline: test both a stalled response and a stalled JSON body.
  for (const headersArrive of [false,true]) {
    let signal, requests = 0;
    await assert.rejects(createApi((_u,o)=>{
      requests++;
      signal = o.signal;
      const stalled = new Promise(()=>{});
      return headersArrive ? json(stalled) : stalled;
    },{deadline:()=>5})('status'),{code:'timeout'});
    assert.equal(requests,1);
    assert.equal(signal.aborted,true);
  }

}

async function operations() {
  const actual = structuredClone(groups);
  const writes=[];
  let reads=0;
  const response=await applySelected(async (op,p) => {
    if (op==='groups') { reads++; return structuredClone(actual); }
    writes.push(p);
    if (p.group==='视频') { actual[0].now=p.node; return 'selected_not_saved'; }
    if (p.group==='消息') throw {code:'network'};
    if (p.group==='GLOBAL') { actual[3].now=p.node; throw {code:'network'}; }
    throw Error('unselected write');
  },'东京',['视频','消息','不存在','GLOBAL','视频']);
  assert.equal(reads,2);
  assert.deepEqual(writes.map(x=>x.group),['视频','消息','GLOBAL']);
  assert.deepEqual(response.outcome.map(x=>x.result),['confirmed','not-selected','unavailable','confirmed']);
  assert.equal(response.outcome[0].notSaved,true);
  assert.equal(response.groups[1].now,'专线');
  let first=true;
  const noRead=await applySelected(async op=>{
    if (op==='groups' && first) {first=false;return groups;}
    if (op==='select') return 'selected_not_saved';
    throw {code:'network'};
  },'东京',['视频']);
  assert.equal(noRead.groups,null);
  assert.equal(noRead.outcome[0].result,'unknown');
  const modeCalls=[];
  assert.equal(await applyMode(async(op,value)=>{
    modeCalls.push([op,value]);
    if(op==='set-mode') throw {code:'network'};
    return 'global';
  },'global'),'global');
  assert.deepEqual(modeCalls,[['set-mode','global'],['mode',undefined]]);
  await assert.rejects(applyMode(async op=>op==='mode'?'direct':'rule','global'),
    err=>err.code==='mismatch' && err.observedMode==='direct');
  await assert.rejects(applyMode(async op=>{ if(op==='mode')throw {code:'network'}; return 'rule'; },'global'),
    err=>err.observedMode===null);
  const unique=poolFor(groups,null);
  assert.equal(unique.filter(x=>x.name==='东京').length,1);
  assert.equal(unique.filter(x=>x.name==='东京 ').length,1);
  assert.deepEqual(poolFor(groups,'AI 专线').map(x=>x.name),['专线','东京']);
  assert.ok(!unique.some(x=>['默认','DIRECT','待分类'].includes(x.name)));
  assert.deepEqual(poolFor(groups.map(({kinds,...legacy})=>legacy),null),[],
    'legacy untyped groups never turn routing choices into physical nodes');
  const retyped = await applySelected(async op=>{
    assert.equal(op,'groups','a stale choice is no longer an eligible physical node');
    return [{name:'视频',now:'专线',choices:['专线','东京'],kinds:{'东京':'group'}}];
  },'东京',['视频'],undefined,true);
  assert.equal(retyped.outcome[0].result,'unavailable');
  const jobs=['慢','东京','东京 ','第四','第五','第六'].map(name=>({name,groups:['视频'],using:[]}));
  const pending=new Map(), sent=[];
  let max=0;
  const steps=[];
  const measuring=measurePool(async(op,p)=>{
    assert.equal(op,'measure');
    sent.push(p.node);
    return new Promise((resolve,reject)=>{
      pending.set(p.node,(delay)=>{
        pending.delete(p.node);
        if(delay === null) reject({code:'timeout'});
        else resolve(delay);
      });
      max=Math.max(max,pending.size);
    });
  },[...jobs,jobs[1],{name:'忽略',groups:[],using:[]}],(node,value)=>steps.push([node,value]));
  assert.deepEqual(sent,['慢','东京','东京 ']);
  pending.get('东京 ')(41);
  await flush();
  assert.deepEqual(sent,['慢','东京','东京 ','第四']);
  assert.ok(steps.some(([name,v])=>name==='东京 '&&v.delay===41),'show fast result before slow probes settle');
  assert.ok(pending.has('慢'));
  pending.get('东京')(null);
  await flush();
  assert.ok(pending.has('第五'),'a timed-out worker moves to the next node');
  pending.get('第四')(37);
  await flush();
  assert.ok(pending.has('第六'));
  for (const complete of [...pending.values()]) complete(88);
  const measure=await measuring;
  assert.equal(max,3);
  assert.deepEqual(sent,jobs.map(x=>x.name),'each exact name is measured once');
  assert.equal(measure.total,jobs.length);
  assert.equal(measure.passed,measure.total-1);
  assert.ok(steps.some(([name,v])=>name==='东京'&&v.error==='timeout'));
}

class El {
  constructor(tag='div') {
    this.style={top:''}; this.tag=tag; this.dataset={}; this.children=[]; this.attrs={}; this.hidden=false;
    this.value=''; this.disabled=false; this.textContent=''; this.handlers={};
    this.classList={add:()=>{}};
  }
  append(...items) { this.children.push(...items); }
  appendChild(item) { this.append(item); }
  insertBefore(item,ref) { this.children.splice(ref ? this.children.indexOf(ref) : this.children.length,0,item); }
  get firstChild() { return this.children[0] || null; }
  replaceChildren(...items) { this.children=items; }
  setAttribute(k,v) { this.attrs[k]=v; }
  getAttribute(k) { return this.attrs[k] ?? null; }
  removeAttribute(k) { delete this.attrs[k]; }
  addEventListener(k,v) { this.handlers[k]=v; }
  showModal() { this.open=true; }
  close() { this.open=false; this.handlers.close?.(); }
  click() { if(!this.disabled) this.onclick?.(); }
  all() { return [this,...this.children.flatMap(x=>x.all())]; }
}
function fakePage() {
  const allIds=['overview','pool','manage','groups','nodes','measure','actual-mode',
    'mode-hint','sync-time','dialog','sheet-title','sheet-note','sheet-content','sheet-actions','close','toast',
    'run-state','reload','rules-time','group-count','node-count','panel-error','subscription-url','subscription-apply'];
  const ids=Object.fromEntries(allIds.map(id=>[id,new El()]));
  const lists={};
  for (const [kind,keys] of Object.entries({
    mode:['direct','rule','global'], tab:['overview','pool','manage'],
    action:['rules','sync','rollback','core','status']
  })) lists['[data-'+kind+']']=keys.map(v=>{ const e=new El('button');e.dataset[kind]=v;return e; });
  const doc = {
    body: new El('body'), documentElement: new El('html'), meta: new El('meta'),
    getElementById(id) { return ids[id] || this.body.all().find(el=>el.id === id); },
    querySelector(q) { return q === 'meta[name="shellcrash-panel-version"]' ? this.meta : null; },
    querySelectorAll:q=>lists[q]||[], createElement:t=>new El(t), createElementNS:(_,t)=>new El(t)
  };
  doc.meta.setAttribute('content',PANEL_VERSION);
  return { doc, ids, lists };
}
const flush=async()=>{await new Promise(r=>setImmediate(r));await new Promise(r=>setImmediate(r));};

async function startup() {
  assert.equal(PANEL_VERSION,'0.4.15-permanent-preview');
  for (const issue of ['stale-html','missing-meta','missing-control','no-fetch','embedded']) {
    const { doc, ids } = fakePage();
    let requests = 0, refreshes = 0;
    const win = { fetch:async()=>{requests++;throw Error();}, location:{reload:()=>refreshes++} };
    win.top = win.self = win;
    if (issue === 'stale-html') doc.meta.setAttribute('content','0.4.7-permanent-preview');
    if (issue === 'missing-meta') doc.meta = null;
    if (issue === 'missing-control') delete ids.reload;
    if (issue === 'no-fetch') delete win.fetch;
    if (issue === 'embedded') win.top = {};
    assert.equal(init(doc,win),null,issue);
    assert.equal(doc.documentElement.getAttribute('data-panel-boot'),null,issue);
    assert.equal(requests,0,issue);
    const warning=doc.getElementById('panel-boot-error');
    if (issue === 'embedded') {
      assert.equal(warning,undefined);
      continue;
    }
    assert.equal(warning.getAttribute('role'),'alert',issue);
    assert.ok(warning.children[0].textContent.includes('尚未连接路由器'),issue);
    assert.equal(warning.children[1].textContent,'刷新页面',issue);
    warning.children[1].click();
    assert.equal(refreshes,1,issue);
  }

  // Failure followed by user-initiated reads. The route fixture is on plain
  // HTTP and exposes no secure-only APIs. Never retry via a write.
  const { doc, ids } = fakePage();
  const calls = [];
  let resolveLate;
  let behavior = 'stall';
  const win = {
    isSecureContext:false, location:{protocol:'http:'},
    fetch:async(url,opts)=>{
      assert.equal(doc.documentElement.getAttribute('data-panel-boot'),PANEL_VERSION);
      const op=url.split('?')[1];
      calls.push([op,opts.body]);
      if (behavior === 'stall') return new Promise(resolve=>{resolveLate=resolve;});
      if (behavior === 'network') throw Error('PRIVATE ERROR');
      if (op === 'status') return json(status);
      if (op === 'groups' && behavior === 'group-failure') return json({error:'busy'},409);
      if (op === 'groups') return json({groups});
      if (op === 'mode') return json({error:'invalid'},400); // old CGI: not an outage
      throw Error('unexpected '+op);
    }
  };
  win.self = win.top = win;
  const boot=init(doc,win,{deadline:()=>10});
  assert.equal(doc.documentElement.getAttribute('data-panel-boot'),PANEL_VERSION);
  assert.equal(ids.reload.disabled,true);
  await boot.ready;
  assert.equal(ids['panel-error'].hidden,false);
  assert.match(ids['panel-error'].textContent,/读取运行状态超时.*刷新/);
  assert.equal(ids.reload.disabled,false);
  behavior = 'network';
  await ids.reload.onclick();
  assert.match(ids['panel-error'].textContent,/未能连接面板接口.*刷新/);
  assert.ok(!ids['panel-error'].textContent.includes('PRIVATE'));
  behavior = 'group-failure';
  await ids.reload.onclick();
  assert.match(ids['panel-error'].textContent,/暂时读不到策略组.*刷新/);
  assert.equal(ids['run-state'].textContent,'定制版运行中');
  behavior = 'ok';
  await ids.reload.onclick();
  assert.equal(ids['panel-error'].hidden,true);
  assert.equal(ids['actual-mode'].textContent,'模式未知');
  resolveLate(json({...status,running:false}));
  await flush();
  assert.equal(ids['run-state'].textContent,'定制版运行中','late timed-out result is ignored');
  assert.deepEqual(calls,[
    ...Array(3).fill([['status',''],['groups',''],['mode','']]).flat(),
    ['status',''],['groups',''],['mode','']
  ]);
}

async function ui() {
  const { doc, ids, lists } = fakePage();
  const calls=[], probes=new Map();
  const state=structuredClone(groups);
  let mode='rule', supported=false;
  const win={scrollTo:(x,y)=>{win.scrollX=x;win.scrollY=y;},setTimeout:()=>0,fetch:async (url,opts) => {
    const op=url.split('?')[1];
    calls.push([op,opts.body]);
    if(op==='status')return json(status);
    if(op==='groups')return json({groups:state});
    if(op==='mode')return supported ? json({mode}) : json({error:'invalid'},400);
    if(op==='set-mode') {
      mode=opts.body.slice(0,-1);
      return json({mode});
    }
    if(op==='core-version')return json({version:'Mihomo 1.19.17'});
    if(op==='core-check')return json(alpha);
    if(op==='rules')return json({rules:ruleList});
    if(op==='update-rules')return json(updatedRules);
    if(op==='apply')return json({result:'applied'});
    if(op==='measure') {
      const [,node]=opts.body.split('\n');
      return new Promise(resolve=>probes.set(node,resolve));
    }
    if(op==='select') {
      const [group,node]=opts.body.split('\n');
      state.find(g=>g.name===group).now=node;
      return json({result:'selected_not_saved'});
    }
    throw Error('unexpected '+op);
  }};
  win.top=win.self=win;
  await init(doc,win).ready;
  assert.equal(ids['run-state'].textContent,'定制版运行中');
  assert.equal(ids['actual-mode'].textContent,'模式未知');
  assert.ok(lists['[data-mode]'].every(b=>b.disabled));
  assert.equal(calls.some(x=>['rules','update-rules','core-version','core-check'].includes(x[0])),false,
    'no maintenance reads or writes on boot');
  lists['[data-tab]'].find(x=>x.dataset.tab==='pool').click();
  const node=ids.nodes.children.find(row=>row.children[0].all().some(x=>x.textContent==='东京'));
  node.children[0].click();
  const checks=ids['sheet-content'].all().filter(x=>x.tag==='input');
  assert.ok(checks.some(x=>x.value==='AI 专线'));
  assert.ok(checks.every(x=>!x.checked),'no group, especially AI, is checked by default');
  assert.ok(ids['sheet-actions'].children[1].disabled);
  const video=checks.find(x=>x.value==='视频');
  video.checked=true; video.onchange();
  ids['sheet-actions'].children[1].click();
  await flush();
  assert.deepEqual(calls.filter(x=>x[0]==='select'),[['select','视频\n东京\n']]);
  assert.ok(ids.toast.textContent.includes('已切换，但未保存到重启后的选择'));
  lists['[data-tab]'].find(x=>x.dataset.tab==='overview').click();
  const groupRow=()=>ids.groups.children.find(row=>row.children[0].all().some(x=>x.textContent==='消息')).children[0];
  const pickNode=(name)=>ids['sheet-content'].all().find(x=>x.tag==='button'&&x.children[0]?.textContent===name);
  const homeTab=lists['[data-tab]'].find(x=>x.dataset.tab==='overview');
  const onHome=()=>{
    assert.equal(ids.overview.hidden,false);
    assert.equal(ids.pool.hidden,true);
    assert.equal(homeTab.getAttribute('aria-current'),'page');
  };
  win.scrollY=216;
  groupRow().click();
  const modal=ids.dialog;
  assert.equal(doc.body.style.top,'-216px');
  assert.equal(doc.documentElement.getAttribute('data-sheet-open'),'');
  const drag=(top,dy,target=ids['sheet-content'],height=700)=>{
    Object.assign(modal,{scrollHeight:height,clientHeight:400,scrollTop:top});
    let blocked=false;
    modal.handlers.touchstart({touches:[{clientY:150}]});
    modal.handlers.touchmove({touches:[{clientY:150+dy}],target,cancelable:true,preventDefault(){blocked=true;}});
    return blocked;
  };
  assert.ok(drag(0,20) && drag(300,-20) && drag(0,-10,modal));
  assert.ok(drag(0,-20,undefined,400));
  assert.ok(!drag(0,-20) && !drag(300,20) && !drag(100,30));
  win.scrollY=0;
  modal.close();
  assert.equal(win.scrollY,216);
  assert.equal(doc.body.style.top,'');
  assert.equal(doc.documentElement.getAttribute('data-sheet-open'),null);
  groupRow().click();
  modal.handlers.close();
  assert.equal(doc.body.style.top,'-216px');
  assert.equal(modal.scrollTop,0);
  ids.close.click();
  assert.equal(win.scrollY,216);
  groupRow().click();
  onHome();
  assert.equal(ids.dialog.open,true);
  assert.equal(ids['sheet-title'].textContent,'消息');
  assert.equal(pickNode('专线').getAttribute('aria-current'),'true');
  assert.ok(pickNode('专线').all().some(x=>x.textContent==='当前使用'));
  assert.ok(pickNode('默认').all().some(x=>x.textContent==='跟随策略组'));
  assert.ok(pickNode('DIRECT').all().some(x=>x.textContent==='内置动作'));
  assert.ok(pickNode('待分类').all().some(x=>x.textContent==='类别未确认'));
  assert.equal(pickNode('常用'),undefined,'a group sheet only offers its own nodes');
  ids['sheet-actions'].children[0].click();
  assert.equal(ids.dialog.open,false);
  assert.equal(calls.filter(x=>x[0]==='select').length,1,'cancelling never makes a write');
  onHome();
  groupRow().click();
  pickNode('专线').click();
  assert.equal(ids.dialog.open,false);
  assert.equal(calls.filter(x=>x[0]==='select').length,1,'current node is a no-op');
  onHome();
  groupRow().click();
  const beforePick=calls.length;
  pickNode('东京').click();
  assert.equal(ids.dialog.open,false);
  onHome();
  await flush();
  assert.deepEqual(calls.filter(x=>x[0]==='select'),[['select','视频\n东京\n'],['select','消息\n东京\n']]);
  assert.equal(calls.length,beforePick+1);
  assert.ok(groupRow().all().some(x=>x.textContent==='东京'),'readback updates the same Home row');
  onHome();
  assert.equal(ids['sheet-actions'].children.length,0);

  lists['[data-tab]'].find(x=>x.dataset.tab==='pool').click();
  assert.equal(calls.some(x=>x[0]==='measure'),false,'no auto-probes on boot, selecting, or visiting the pool');
  ids.measure.click();
  const before=calls.length;
  assert.equal(probes.size,3);
  assert.equal(ids.measure.disabled,true);
  assert.equal(ids.reload.disabled,false);
  ids.measure.click();
  assert.equal(calls.length,before,'cannot duplicate an active batch');
  const rowFor=(name)=>ids.nodes.children.find(row=>row.all().some(x=>x.textContent===name));
  assert.equal(rowFor('默认'),undefined,'nested strategy is selectable on Home, never a node');
  assert.ok(!probes.has('默认')&&!probes.has('DIRECT')&&!probes.has('待分类'));
  const fastRow=rowFor('东京');
  probes.get('东京')(json({delay:41}));
  await flush();
  assert.equal(rowFor('东京'),fastRow,'finishing an individual probe does not rebuild the list');
  assert.ok(fastRow.all().some(x=>x.textContent==='41 ms'));
  assert.ok(ids.nodes.all().some(x=>x.textContent==='测试中…'));
  assert.equal(probes.size,4,'a worker takes the next node while the other two are pending');
  for (const resolve of probes.values()) resolve(json({delay:52}));
  await flush();
  assert.equal(ids.measure.disabled,false);
  assert.match(ids.toast.textContent,/已测 4 个节点，4 个返回延迟/);
  assert.equal(calls.filter(x=>x[0]==='select').length,2,'latency probes never switch a node');
  const token='https://fixture.invalid/s?secret=NO-ECHO';
  ids['subscription-url'].value=token;
  ids['subscription-apply'].click();
  assert.equal(ids['subscription-url'].value,'');
  assert.ok(!Object.values(ids).flatMap(x=>x.all()).some(x=>x.textContent.includes('NO-ECHO')));
  ids.close.click();
  assert.ok(!calls.some(x=>x[0]==='apply'));
  assert.equal(ids['sheet-actions'].children.length,0);
  ids['subscription-url'].value=token;
  ids['subscription-apply'].click();
  ids['sheet-actions'].children[1].click();
  await flush();
  assert.deepEqual(calls.filter(x=>x[0]==='apply'),[['apply',token+'\n']]);
  assert.ok(!ids.toast.textContent.includes('NO-ECHO'));
  lists['[data-action]'].find(x=>x.dataset.action==='core').click();
  await flush();
  assert.ok(ids['sheet-content'].children.some(x=>x.textContent.includes('Mihomo 1.19.17')));
  assert.deepEqual(calls.filter(x=>x[0]==='core-version'),[['core-version','']]);
  assert.ok(!calls.some(x=>x[0]==='core-check'),'simple version read does not check official releases');
  ids['sheet-actions'].children.find(x=>x.textContent==='检查新版').click();
  await flush();
  assert.deepEqual(calls.filter(x=>x[0]==='core-check'),[['core-check','']]);
  assert.ok(ids['sheet-content'].children.some(x=>x.textContent==='官方 Alpha 构建不同，未确认更新'));
  assert.equal(ids['sheet-actions'].children.length,0,'no upgrade action');
  ids.close.click();

  const rulesButton=lists['[data-action]'].find(x=>x.dataset.action==='rules');
  rulesButton.click();
  await flush();
  assert.deepEqual(calls.filter(x=>x[0]==='rules'),[['rules','']]);
  assert.ok(ids['sheet-content'].all().some(x=>x.textContent==='国内站点'));
  assert.match(ids['rules-time'].textContent,/4 个规则集，3 个可独立更新/);
  assert.ok(!calls.some(x=>x[0]==='update-rules'),'opening the status view does not update rules');
  ids.close.click();
  assert.ok(!calls.some(x=>x[0]==='update-rules'),'cancel does not update rules');
  rulesButton.click();
  await flush();
  assert.equal(ids['sheet-actions'].children[0].textContent,'立即更新');
  ids['sheet-actions'].children[0].click();
  await flush();
  assert.deepEqual(calls.slice(-2),[['update-rules',''],['rules','']]);
  assert.equal(calls.filter(x=>x[0]==='update-rules').length,1);
  assert.ok(!calls.some(x=>x[0]==='refresh'),'rule updates never synchronize the subscription');
  assert.match(ids['sheet-note'].textContent,/未确认.*不会自动重试/);
  for (const line of ['已更新 1 项：国内站点','失败 1 项：流媒体','已跳过 1 项：自定义','结果未确认 1 项：特殊业务'])
    assert.ok(ids['sheet-content'].all().some(x=>x.textContent===line),line);
  ids.close.click();
  supported=true;
  ids.reload.click();
  await flush();
  assert.equal(ids['actual-mode'].textContent,'分流');
  lists['[data-mode]'].find(x=>x.dataset.mode==='global').click();
  assert.ok(!calls.some(x=>x[0]==='set-mode'),'no write before confirmation');
  ids['sheet-actions'].children[1].click();
  await flush();
  assert.deepEqual(calls.slice(-1),[['set-mode','global\n']]);
  assert.equal(ids['actual-mode'].textContent,'全局');
}

(async()=>{
  await transport();
  await operations();
  await startup();
  await ui();
  console.log('panel-v2 API, confirmed operations and DOM contract tests passed');
})().catch(err=>{console.error(err);process.exitCode=1;});
