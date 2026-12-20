'use strict';
const assert = require('node:assert/strict');
const { createApi, applyMode, poolFor, measurePool, init, validUrl, PANEL_VERSION } = require(process.env.PANEL_TEST_APP || './app');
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
const updatedRules = {updated:['国内站点'], failed:['流媒体'], skipped:['自定义'], skipReasons:['unsupported'], uncertain:['特殊业务']};
const alpha = {current:'alpha-7b88c8', channel:'alpha', official:'alpha-7b88c9', status:'alpha_different'};

async function transport() {
  const replies = {
    status, groups:{groups}, select:{result:'selected_not_saved'}, measure:{delay:41},
    mode:{mode:'rule'}, 'set-mode':{mode:'global'}, 'core-version':{version:'Mihomo 1.19.17'},
    'set-subscription':{result:'applied'}, 'upload-config':{result:'unchanged'}, rules:{rules:ruleList},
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
  assert.equal(await api('set-subscription',token),'applied');
  assert.equal(await api('upload-config','yaml'),'unchanged');
  assert.deepEqual(await api('rules'),ruleList);
  assert.deepEqual(await api('update-rules'),updatedRules);
  assert.deepEqual(await api('core-check'),alpha);
  await assert.rejects(api('rollback'),{code:'invalid'});
  assert.deepEqual(calls.map(([url,o]) => [url,o.body]),[
    ['status',''], ['groups',''], ['select','视频\n东京 \n'], ['measure','消息\n东京\n'],
    ['mode',''], ['set-mode','global\n'], ['core-version',''], ['set-subscription',token+'\n'], ['upload-config','yaml'],
    ['rules',''], ['update-rules',''], ['core-check','']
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
  await assert.rejects(api('set-subscription','http://fixture.invalid'),{code:'invalid'});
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
  await assert.rejects(createApi(async()=>json({error:'PRIVATE-RAW-RESPONSE'},500))('set-subscription',token),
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
    this.classList={add(){},remove(){},toggle(){}};
  }
  contains(e){return this.all().includes(e)}
  append(...items) {for(const i of items)i.parentElement=this; this.children.push(...items); }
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
  const allIds=['overview','manage','groups','health','version','memory','uptime','actual-mode',
    'mode-hint','fleet-time','sync-time','dialog','sheet-title','sheet-note','sheet-content','sheet-actions','close','toast',
    'run-state','reload','rules-time','group-count','node-count','panel-error','subscription-url','subscription-apply'];
  const ids=Object.fromEntries(allIds.map(id=>[id,new El()]));
  const lists={};
  for (const [kind,keys] of Object.entries({
    mode:['direct','rule','global'], tab:['overview','manage'],
    action:['svc-start','svc-stop','svc-restart','rules','update-subscription','update-rules','config','core','status']
  })) lists['[data-'+kind+']']=keys.map(v=>{ const e=new El('button');e.dataset[kind]=v;return e; });
  const doc = {
    addEventListener(){}, body: new El('body'), documentElement: new El('html'), meta: new El('meta'),
    getElementById(id) { return ids[id] || this.body.all().find(el=>el.id === id); },
    querySelector(q) { return q === 'meta[name="shellcrash-panel-version"]' ? this.meta : null; },
    querySelectorAll:q=>lists[q]||[], createElement:t=>new El(t), createElementNS:(_,t)=>new El(t)
  };
  doc.meta.setAttribute('content',PANEL_VERSION);
  return { doc, ids, lists };
}
const flush=async()=>{await new Promise(r=>setImmediate(r));await new Promise(r=>setImmediate(r));};

async function startup() {
  assert.ok(PANEL_VERSION);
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
      if(op==='overview') return behavior==='group-failure' ? json({error:'busy'},409) :
        json({status,groups,pins:{},delays:{}});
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
  assert.match(ids['panel-error'].textContent,/暂时读不到运行状态.*刷新/);
  assert.equal(ids['run-state'].textContent,'运行状态未确认');
  behavior = 'ok';
  await ids.reload.onclick();
  assert.equal(ids['panel-error'].hidden,true);
  assert.equal(ids['actual-mode'].textContent,'模式未知');
  resolveLate(json({...status,running:false}));
  await flush();
  assert.equal(ids['run-state'].textContent,'运行中','late timed-out result is ignored');
  assert.deepEqual(calls,Array(4).fill(['overview','']));
}

async function wideBoot() {
  const {doc,ids}=fakePage(), calls=[];
  const win={matchMedia:()=>({matches:true}),fetch:async url=>{
    const op=url.split('?')[1];
    calls.push(op);
    if(op==='overview')return json({status,groups,pins:{},delays:{}});
    if(op==='subscription'||op==='update-subscription')return json({count:op==='subscription'?7:8,updatedAt:''});
    if(op==='config-info')return json({bytes:12000,applied:1720000000});
    if(op==='rules')return json({rules:ruleList});
    if(op==='core-version')return json({version:'Alpha-test'});
    if(op==='info')return json({rss:40960});
    throw Error(op);
  }};
  win.self=win.top=win;
  await init(doc,win).ready;
  await flush();
  assert.ok(!ids.overview.hidden && !ids.manage.hidden);
  assert.equal(ids.memory.textContent,'40.0 MiB');
  assert.deepEqual(calls.sort(),['config-info','core-version','info','overview','rules','subscription']);
}

async function ui() {
  const { doc, ids, lists } = fakePage();
  const calls=[], probes=new Map();
  const state=structuredClone(groups), pins={};
  let running=true, refuse=false;
  let mode='rule', supported=false;
  const win={scrollTo:(x,y)=>{win.scrollX=x;win.scrollY=y;},setTimeout:()=>0,fetch:async (url,opts) => {
    const op=url.split('?')[1];
    calls.push([op,opts.body]);
    if(op==='overview')return json({status:{...status,running,mode:supported?mode:null,uptime:7200},groups:state,pins,delays:{'专线':{delay:62,time:1756000000}}});
    if(op==='service'){
      running=opts.body!=='stop\n';
      return json({result:running?'started':'stopped'});
    }
    if(op==='info')return json({rss:40960});
    if(op==='pin'||op==='unpin') {
      const [group,node]=opts.body.split('\n');
      if(op==='pin')pins[group]=node;else delete pins[group];
      return json({result:op});
    }
    if(op==='status')return json(status);
    if(op==='groups')return json({groups:state});
    if(op==='mode')return supported ? json({mode}) : json({error:'invalid'},400);
    if(op==='set-mode') {
      mode=opts.body.slice(0,-1);
      return json({mode});
    }
    if(op==='core-version')return json({version:'Mihomo 1.19.17'});
    if(op==='core-check')return json(alpha);
    if(op==='subscription'||op==='update-subscription')return json({count:op==='subscription'?7:8,updatedAt:''});
    if(op==='config-info')return json({bytes:12000,applied:1720000000});
    if(op==='rules')return json({rules:ruleList});
    if(op==='update-rules')return json(updatedRules);
    if(op==='set-subscription')return json({result:'applied'});
    if(op==='measure') {
      const [,node]=opts.body.split('\n');
      return new Promise(resolve=>probes.set(node,resolve));
    }
    if(op==='select') {
      if(refuse)return json({error:'nodes'},503);
      const [group,node]=opts.body.split('\n');
      state.find(g=>g.name===group).now=node;
      return json({result:'selected_not_saved'});
    }
    throw Error('unexpected '+op);
  }};
  win.top=win.self=win;
  ids.theme=new El('button');
  const prefs=new Map();
  win.localStorage={getItem:k=>prefs.get(k),setItem:(k,v)=>prefs.set(k,v)};
  const media={matches:true,addEventListener:(type,fn)=>media.change=fn};
  const wide={matches:false,addEventListener:(type,fn)=>wide.change=fn};
  win.matchMedia=q=>q.includes('min-width')?wide:media;
  await init(doc,win).ready;
  assert.equal(doc.documentElement.dataset.theme,'dark');
  media.matches=false;media.change();
  assert.equal(doc.documentElement.dataset.theme,'light');
  ids.theme.click();media.change();
  assert.equal(prefs.get('laobai-theme'),'dark');
  assert.equal(doc.documentElement.dataset.theme,'dark');
  assert.equal(ids['run-state'].textContent,'运行中');
  assert.equal(ids['actual-mode'].textContent,'模式未知');
  assert.ok(lists['[data-mode]'].every(b=>b.disabled));
  assert.equal(calls.some(x=>['rules','update-rules','core-version','core-check'].includes(x[0])),false,
    'no maintenance reads or writes on boot');
  assert.deepEqual(calls,[['overview','']]);
  assert.equal(ids.uptime.textContent,'已运行 2 小时 0 分钟');
  assert.ok(ids.groups.all().some(x=>x.textContent==='62 ms'));
  const original=ids.groups.children[0];
  original.children[1].click();
  const pick=()=>ids['sheet-content'].all().find(x=>x.tag==='button'&&x.children[0]?.textContent==='东京');
  refuse=true;
  pick().click(); await flush();
  assert.ok(ids.dialog.open);
  assert.match(ids['sheet-note'].textContent,/未能确认/);
  refuse=false;
  pick().click(); await flush();
  assert.equal(ids.dialog.open,false);
  assert.ok(ids.toast.textContent.includes('已切换，但未保存到重启后的选择'));
  calls.length=0;
  const groupRow=()=>ids.groups.children.find(row=>row.children[1].all().some(x=>x.textContent==='消息')).children[1];
  const pickNode=(name)=>ids['sheet-content'].all().find(x=>x.tag==='button'&&x.children[0]?.textContent===name);
  const homeTab=lists['[data-tab]'].find(x=>x.dataset.tab==='overview');
  const onHome=()=>{
    assert.equal(ids.overview.hidden,false);

    assert.equal(homeTab.getAttribute('aria-current'),'page');
  };
  win.scrollY=216;
  groupRow().click();
  const modal=ids.dialog;
  assert.equal(doc.body.style.top,'-216px');
  assert.equal(doc.documentElement.getAttribute('data-sheet-open'),'');
  const drag=(top,dy,target=ids['sheet-content'],height=700)=>{
    Object.assign(ids["sheet-content"],{scrollHeight:height,clientHeight:400,scrollTop:top});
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
  assert.equal(ids['sheet-content'].scrollTop,0);
  ids.close.click();
  assert.equal(win.scrollY,216);
  groupRow().click();
  onHome();
  assert.equal(ids.dialog.open,true);
  assert.equal(ids['sheet-title'].textContent,'消息');
  assert.equal(pickNode('专线').getAttribute('aria-current'),'true');
  assert.ok(pickNode('专线').all().some(x=>x.textContent==='✓'));
  assert.ok(pickNode('默认').all().some(x=>x.textContent==='跟随策略组'));
  assert.ok(pickNode('DIRECT').all().some(x=>x.textContent==='内置动作'));
  assert.ok(pickNode('待分类').all().some(x=>x.textContent==='类别未确认'));
  assert.equal(pickNode('常用'),undefined,'a group sheet only offers its own nodes');
  ids.close.click();
  assert.equal(ids.dialog.open,false);
  assert.equal(calls.filter(x=>x[0]==='select').length,0,'cancelling never makes a write');
  onHome();
  groupRow().click();
  pickNode('专线').click();
  assert.equal(ids.dialog.open,false);
  assert.equal(calls.filter(x=>x[0]==='select').length,0,'current node is a no-op');
  onHome();
  groupRow().click();
  const beforePick=calls.length;
  const oldRow=groupRow();
  pickNode('东京').click();
  assert.equal(ids.dialog.open,true);
  onHome();
  await flush();
  assert.deepEqual(calls.filter(x=>x[0]==='select'),[['select','消息\n东京\n']]);
  assert.equal(calls.length,beforePick+1);
  assert.ok(groupRow().all().some(x=>x.textContent==='东京'),'readback updates the same Home row');
  onHome();
  assert.equal(ids['sheet-actions'].children.length,0);

  assert.equal(oldRow,groupRow());
  assert.equal(calls.some(x=>x[0]==='measure'),false);
  groupRow().click();
  const probe=ids['sheet-actions'].children[1];
  assert.equal(probe.textContent,'测延迟');
  probe.click();
  const before=calls.length;
  assert.deepEqual([...probes.keys()].sort(),['专线','东京'].sort());
  assert.ok(probe.disabled);
  probe.click();
  assert.equal(calls.length,before);
  probes.get('东京')(json({delay:41}));
  await flush();
  assert.ok(pickNode('东京').all().some(x=>x.textContent==='41 ms'));
  assert.equal(groupRow(),oldRow);
  assert.ok(ids.groups.all().filter(x=>x.textContent==='41 ms').length>=2);
  ids.close.click();
  assert.equal(probes.size,2);
  for(const resolve of probes.values())resolve(json({delay:52}));
  await flush();
  groupRow().click();assert.equal(ids["sheet-actions"].children[1].disabled,false);ids.close.click();
  assert.match(ids.toast.textContent,/已测 2 个节点，2 个返回延迟/);
  assert.equal(calls.filter(x=>x[0]==='select').length,1);
  const token='https://fixture.invalid/s?secret=NO-ECHO';
  ids['subscription-url'].value=token;
  ids['subscription-apply'].click();
  assert.equal(ids['subscription-url'].value,'');
  assert.ok(!Object.values(ids).flatMap(x=>x.all()).some(x=>x.textContent.includes('NO-ECHO')));
  ids.close.click();
  assert.ok(!calls.some(x=>x[0]==='set-subscription'));
  assert.equal(ids['sheet-actions'].children.length,0);
  ids['subscription-url'].value=token;
  ids['subscription-apply'].click();
  ids['sheet-actions'].children[1].click();
  await flush();
  assert.deepEqual(calls.filter(x=>x[0]==='set-subscription'),[['set-subscription',token+'\n']]);
  assert.ok(!ids.toast.textContent.includes('NO-ECHO'));
  lists['[data-tab]'].find(x=>x.dataset.tab==='manage').click();
  await flush();
  assert.equal(ids.memory.textContent,'40.0 MiB');
  const updater=lists['[data-action]'].find(b=>b.dataset.action==='update-subscription');
  updater.click();updater.click();await flush();
  assert.equal(calls.filter(x=>x[0]==='update-subscription').length,1);
  assert.match(ids['fleet-time'].textContent,/8 个节点/);
  if (process.env.PANEL_TEST_APP) {
    const version = require('fs').readFileSync(require('path').join(__dirname, '..', 'VERSION'), 'utf8').trim();
    assert.equal(ids.version.textContent, 'v' + version);
    assert.equal(PANEL_VERSION, version + '-permanent-preview');
  }
  assert.equal(calls.filter(x=>x[0]==='core-version').length,1);
  assert.equal(calls.filter(x=>x[0]==='core-check').length,0);
  calls.length=0;
  lists['[data-action]'].find(x=>x.dataset.action==='core').click();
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
  assert.match(ids['rules-time'].textContent,/4 个规则集.*最近更新/);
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
  for (const line of ['已更新 1 项：国内站点','失败 1 项：流媒体','已跳过 1 项：自定义','非 HTTP 来源，无需拉取：自定义','结果未确认 1 项：特殊业务'])
    assert.ok(ids['sheet-content'].all().some(x=>x.textContent===line),line);
  ids.close.click();
  supported=true;
  ids.reload.click();
  await flush();
  assert.equal(ids['actual-mode'].textContent,'分流');
  lists['[data-tab]'].find(x=>x.dataset.tab==='overview').click();
  const global=lists['[data-mode]'].find(x=>x.dataset.mode==='global');
  const pin=()=>groupRow().parentElement.children[0];
  assert.match(pin().title,/锁定消息.*东京/);
  pin().click();
  await flush();
  assert.equal(pins['消息'],'东京');
  assert.equal(pin().getAttribute('aria-pressed'),'true');
  global.click();assert.match(ids['sheet-title'].textContent,/已锁定/);ids.close.click();
  ids.reload.click();await flush();
  groupRow().click();
  assert.ok(pickNode('专线').disabled);
  assert.equal(ids['sheet-actions'].children[1].textContent,'测延迟');
  ids.close.click();pin().click();ids['sheet-actions'].children[0].click();
  assert.equal(pins['消息'],'东京');
  pin().click();
  ids['sheet-actions'].children[1].click();
  await flush();
  assert.equal(pins['消息'],undefined);
  global.click();
  await flush();
  assert.deepEqual(calls.slice(-1),[['set-mode','global\n']]);
  const action=id=>lists['[data-action]'].find(b=>b.dataset.action===id);
  assert.ok(action('svc-start').disabled);
  action('svc-stop').click();
  assert.ok(ids.dialog.open);
  assert.ok(!calls.some(x=>x[0]==='service'));
  ids['sheet-actions'].children[1].click();await flush();
  assert.equal(running,false);
  assert.ok(action('update-subscription').disabled && action('svc-restart').disabled && action('svc-stop').disabled);
  assert.equal(action('svc-start').disabled,false);
  action('svc-start').click();await flush();
  assert.equal(running,true);
  assert.ok(action('svc-start').disabled);
  assert.deepEqual(calls.filter(x=>x[0]==='service'),[['service','stop\n'],['service','start\n']]);
  assert.equal(ids['actual-mode'].textContent,'全局');
  lists['[data-tab]'].find(x=>x.dataset.tab==='overview').click();
  calls.length=0;
  wide.matches=true; wide.change(); await flush();
  assert.ok(!ids.overview.hidden && !ids.manage.hidden);
  assert.deepEqual(calls.map(x=>x[0]).sort(),['config-info','core-version','info','rules','subscription']);
  ids['subscription-url'].value=token;
  wide.matches=false; wide.change();
  assert.ok(!ids.overview.hidden && ids.manage.hidden);
  assert.equal(ids['subscription-url'].value,'');
}

(async()=>{
  await transport();
  await operations();
  await startup();
  await wideBoot();
  await ui();
  console.log('panel-v2 API, confirmed operations and DOM contract tests passed');
})().catch(err=>{console.error(err);process.exitCode=1;});
