'use strict';

/* LAOBAI HOME v2. No embedded controller URL, secret, or subscription. */
(function (root) {
  const PANEL_VERSION = '@PANEL_VERSION@';
  const endpoint = '/cgi-bin/profile?';
  const routes = Object.freeze({
    overview: 12000, info: 4000, pin: 12000, unpin: 12000, status: 10000, groups: 10000, mode: 10000, 'set-mode': 15000, 'core-version': 10000,
    'core-check': 15000, rules: 10000, 'update-rules': 100000,
    select: 12000, measure: 22000, subscription: 10000, 'update-subscription': 45000,
    'config-info': 10000, 'download-config': 15000, 'upload-config': 400000, 'set-subscription': 400000, service: 400000
  });
  const labels = Object.freeze({ rule: '分流', direct: '直连', global: '全局' });
  const choiceKinds = new Set(['node', 'group', 'action', 'unknown']);
  const builtInActions = new Set(['DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'COMPATIBLE']);
  const coreMessages = Object.freeze({
    update_available: '有新版',
    up_to_date: '已是官方稳定版',
    ahead: '当前版本高于官方稳定版',
    alpha_different: '官方 Alpha 构建不同，未确认更新',
    unavailable: '暂未读到可核对的官方版本',
    unrecognized: '当前构建未能与官方版本比较'
  });
  const ruleOutcomes = Object.freeze({
    updated: '已更新', failed: '失败', skipped: '已跳过', uncertain: '结果未确认'
  });
  const errors = Object.freeze({
    forbidden: '此入口没有面板访问权限，请使用路由器允许的地址。',
    invalid: '面板接口拒绝了请求。',
    nodes: '控制器未能确认此节点操作。',
    status: '暂时读不到运行状态。',
    stopped: '请先启动代理服务，再更新配置。',
    busy: '路由器正在更新，请稍后重新读取。',
    pins:'固定节点或策略组异常，请核实 AI 出口。',
    subscription:'无法验证节点订阅，请检查订阅源。',
    uncertain:'订阅更新结果未确认，请稍后刷新。',
    validation: '配置校验失败，未确认应用。',
    unverified: '配置内容相同，但运行状态未确认。已保留现有配置，请检查服务。',
    storage: '配置保存失败，请检查路由器存储。',
    start: '启动或保存失败，请重新读取运行状态。',
    restore: '后端报告未能恢复原服务，请用 SSH 核对。',
    failed: '路由器未确认操作。',
    timeout: '等待超时，操作结果未知。请重新读取，不要立刻重试。',
    network: '连接中断，操作结果未知。请重新读取。',
    malformed: '接口返回格式不符，未确认结果。',
    mismatch: '读回结果与所选内容不一致。'
  });
  const own = (obj, key) => Object.prototype.hasOwnProperty.call(obj, key);
  const object = v => v !== null && typeof v === 'object' && !Array.isArray(v);
  const fail = code => Object.assign(new Error(errors[code] || errors.failed), { code });
  const modeName = value => typeof value === 'string' && own(labels, value) ? value : null;
  const validName = value => typeof value === 'string' && value.length > 0 &&
    value !== '.' && value !== '..' && !/[\x00-\x1f\x7f]/.test(value) &&
    new TextEncoder().encode(value).length <= 1024;

  function validUrl(url) {
    if (typeof url !== 'string' || !url.startsWith('https://') ||
        /[\s"\\]/.test(url) || new TextEncoder().encode(url).length > 4095) return false;
    try { const v=new URL(url);return !!v.hostname && !v.username && !v.password && !url.includes('#'); } catch (_) { return false; }
  }
  const version = v => typeof v === 'string' && /^[\p{L}\p{N}._+ -]{1,100}$/u.test(v) ? v : null;

  function bodyFor(op, item) {
    if (!own(routes, op)) throw fail('invalid');
    if (['select','measure','pin','unpin'].includes(op)) {
      if (!object(item) || !validName(item.group) || !validName(item.node)) throw fail('invalid');
      return item.group + '\n' + item.node + '\n';
    }
    if (op === 'set-mode') {
      if (!modeName(item)) throw fail('invalid');
      return item + '\n';
    }
    if (op === 'service') {
      if (!['start','stop','restart','stock','delete'].includes(item)) throw fail('invalid');
      return item + '\n';
    }
    if (op === 'upload-config') {
      if (typeof item!=='string' || !item || new TextEncoder().encode(item).length>262144) throw fail('invalid');
      return item;
    }
    if (op === 'set-subscription') {
      if (!validUrl(item)) throw fail('invalid');
      return item + '\n';
    }
    if (item !== undefined) throw fail('invalid');
    return '';
  }

  function normalize(op, data) {
    if (!object(data)) throw fail('malformed');
    switch (op) {
      case 'info':
        return data;
      case 'pin':
      case 'unpin':
        if (data.result !== op) throw fail('malformed');
        return op;
      case 'overview': {
        const status = normalize('status',data.status);
        status.uptime = Number.isSafeInteger(data.status.uptime) ? data.status.uptime : null;
        status.panelVersion = PANEL_VERSION;
        status.unavailable = data.status.unavailable === true;
        if (!object(data.pins) || !object(data.delays)) throw fail('malformed');
        const pins = new Map(Object.entries(data.pins));
        for (const [g,n] of pins) if (!validName(g) || !validName(n)) throw fail('malformed');
        return {status,groups:normalize('groups',data),pins,delays:data.delays};
      }
      case 'groups': {
        if (!Array.isArray(data.groups)) throw fail('malformed');
        const seen = new Set();
        return data.groups.map(g => {
          if (!object(g) || !validName(g.name) || seen.has(g.name) ||
              !Array.isArray(g.choices) || g.choices.length === 0 ||
              !g.choices.every(validName)) throw fail('malformed');
          seen.add(g.name);
          const choices = [...new Set(g.choices)];
          const kinds = Object.create(null);
          if (object(g.kinds)) {
            for (const name of choices) {
              if (own(g.kinds, name) && choiceKinds.has(g.kinds[name])) kinds[name] = g.kinds[name];
            }
          }
          return { name: g.name, now: validName(g.now) ? g.now : null, choices, kinds };
        });
      }
      case 'status': {
        if (typeof data.running !== 'boolean' || !['', 'a', 'b', 'c'].includes(data.slot) ||
            typeof data.can_rollback !== 'boolean') throw fail('malformed');
        return {
          running: data.running, slot: data.slot, rollback: data.can_rollback,
          applied: Number.isSafeInteger(data.applied_at) && data.applied_at > 0 &&
            data.applied_at <= 253402214400 ? data.applied_at : null,
          mode: modeName(data.mode), panelVersion: version(data.version),
          coreVersion: version(data.core_version)
        };
      }
      case 'mode':
      case 'set-mode':
        if (!modeName(data.mode)) throw fail('malformed');
        return data.mode;
      case 'core-version':
        if (!version(data.version)) throw fail('malformed');
        return version(data.version);
      case 'core-check': {
        const { current, channel, official, status } = data;
        const unread = current === '' && channel === 'unknown' && official === null && status === 'unavailable';
        const knownUpdate = channel === 'stable' ||
          (channel === 'alpha' && typeof official === 'string' && /^alpha-[a-f0-9]{7}$/.test(official));
        if ((!version(current) && !unread) || !['stable','alpha','unknown'].includes(channel) ||
            (official !== null && !version(official)) || typeof status !== 'string' || !own(coreMessages,status) ||
            (status === 'update_available' && (!knownUpdate || !official || current === official)))
          throw fail('malformed');
        return { current, channel, official, status };
      }
      case 'rules': {
        if (!Array.isArray(data.rules)) throw fail('malformed');
        const seen = new Set();
        return data.rules.map(rule => {
          if (!object(rule) || !validName(rule.name) || seen.has(rule.name) ||
              typeof rule.updatedAt !== 'string' || !/^[0-9T:+.Z-]{1,48}$/.test(rule.updatedAt) ||
              !Number.isSafeInteger(rule.ruleCount) || rule.ruleCount < 0 ||
              typeof rule.updatable !== 'boolean') throw fail('malformed');
          seen.add(rule.name);
          return { name:rule.name, updatedAt:rule.updatedAt, ruleCount:rule.ruleCount, updatable:rule.updatable };
        });
      }
      case 'update-rules': {
        const seen = new Set();
        const result = {};
        for (const kind of Object.keys(ruleOutcomes)) {
          if (!Array.isArray(data[kind])) throw fail('malformed');
          result[kind] = data[kind].map(name => {
            if (!validName(name) || seen.has(name)) throw fail('malformed');
            seen.add(name);
            return name;
          });
        }
        if (data.skipReasons !== undefined) {
          if (!Array.isArray(data.skipReasons) || data.skipReasons.length!==result.skipped.length ||
              !data.skipReasons.every(reason=>['unsupported','budget','blocked'].includes(reason))) throw fail('malformed');
          result.skipReasons=data.skipReasons;
        }
        return result;
      }
      case 'measure':
        if (!Number.isInteger(data.delay) || data.delay < 1 || data.delay > 60000) throw fail('malformed');
        return data.delay;
      case 'select':
        if (!['selected','selected_not_saved'].includes(data.result)) throw fail('malformed');
        return data.result;
      case 'service':
        if (!['started','stopped','restarted','queued'].includes(data.result)) throw fail('malformed');
        return data.result;
      case 'subscription':
      case 'update-subscription':
        if(!Number.isSafeInteger(data.count) || data.count<1 || typeof data.updatedAt!=='string') throw fail('malformed');
        return {count:data.count,updatedAt:data.updatedAt};
      case 'config-info':
        if(!Number.isSafeInteger(data.bytes) || !Number.isSafeInteger(data.applied)) throw fail('malformed');
        return data;
      case 'download-config':
        if(typeof data.template!=='string'||!data.template.includes('__FLEET_URL__')) throw fail('malformed');
        return data.template;
      case 'upload-config':
      case 'set-subscription':
        if (!['applied', 'unchanged'].includes(data.result)) throw fail('malformed');
        return data.result;
      default: throw fail('invalid');
    }
  }

  function createApi(fetchFn, options = {}) {
    const deadline = options.deadline || (op => routes[op]);
    return async (op, item) => {
      const body = bodyFor(op, item);
      const cancel = new AbortController();
      async function request() {
        const response = await fetchFn(endpoint + op, {
          method: 'POST', headers: { 'Content-Type': 'application/x-shellcrash' },
          body, credentials: 'omit', cache: 'no-store', redirect: 'error',
          mode: 'same-origin', signal: cancel.signal
        });
        let data;
        try { data = await response.json(); }
        catch (_) {
          if (response.status === 403) throw fail('forbidden');
          throw fail('malformed');
        }
        if (!response.ok || (object(data) && own(data, 'error'))) {
          const code = object(data) && typeof data.error === 'string' && own(errors, data.error) ? data.error :
            response.status === 403 ? 'forbidden' : 'failed';
          throw fail(code);
        }
        return normalize(op, data);
      }
      // Enforce the deadline even if Safari leaves fetch or JSON body pending
      // after cancellation. Abort is still requested; never retry a write here.
      let timer;
      const timeout = new Promise((_, reject) => {
        timer = setTimeout(() => {
          reject(fail('timeout'));
          cancel.abort();
        }, deadline(op));
      });
      try { return await Promise.race([request(), timeout]); }
      catch (err) {
        if (err && err.code && own(errors, err.code)) throw err;
        throw fail('network');
      } finally { clearTimeout(timer); }
    };
  }

  function readError(op, err) {
    const subject = {
      status:'运行状态', groups:'策略组', rules:'规则集状态', 'core-check':'官方版本'
    }[op];
    const retry = op === 'rules' ? '请稍后从设置重读。' :
      op === 'core-check' ? '请稍后手动检查。' : '请点右上角「刷新」重读。';
    switch (err && err.code) {
      case 'timeout': return '读取' + subject + '超时。' + retry;
      case 'network': return '未能连接面板接口，没读到' + subject + '。' + retry;
      case 'malformed': return '面板接口返回异常，没读到' + subject + '。' + retry;
      case 'forbidden': return errors.forbidden;
      default: return '暂时读不到' + subject + '。' + retry;
    }
  }

  async function applyMode(api, requested) {
    if (!modeName(requested)) throw fail('invalid');
    let failure = null;
    try { if (await api('set-mode', requested) === requested) return requested; } catch (err) { failure = err; }
    let observed;
    try { observed = await api('mode'); }
    catch (readError) {
      const err = failure || readError;
      err.observedMode = null;
      throw err;
    }
    if (observed !== requested) {
      const err = failure || fail('mismatch');
      err.observedMode = observed;
      throw err;
    }
    return observed;
  }

  function choiceKind(group, name, knownGroups) {
    if (builtInActions.has(name)) return 'action';
    if (knownGroups.has(name)) return 'group';
    if (group.kinds && own(group.kinds, name) && choiceKinds.has(group.kinds[name]))
      return group.kinds[name];
    // Older CGI did not classify choices. Keep choices in the group picker
    // but never guess a physical node for the shared pool or latency probe.
    return 'unknown';
  }

  function poolFor(groups, target) {
    const pool = new Map();
    const knownGroups = new Set(groups.map(g => g.name));
    const included = target == null ? groups : groups.filter(g => g.name === target);
    for (const g of included) {
      for (const name of g.choices) {
        if (choiceKind(g, name, knownGroups) !== 'node') continue;
        if (!pool.has(name)) pool.set(name, { name, groups: [], using: [] });
        const node = pool.get(name);
        node.groups.push(g.name);
        if (g.now === name) node.using.push(g.name);
      }
    }
    return [...pool.values()];
  }

  async function measurePool(api, nodes, step = () => {}) {
    // A slow probe cannot stop the other workers from sharing their results.
    const seen = new Set();
    const jobs = [];
    for (const node of nodes) {
      const group = node.using[0] || node.groups[0];
      if (!group || seen.has(node.name)) continue;
      seen.add(node.name);
      jobs.push({ group, node: node.name });
    }
    let next = 0;
    let passed = 0;
    async function worker() {
      while (next < jobs.length) {
        const item = jobs[next++];
        step(item.node, { waiting: true });
        let delay = null;
        let error = null;
        try { delay = await api('measure', item); passed++; }
        catch (err) { error = err?.code || 'network'; }
        step(item.node, { delay, error });
      }
    }
    await Promise.all(Array.from({ length: Math.min(3, jobs.length) }, worker));
    return { total: jobs.length, passed };
  }

  function bootFailure(doc, win, message) {
    const host = doc.body;
    if (!host || doc.getElementById('panel-boot-error')) return;
    const region = doc.createElement('div');
    region.id = 'panel-boot-error';
    region.setAttribute('role', 'alert');
    const text = doc.createElement('p');
    text.textContent = message;
    const retry = doc.createElement('button');
    retry.type = 'button';
    retry.textContent = '刷新页面';
    retry.onclick = () => win.location.reload();
    region.appendChild(text);
    region.appendChild(retry);
    host.insertBefore(region, host.firstChild);
  }

  function init(doc, win, apiOptions = {}) {
    // Keep CGI use and even the refresh control restricted to a top-level page.
    if (win.top !== win.self) return null;
    const $ = id => doc.getElementById(id);
    const required = [
      'overview','manage','groups',
      'actual-mode','mode-hint','sync-time','dialog','sheet-title','sheet-note',
      'sheet-content','sheet-actions','close','toast','reload','run-state','panel-error'
    ];
    const meta = doc.querySelector('meta[name="shellcrash-panel-version"]');
    if (!doc.documentElement || !meta || meta.getAttribute('content') !== PANEL_VERSION ||
        required.some(id => !$(id))) {
      bootFailure(doc, win, '面板页面与脚本版本不一致或页面未载完整，尚未连接路由器。请刷新页面。');
      return null;
    }
    if (typeof win.fetch !== 'function' || typeof AbortController !== 'function' ||
        typeof TextEncoder !== 'function' || typeof $('groups').replaceChildren !== 'function' ||
        typeof Promise.allSettled !== 'function') {
      bootFailure(doc, win, '当前浏览器缺少面板所需功能，尚未连接路由器。请换新版 Safari 或其他新版浏览器。');
      return null;
    }
    const api = createApi(win.fetch.bind(win), apiOptions);
    const modes = [...doc.querySelectorAll('[data-mode]')];
    const tabs = [...doc.querySelectorAll('[data-tab]')];
    const actions = [...doc.querySelectorAll('[data-action]')];
    const dialog = $('dialog');
    let status = null, groups = [], tab = 'overview';
    let measuring = false, generation = 0;
    let currentMode = null, modeWritable = false, groupReady = false, busy = false, timer;
    let readIssue = null;
    const results = new Map();
    let pins = new Map(), picker = null, openedAt = 0;
    const rows = new Map(), pickerLabels = new Map();
    const toggle=$('theme');
    if(toggle){
      const system=win.matchMedia('(prefers-color-scheme: dark)');
      let manual;
      try { manual=win.localStorage.getItem('laobai-theme'); } catch {}
      function theme(dark){
 doc.documentElement.dataset.theme=dark?'dark':'light';
 toggle.innerHTML=dark?'<svg class="i" viewBox="0 0 24 24"><circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5"/></svg>':'<svg class="i" viewBox="0 0 24 24"><path d="M21 13a9 9 0 1 1-10-10A8 8 0 0 0 21 13Z"/></svg>';
}

      const follow=()=>theme(manual==='dark'||(manual!=='light'&&system.matches));
      follow();
      system.addEventListener?.('change',follow);
      toggle.onclick=()=>{
        manual=doc.documentElement.dataset.theme==='dark'?'light':'dark';
        follow();
        try { win.localStorage.setItem('laobai-theme',manual); } catch {}
      };
    }
    function duration() {
      if (!status?.running || status.uptime == null) return '';
      const m = Math.floor((status.uptime + (Date.now()-openedAt)/1000)/60);
      return '已运行 '+(m>=1440 ? Math.floor(m/1440)+' 天 ' : '') +
        (Math.floor(m/60)%24 ? Math.floor(m/60)%24+' 小时 ' : '') + m%60+' 分钟';
    }

    function el(type, css, str) {
      const n = doc.createElement(type);
      if (css) n.className = css;
      if (str !== undefined) n.textContent = str;
      return n;
    }
    function button(css, title, handler) {
      const b = el('button', css, title);
      b.type = 'button';
      b.onclick = handler;
      return b;
    }
    function icon(name, extra = '') {
      const ns = 'http://www.w3.org/2000/svg';
      const svg = doc.createElementNS(ns, 'svg');
      svg.setAttribute('class', 'i' + (extra ? ' ' + extra : ''));
      svg.setAttribute('aria-hidden', 'true');
      const use = doc.createElementNS(ns, 'use');
      use.setAttribute('href', '#ico-' + name);
      svg.append(use);
      return svg;
    }
    function set(id, value) { if ($(id)) $(id).textContent = value; }
    function note(message, bad = false, persist = false) {
      clearTimeout(timer);
      set('toast', message);
      $('toast').hidden = !message;
      const alert = bad ? message : readIssue;
      set('panel-error', alert || '');
      $('panel-error').hidden = !alert;
      if (!persist && !bad && message) timer =
        (win.setTimeout || setTimeout)(() => $('toast').hidden = true, 1850);
    }
    const fmtTime = n => n ? new Date(n * 1000).toLocaleString('zh-CN', { hour12: false }) : '暂无记录';
    function visibleGroups() {
      // Unknown mode is not an assumption of rule mode: show what the API returned.
      return groups.filter(g => g.name !== 'GLOBAL' || currentMode == null || currentMode === 'global');
    }
    function delayText(v) {
      return v?.waiting ? '测试中…' : v?.error ? '未测得' : v?.delay != null ? v.delay + ' ms' : '';
    }
    function recordDelay(name, value) {
      if (value?.delay) value.time = Math.floor(Date.now()/1000);
      else {
        const prior=results.get(name);
        if (prior?.time) value={...value,time:prior.time,delay:prior.delay};
      }
      results.set(name,value);
      for (const g of groups) if (g.now===name && rows.has(g.name))
        rows.get(g.name).delay.textContent = delayText(value);
      if (pickerLabels.has(name)) pickerLabels.get(name).textContent = delayText(value);
      updateTime();
    }
    // One local deadline for the next visible result. No polling or network I/O.
    let expiryTimer;
    function updateTime() {
      if (expiryTimer != null) (win.clearTimeout || clearTimeout)(expiryTimer);
      expiryTimer=undefined;
      if (doc.hidden) return;
      const now=Date.now();
      let next=Infinity, latest=0;
      function mark(label,name) {
        const time=results.get(name)?.time;
        const remaining=time ? (time+1800)*1000-now : Infinity;
        label.classList.toggle('stale',remaining<=0);
        if (remaining>0 && remaining<=1800000) next=Math.min(next,remaining);
      }
      for(const g of groups) {
        const row=rows.get(g.name);
        if(row) mark(row.delay,g.now);
      }
      if(picker) {
        for(const [name,label] of pickerLabels) {
          mark(label,name);
          latest=Math.max(latest,results.get(name)?.time||0);
        }
        set('measured-at',latest?'最近测速 '+new Date(latest*1000).toLocaleTimeString('zh-CN',{hour:'2-digit',minute:'2-digit',hour12:false}):'尚未测速');
      }
      if (next!==Infinity) expiryTimer=win.setTimeout(updateTime,next);
    }
    doc.addEventListener('visibilitychange',updateTime);
    function empty(list, text) {
      const item = el('li');
      item.append(el('p', 'hint', text));
      list.append(item);
    }
    function updateRow(g) {
      const r=rows.get(g.name);
      if (!r) return;
      r.current.textContent=g.now || '未报告';
      if (pins.has(g.name)) r.lock.removeAttribute('hidden'); else r.lock.setAttribute('hidden','');
      r.delay.textContent=delayText(results.get(g.now));
      if (pins.has(g.name) && pins.get(g.name)!==g.now) r.delay.textContent=g.choices.includes(pins.get(g.name))?'锁定异常':'锁定失效';
    }
    function render() {
      $('run-state').setAttribute('data-live',String(status?.running === true));
      set('run-state', status ? (status.running ? (groupReady ? '运行中' : '状态待确认') : '内核未运行') : '运行状态未确认');
      $('actual-mode').textContent = currentMode ? labels[currentMode] : '模式未知';
      $('mode-hint').textContent = modeWritable ? '' :
        (currentMode ? '当前接口不支持在面板切换模式。' : '当前接口未报告运行模式，不能在面板切换。');
      for (const b of modes) {
        b.classList.remove('muted'); b.disabled = busy || !modeWritable || !modeName(b.dataset.mode);
        b.setAttribute('aria-pressed', String(currentMode !== null && b.dataset.mode === currentMode));
      }

      const shown = visibleGroups();
      set('uptime',duration());
      rows.clear();
      $('groups').replaceChildren();
      for (const g of shown) {
        const row=el('li'), b=button('row',undefined,()=>showGroupPicker(g.name));
        const label=el('span','group-label'), lock=icon('lock','lock');
        const title=g.name.replace(/^[^\p{L}\p{N}]+/u,'')||g.name;
        label.append(el('strong','',title));
        const current=el('span','current'), delay=el('span','latency');
        rows.set(g.name,{current,delay,lock});
        updateRow(g);
        b.setAttribute('aria-haspopup','dialog');
        b.disabled=busy || !groupReady;
        const locked=pins.has(g.name);
        const target=button('pinTarget',undefined,()=>{
          if(locked) return unlock(g.name,pins.get(g.name));
          if(currentMode!=='rule') return note('请先切换到分流模式');
          if(choiceKind(g,g.now,new Set(groups.map(item=>item.name)))!=='node') return note('请先选择具体节点');
          pinChange('pin',g.name,g.now);
        });
        target.disabled=b.disabled || g.name==='GLOBAL';
        target.setAttribute('aria-pressed',String(locked));
        target.title=(locked?'解锁':'锁定')+g.name+' · '+g.now;
        target.setAttribute('aria-label',target.title);
        const badge=el('span','badge'),stack=el('span','stack');
        const idx=['默认','AI','流媒体','Telegram','游戏'].indexOf(title);
        badge.append(icon('g'+Math.max(idx,0)));
        stack.append(label,current);
        badge.append(lock);
        target.append(badge);
        rows.get(g.name).badge=badge;
        b.append(stack,delay,icon('chev','chev'));
        row.append(target,b);
        $('groups').append(row);
      }
      updateTime();
      if (!shown.length) empty($('groups'),groupReady ? '没有可用策略组' : '暂未读取策略组');
      const protectedMode=pins.size>0;
      if (protectedMode && groupReady) {
        set('mode-hint',currentMode==='rule' ? '已锁定 '+pins.size+' 组 · 解锁后可更改模式' : '锁定异常，请恢复分流模式');
        for (const b of modes) if (b.dataset.mode!=='rule') b.classList.add('muted');
      }
      const missing=groupReady ? [...pins].filter(([name])=>!shown.some(g=>g.name===name)) : [];
      for (const [name,node] of missing) {
        const row=el('li');
        row.append(button('row','解锁缺失组 · '+name,()=>unlock(name,node)));
        $('groups').append(row);
      }
      for (const b of actions) {
        switch (b.dataset.action) {
          case 'config': b.disabled=busy; break;
          case 'update-subscription':
          case 'update-rules':
          case 'rules': b.disabled = busy || status?.running !== true; break;
          case 'core': b.disabled = busy; break;
          case 'return-stock': b.disabled=busy || !status; break;
          case 'delete-config':
          case 'svc-start': b.disabled = busy || status?.running !== false; break;
          case 'svc-restart':
          case 'svc-stop': b.disabled = busy || status?.running !== true; break;
        }
      }
      for (const b of tabs) b.disabled=busy;
      if ($('reload')) $('reload').disabled = busy;
      if ($('subscription-url')) $('subscription-url').disabled = busy || !status?.running;
      if ($('subscription-apply')) $('subscription-apply').disabled = busy || !status?.running;
    }
    const wide = win.matchMedia?.('(min-width: 720px)');
    function layout() {
      for (const x of ['overview','manage']) $(x).hidden = !wide?.matches && x !== tab;
      if ($('manage').hidden) $('subscription-url').value='';
    }
    function navigate(to) {
      if (!['overview','manage'].includes(to)) return;
      tab = to;
      layout();
      for (const b of tabs) {
        if (b.dataset.tab === tab) b.setAttribute('aria-current','page');
        else b.removeAttribute('aria-current');
      }
      if (tab==='manage' && !busy) loadInfo();
      else set('uptime',duration());
      win.scrollTo?.(0,0);
    }
    // iOS can pass a drag at either end of a modal to the page underneath.
    let page = null, touchY = null;
    function lockPage() {
      if (page) return;
      const x = win.scrollX || 0, y = Math.max(0, win.scrollY || 0);
      page = {x, y, top:doc.body.style.top};
      doc.body.style.top = -y + 'px';
      doc.documentElement.setAttribute('data-sheet-open','');
    }
    function releaseSheet() {
      // Native close is queued and may arrive after another sheet opens.
      if (dialog.open || !page) return;
      const {x,y,top} = page;
      page = touchY = picker = null;
      pickerLabels.clear();
      $('sheet-content').replaceChildren();
      $('sheet-actions').replaceChildren();
      doc.documentElement.removeAttribute('data-sheet-open');
      doc.body.style.top = top;
      win.scrollTo(x,y);
    }
    dialog.addEventListener('touchstart', e => {
      touchY = e.touches.length === 1 ? e.touches[0].clientY : null;
    }, {passive:true});
    dialog.addEventListener('touchmove', e => {
      if (touchY === null || e.touches.length !== 1) return;
      const y = e.touches[0].clientY, dy = y - touchY;
      touchY = y;
      const scroller=$('sheet-content');
      const end=scroller.scrollHeight-scroller.clientHeight;
      if (e.cancelable && (!scroller.contains(e.target) || end <= 0 ||
          (dy > 0 && scroller.scrollTop <= 0) || (dy < 0 && scroller.scrollTop >= end - 1))) {
        e.preventDefault();
      }
    }, {passive:false});
    function sheet(title, text, content = [], controls = []) {
      picker=null; pickerLabels.clear();
      set('sheet-title', title);
      set('sheet-note', text);
      $('sheet-content').replaceChildren(...content);
      $('sheet-actions').replaceChildren(...controls);
      if (!dialog.open) {
        lockPage();
        try { dialog.showModal(); }
        catch {
          releaseSheet();
          note('当前浏览器无法打开确认窗口，未执行操作。', true);
          return;
        }
      }
      $('sheet-content').scrollTop = 0;
    }
    function closeSheet() {
      dialog.close();
      releaseSheet();
    }
    dialog.addEventListener('close', releaseSheet);
    dialog.addEventListener('click',e=>{
      if(e.target!==dialog||busy)return;
      const box=dialog.getBoundingClientRect();
      if(e.clientY<box.top||e.clientY>box.bottom||e.clientX<box.left||e.clientX>box.right)closeSheet();
    });
    function confirm(title, text, message, fn) {
      const yes = button('button primary', message, () => { closeSheet(); fn(); });
      yes.id = 'yes';
      sheet(title, text, [], [button('button','取消', () => closeSheet()), yes]);
    }
    async function reload() {
      groupReady = false;
      let issue = null;
      try {
        const data=await api('overview');
        status=data.status; groups=data.groups; pins=data.pins;
        openedAt=Date.now();
        groupReady=status.running && !status.unavailable;
        if (status.unavailable) issue=readError('groups',{});
        currentMode=status.mode;
        modeWritable=groupReady && Boolean(currentMode);
        if (!measuring) {
          results.clear();
          for (const [n,v] of Object.entries(data.delays)) {
            if (Number.isInteger(v?.delay) && Number.isSafeInteger(v.time)) results.set(n,v);
          }
        }
      } catch (err) {
        status=null; groups=[]; currentMode=null; modeWritable=false;
        issue=readError('status',err);
      }
      readIssue = issue;
      return issue;
    }
    async function task(title, work) {
      if (busy) return;
      busy = true;
      render();
      note(title, false, true);
      try { await work(); }
      catch (err) { note(errors[err?.code] || errors.failed, true); }
      finally { busy = false; render(); }
    }
    function unlock(name,node) {
      sheet('解除锁定？',name+' · '+node,[],[button('button','取消',closeSheet),button('button primary','确认解锁',()=>{closeSheet();pinChange('unpin',name,node);})]);
    }
    function pinChange(op,group,node) {
      return task('正在保存…',async()=>{
        try {
          await api(op,{group,node});
          if (op==='pin') pins.set(group,node); else pins.delete(group);
          note(op==='pin' ? '已锁定 '+node : '已解锁 '+group);
        } catch {
          await reload();
          note('未确认锁定状态，请核对当前节点及分流模式。',true);
        }
      }).then(()=>rows.get(group)?.badge.classList.add("pinFlash"));
    }
    function showGroupPicker(name,issue='') {
      if (busy || !groupReady) return;
      const group=groups.find(g=>g.name===name);
      if (!group) return;
      const locked=pins.has(name), stale=locked && !group.choices.includes(pins.get(name)), known=new Set(groups.map(g=>g.name));
      const list=el('ul','list'), labels=new Map();
      const measure=button('button',measuring?'测速中…':'测延迟',()=>measureAll());
      measure.disabled=measuring || !poolFor(groups,name).length;
      const controls=[measure];
      const stamp=el('span');
      stamp.id='measured-at';
      const options=group.choices.filter(n=>n!==group.now);
      if (group.choices.includes(group.now)) options.unshift(group.now);
      for (const node of options) {
        const current=node===group.now, kind=choiceKind(group,node,known);
        const row=el('li'), pick=button('row',undefined,async()=>{
          if (busy || (locked && !stale && !current) || !dialog.open || !groupReady) return;
          if (current && !stale) { closeSheet(); return; }
          busy=true;
          for (const b of controls) b.disabled=true;
          set('sheet-note','正在切换至 '+node+'…');
          try {
            if(stale) {
              await api('unpin',{group:name,node:pins.get(name)});
              pins.delete(name);
            }
            const r=await api('select',{group:name,node});
            group.now=node;
            updateRow(group);updateTime();
            const target=rows.get(name)?.badge.parentElement;
            if(target){target.title='锁定'+name+' · '+node;target.setAttribute('aria-label',target.title);}
            closeSheet();
            const unsaved=r==='selected_not_saved';
            note(unsaved?'已切换，但未保存到重启后的选择。':name+' · '+node,unsaved);
          } catch (err) {
            const issue=errors[err.code] || errors.failed;
            await reload();
            busy=false;
            render();
            if (groups.some(g=>g.name===name)) showGroupPicker(name,pins.has(name)?'本组已锁定，请先解锁。':issue);
            else set('sheet-note',issue+' 请关闭后刷新。');
          } finally {
            busy=false;
            if(stale) render();
          }
        });
        const info=el('span','nodeinfo');
        const [city,...parts]=node.split('-');
        if(city && parts.length && parts.join('-')) {
          info.append(el('strong','',city),el('span','detail',parts.join('-')));
          pick.setAttribute('aria-label',node);
          pick.append(info);
        } else pick.append(el('strong','',node));
        if (current) {
          pick.classList.add('selected'); pick.setAttribute('aria-current','true');
          pick.append(el('span','check','✓'));
        }
        const detail=el('span','value',kind==='node'?delayText(results.get(node)):
          ({group:'跟随策略组',action:'内置动作',unknown:'类别未确认'}[kind]));
        if (kind==='node') labels.set(node,detail);
        pick.append(detail);
        pick.disabled=locked && !stale && !current;
        row.append(pick); list.append(row);
      }
      sheet(name,issue || (stale?'锁定节点已移除，改选后解除旧锁定':locked?'固定出口 · '+pins.get(name):'选择节点'),[list],[stamp,measure]);
      picker={name,measure};
      for (const [n,label] of labels) pickerLabels.set(n,label);
      updateTime();
    }
    async function measureAll() {
      if (busy || measuring || !groupReady) return;
      measuring=true;
      const epoch=generation, nodes=poolFor(groups,picker.name);
      if (picker) {picker.measure.disabled=true;picker.measure.textContent='测速中…';}
      try {
        const measured=await measurePool((op,item)=>{
          if (epoch!==generation) throw fail('invalid');
          return api(op,item);
        },nodes,(name,value)=>{ if(epoch===generation) recordDelay(name,value); });
        if (!busy && !dialog.open && tab==='overview' && epoch===generation)
          note('已测 '+measured.total+' 个节点，'+measured.passed+' 个返回延迟。');
      } finally {
        measuring=false;
        if (picker) {picker.measure.disabled=busy || !poolFor(groups,picker.name).length;picker.measure.textContent='测延迟';}
      }
    }
    for (const b of tabs) b.onclick=()=>navigate(b.dataset.tab);
    for (const b of modes) b.onclick=()=>{
      const wanted=modeName(b.dataset.mode);
      if (busy || !modeWritable || b.disabled || !wanted || wanted===currentMode) return;
      if(pins.size && wanted!=='rule') {

        sheet('分流模式已锁定','先解除 '+[...pins.keys()].join('、')+' 的节点锁定。点击首页对应的策略组图标即可解锁。',[],[button('button primary','知道了',closeSheet)]);return;
      }
      return task('正在切换…',async()=>{
        try { currentMode=await applyMode(api,wanted); }
        catch (err) { await reload(); throw err; }
        note('已切换到'+labels[currentMode]);
      });
    };
    async function loadInfo() {
      set('version', 'v' + PANEL_VERSION.replace(/-permanent-preview$/, ''));
      if ($('version')) $('version').title = meta.getAttribute('data-revision') || '';
      set('duration',duration());
      await api('core-version').then(v=>set('core-note',v)).catch(()=>set('core-note','暂不可用'));
      await localInfo();
      readRules().catch(()=>set('rules-time','暂不可用'));
      try {
        const info=await api('info');
        set('memory',info.rss ? (info.rss/1024).toFixed(1)+' MiB':'未读取');
        const reasons={controller:'控制器无响应',dns:'DNS 监听缺失'};
        const outcomes={restarting:'正在重启',recovered:'已恢复',fallback:'尝试回退原版'};
        set('health',info.time ? fmtTime(info.time)+' · '+reasons[info.reason]+' · '+outcomes[info.outcome]:'本次接管暂无记录');
      } catch { set('health','暂不可用'); }
    }
    function checkCore() {
      return task('正在查询官方版本…', async () => {
        sheet('Mihomo 内核', '正在核对官方版本。只查询，不升级。');
        try {
          const info = await api('core-check');
          if (info.current) set('core-note', '当前 ' + info.current +
            (info.status === 'update_available' ? ' · 已确认有新版' : ' · 可检查新版'));
          const lines = [
            '当前版本：' + (info.current || '未读到'),
            '官方版本：' + (info.official || '未读到'),
            info.channel === 'alpha' && info.status === 'update_available' ?
              '官方 Alpha 提交较新（仅查看）' : coreMessages[info.status]
          ];
          sheet('Mihomo 内核', '只查询，不下载内核、不升级。',
            lines.map(line=>el('p','detail',line)));
          note('');
        } catch (err) {
          const issue = readError('core-check', err);
          sheet('Mihomo 内核', issue);
          note(issue,true);
        }
      });
    }
    let pendingRules=null;
    async function readRules() {
      if (!pendingRules) pendingRules=api('rules').finally(()=>{ pendingRules=null; });
      const rules = await pendingRules;
      const latest=rules.reduce((max,r)=>Math.max(max,Date.parse(r.updatedAt)||0),0);
      set('rules-time', rules.length+' 个规则集'+(latest ? ' · 最近更新 '+fmtTime(latest/1000) : ''));
      return rules;
    }
    function ruleDetails(rules) {
      if (!rules.length) return [el('p','detail','当前没有报告规则集。')];
      const list = el('ul','list');
      for (const rule of rules) {
        const updatedAt = /^\d{4}-\d\d-\d\dT/.test(rule.updatedAt) ? Date.parse(rule.updatedAt) / 1000 : 0;
        const row = el('li');
        const title = el('p','');
        title.append(el('strong','',rule.name));
        row.append(title, el('p','detail',rule.ruleCount + ' 条规则 · ' +
          (rule.updatable ? '可独立更新' : '非 HTTP 来源，无需拉取') + ' · 更新时间：' +
          fmtTime(Number.isFinite(updatedAt) && updatedAt > 0 ? updatedAt : null)));
        list.append(row);
      }
      return [list];
    }
    function showRules() {
      return task('正在读取规则集…', async () => {
        try {
          const rules = await readRules();
          const update = button('button primary','立即更新',() => {
            if (busy || !dialog.open) return;
            updateRules();
          });
          update.disabled = !rules.some(rule=>rule.updatable);
          sheet('规则集', '只刷新当前支持的规则，不替换本地配置，也不切换服务。', ruleDetails(rules), [update]);
          note('');
        } catch (err) {
          const issue = readError('rules', err);
          sheet('规则集', issue);
          note(issue,true);
        }
      });
    }
    function updateRules() {
      return task('正在更新规则集，请保持页面打开…', async () => {
        let result;
        try { result = await api('update-rules'); }
        catch (err) {
          const issue = errors[err?.code] || errors.failed;
          sheet('规则集更新结果', '没有确认这次更新的结果。请先读规则集状态，不要立即重试。',
            [el('p','detail',issue)]);
          note(issue,true);
          return;
        }
        const summary = Object.entries(ruleOutcomes).map(([key,label]) =>
          label + ' ' + result[key].length + ' 项');
        const details = Object.entries(ruleOutcomes).map(([key,label]) =>
          el('p','detail',label + ' ' + result[key].length + ' 项' +
            (result[key].length ? '：' + result[key].join('、') : '')));
        for (const [why,label] of Object.entries({
          unsupported:'非 HTTP 来源，无需拉取',budget:'剩余时间不足，下次优先更新',
          blocked:'前一项结果未确认，已暂停后续请求'
        })) {
          const names=result.skipped.filter((_,i)=>result.skipReasons?.[i]===why);
          if(names.length) details.push(el('p','detail',label+'：'+names.join('、')));
        }
        try {
          const rules = await readRules(); // Status read only, never reissue the update.
          details.push(...ruleDetails(rules));
        } catch (err) { details.push(el('p','detail',readError('rules',err))); }
        sheet('规则集更新结果', result.uncertain.length ? '有未确认的结果，不会自动重试。' :
          '只更新规则集，未替换本地配置。', details);
        note(summary.join('，') + '。',Boolean(result.failed.length || result.uncertain.length));
      });
    }
    let lastCount=null;
    function subscriptionLabel(feed) {
      lastCount=feed.count;
      const t=Date.parse(feed.updatedAt);
      set('fleet-time',feed.count+' 个节点 · '+(t>0 ? fmtTime(t/1000)+' 更新' : '更新时间未知'));
    }
    async function localInfo() {
      try { subscriptionLabel(await api('subscription')); }
      catch { lastCount=null; set('fleet-time','暂未读取节点信息'); }
      try {
        const meta=await api('config-info');
        set('sync-time',fmtTime(meta.applied)+' · '+Math.ceil(meta.bytes/1024)+' KB');
      } catch { set('sync-time','暂未读取本地配置'); }
    }
    function updateFeed() {
      if (measuring) return note('请等测速完成后再更新。');
      return task('正在更新节点订阅…',async()=>{
        const prior=lastCount;
        let feed,problem;
        generation++;
        try { feed=await api('update-subscription'); }
        catch (e) { problem=errors[e.code]||errors.failed; }
        results.clear();
        const issue=await reload();
        if (feed) subscriptionLabel(feed);
        if (problem || issue) return note(problem || issue,true);
        const change=prior===null ? 0 : feed.count-prior;
        note('订阅已更新，'+(change>0?'新增 '+change+' 个，':change<0?'减少 '+(-change)+' 个，':'')+'共 '+feed.count+' 个节点');
      });
    }
    function replaceLocal(op,item) {
      return task('正在校验并应用，请保持页面打开…',async()=>{
        generation++;
        let result,problem;
        try { result=await api(op,item); }
        catch (e) { problem=errors[e.code]||errors.failed; }
        results.clear();
        const issue=await reload();
        if (!$('manage').hidden && !issue) loadInfo();
        if (problem || issue) return note(problem || issue,true);
        note(result==='unchanged'?'内容未变，无需重启。':op==='set-subscription'?'订阅地址已替换。':'本地配置已应用。');
      });
    }
    function configSheet() {
      const upload=button('button primary','上传替换',()=>{ closeSheet(); $('upload-file').click(); });
      upload.disabled=!status?.running;
      const save=button('button','下载模板',()=>{
        closeSheet();
        task('正在导出…',async()=>{
          const text=await api('download-config');
          const link=doc.createElement('a');
          link.href=URL.createObjectURL(new Blob([text],{type:'application/yaml'}));
          link.download='LAOBAI-HOME.yaml';
          doc.body.append(link);link.click();link.remove();
          win.setTimeout(()=>URL.revokeObjectURL(link.href),30000);
          note('已生成配置模板。');
        });
      });
      sheet('Mihomo 配置','请先下载模板再修改，保留订阅和密钥占位符。支持 UTF-8 YAML，最大 256 KiB。',[],[save,upload]);
    }
    if ($('upload-file')) $('upload-file').onchange=async e=>{
      const file=e.target.files[0];e.target.value='';
      if (!file || busy) return;
      if (!/\.ya?ml$/i.test(file.name) || !file.size || file.size>262144) return note('请选择不超过 256 KiB 的 YAML 文件。',true);
      try {
        const text=new TextDecoder('utf-8',{fatal:true}).decode(await file.arrayBuffer());
        if(!busy && !dialog.open) confirm('替换本地配置？','校验通过后代理会短暂中断。启动失败将自动尝试恢复。','确认替换',()=>replaceLocal('upload-config',text));
      } catch { note('无法读取文件，请检查 UTF-8 编码。',true); }
    };
    function leaveManaged(remove) {
      const title=remove?'删除本地配置？':'恢复原版 ShellCrash？';
      const detail=remove?'请先下载配置模板。原版恢复成功后才删除当前模板，保留订阅和旧版数据。10 分钟内刷新本页可重新上传，超时需通过 SSH 恢复。':'代理会短暂中断。保留当前配置，关闭面板并取消开机接管。再次启用需要 SSH。';
      confirm(title,detail,remove?'删除并恢复原版':'恢复原版',async()=>{
        busy=true; render();
        try {
          if(await api('service',remove?'delete':'stock')!=='queued') throw fail('failed');
          sheet('已提交恢复请求',remove?'请稍后刷新，确认原版已恢复并进入临时上传页。':'原版接管后面板会关闭。请核实网络和实际运行状态。',[],[]);
        } catch {
          busy=false; render(); note('恢复结果未确认，请检查服务状态。',true);
        }
      });
    }
    function serviceAction(action) {
      const titles = {start:'正在启动服务…',stop:'正在停止服务…',restart:'正在重启服务…'};
      const done = {started:'服务已启动。',stopped:'代理服务已停止。',restarted:'服务已重启。'};
      return task(titles[action], async () => {
        generation++;
        let result = null, rejected = null;
        try { result = await api('service', action); } catch (err) { rejected = err; }
        results.clear();
        const wantRunning = action !== 'stop';
        const issue = await reload();
        if (!$('manage').hidden && !issue) loadInfo();
        if (rejected) note((errors[rejected.code] || errors.failed) + (issue ? ' 当前状态也未确认。' : ''), true);
        else if (issue || status?.running !== wantRunning || result !== (action==='stop'?'stopped':action+'ed') || (wantRunning && !groupReady))
          note('服务状态未确认，请稍后刷新。', true);
        else note(done[result]);
      });
    }
    for (const b of actions) b.onclick = () => {
      if (busy || b.disabled) return;
      switch (b.dataset.action) {
        case 'core': checkCore(); break;
        case 'rules': showRules(); break;
        case 'update-subscription': updateFeed(); break;
        case 'config': configSheet(); break;
        case 'update-rules': updateRules(); break;
        case 'return-stock': leaveManaged(false); break;
        case 'delete-config': leaveManaged(true); break;
        case 'svc-start': serviceAction('start'); break;
        case 'svc-stop': confirm('停止代理服务？','停止后固定出口保护将暂停。重启路由器会重新接管。','确认停止',() => serviceAction('stop')); break;
        case 'svc-restart': confirm('重启代理服务？','代理会断开几秒后恢复。','确认重启',() => serviceAction('restart')); break;
      }
    };
    if ($('subscription-url') && $('subscription-apply')) {
      const field = $('subscription-url');
      const apply = $('subscription-apply');
      apply.onclick = () => {
        if (busy || !status || apply.disabled) return;
        const url = field.value;
        if (!validUrl(url)) { note('请输入有效的 HTTPS 订阅地址（最长 4095 字节）。',true); return; }
        // Clear even before confirmation; cancellation/close/escape cannot leave
        // the new sensitive address displayed, stored, or copied into the sheet.
        field.value = '';
        confirm('替换订阅地址？','将验证新订阅并重启代理，网络会短暂中断。','确认替换',
          () => replaceLocal('set-subscription',url));
      };
      field.closest?.('details')?.addEventListener('toggle',e=>{if(!e.target.open)field.value='';});
      field.closest?.('.advance')?.addEventListener('toggle',e=>{if(!e.target.open)field.value='';});
      field.form?.addEventListener('submit', event => { event.preventDefault(); apply.click(); });
    }
    $('close').onclick = () => { if (!picker || !busy) closeSheet(); };
    dialog.addEventListener('cancel', e=>{ if (picker && busy) e.preventDefault(); });
    function readPanel(successMessage) {
      return task('正在读取路由器状态…', async () => {
        const issue = await reload();
        if (wide?.matches) loadInfo();
        note(issue || successMessage, Boolean(issue));
      });
    }
    $('reload').onclick = () => readPanel('状态已重新读取。');
    doc.documentElement.setAttribute('data-panel-boot', PANEL_VERSION);
    const resize = () => {
      const wasHidden = $('manage').hidden;
      layout();
      if (wasHidden && wide.matches) loadInfo();
    };
    if (wide?.addEventListener) wide.addEventListener('change',resize);
    else wide?.addListener?.(resize);
    navigate('overview');
    const ready = readPanel('');
    return { ready };
  }

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = { createApi, applyMode, poolFor, measurePool, init, labels, validUrl, PANEL_VERSION };
  } else if (root.document) {
    if (root.document.readyState === 'loading') {
      root.document.addEventListener('DOMContentLoaded', () => init(root.document, root), { once: true });
    } else init(root.document, root);
  }
})(globalThis);
