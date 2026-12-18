'use strict';

/* LAOBAI HOME v2. No embedded controller URL, secret, or subscription. */
(function (root) {
  const PANEL_VERSION = '0.4.15-permanent-preview';
  const endpoint = '/cgi-bin/profile?';
  const routes = Object.freeze({
    status: 10000, groups: 10000, mode: 10000, 'set-mode': 15000, 'core-version': 10000,
    'core-check': 15000, rules: 10000, 'update-rules': 100000,
    select: 12000, measure: 22000, refresh: 400000, rollback: 400000, apply: 400000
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
    busy: '路由器正在更新，请稍后重新读取。',
    download: '配置下载失败，请检查现有配置源。',
    validation: '配置校验失败，未确认应用。',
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
  const aiGroup = name => /(^|[^a-z0-9])ai([^a-z0-9]|$)|人工智能/i.test(name);
  const validName = value => typeof value === 'string' && value.length > 0 &&
    value !== '.' && value !== '..' && !/[\x00-\x1f\x7f]/.test(value) &&
    new TextEncoder().encode(value).length <= 1024;

  function validUrl(url) {
    if (typeof url !== 'string' || !url.startsWith('https://') ||
        /[\s"\\]/.test(url) || new TextEncoder().encode(url).length > 4095) return false;
    try { return new URL(url).hostname.length > 0; } catch (_) { return false; }
  }
  const version = v => typeof v === 'string' && /^[\p{L}\p{N}._+ -]{1,100}$/u.test(v) ? v : null;

  function bodyFor(op, item) {
    if (!own(routes, op)) throw fail('invalid');
    if (op === 'select' || op === 'measure') {
      if (!object(item) || !validName(item.group) || !validName(item.node)) throw fail('invalid');
      return item.group + '\n' + item.node + '\n';
    }
    if (op === 'set-mode') {
      if (!modeName(item)) throw fail('invalid');
      return item + '\n';
    }
    if (op === 'apply') {
      if (!validUrl(item)) throw fail('invalid');
      return item + '\n';
    }
    if (item !== undefined) throw fail('invalid');
    return '';
  }

  function normalize(op, data) {
    if (!object(data)) throw fail('malformed');
    switch (op) {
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
        return result;
      }
      case 'measure':
        if (!Number.isInteger(data.delay) || data.delay < 1 || data.delay > 60000) throw fail('malformed');
        return data.delay;
      case 'select':
        if (!['selected','selected_not_saved'].includes(data.result)) throw fail('malformed');
        return data.result;
      case 'refresh':
      case 'rollback':
      case 'apply':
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
    const retry = op === 'rules' ? '请稍后从管理页重读。' :
      op === 'core-check' ? '请稍后手动检查。' : '请点右上角「刷新」重读。';
    switch (err && err.code) {
      case 'timeout': return '读取' + subject + '超时。' + retry;
      case 'network': return '未能连接面板接口，没读到' + subject + '。' + retry;
      case 'malformed': return '面板接口返回异常，没读到' + subject + '。' + retry;
      case 'forbidden': return errors.forbidden;
      default: return '暂时读不到' + subject + '。' + retry;
    }
  }

  // Ask the same authoritative group list before writes and once after all writes;
  // an ambiguous transport error is never reported as either success or failure
  // without observing the final setting.
  async function applySelected(api, node, selection, step = () => {}, nodesOnly = false) {
    if (!validName(node) || !Array.isArray(selection) ||
        !selection.every(validName) || selection.length === 0) throw fail('invalid');
    const list = await api('groups');
    const allowed = new Map(list.map(g => [g.name, g]));
    const knownGroups = new Set(allowed.keys());
    const outcome = [];
    for (const name of new Set(selection)) {
      const g = allowed.get(name);
      if (!g || !g.choices.includes(node) || (nodesOnly && choiceKind(g,node,knownGroups) !== 'node')) {
        outcome.push({ name, result: 'unavailable' });
        continue;
      }
      if (g.now === node) { outcome.push({ name, result: 'unchanged' }); continue; }
      step(name);
      let error = null, notSaved = false;
      try { notSaved = await api('select', { group: name, node }) === 'selected_not_saved'; }
      catch (err) { error = err?.code || 'network'; }
      outcome.push({ name, result: 'attempted', error, notSaved });
    }
    let groups = null;
    try { groups = await api('groups'); } catch (_) {}
    const after = groups && new Map(groups.map(g => [g.name, g.now]));
    for (const v of outcome) {
      if (v.result === 'attempted') {
        v.result = after && after.has(v.name) ?
          (after.get(v.name) === node ? 'confirmed' : 'not-selected') : 'unknown';
      } else if (v.result === 'unchanged') {
        // Another client may have changed it since the first read.
        v.result = after && after.has(v.name) ?
          (after.get(v.name) === node ? 'unchanged' : 'not-selected') : 'unknown';
      }
    }
    return { outcome, groups };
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
      'overview','pool','manage','groups','nodes','measure',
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
    const latencyLabels = new Map();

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
        (win.setTimeout || setTimeout)(() => $('toast').hidden = true, 4500);
    }
    const fmtTime = n => n ? new Date(n * 1000).toLocaleString('zh-CN', { hour12: false }) : '暂无记录';
    function visibleGroups() {
      // Unknown mode is not an assumption of rule mode: show what the API returned.
      return groups.filter(g => g.name !== 'GLOBAL' || currentMode == null || currentMode === 'global');
    }
    function delayText(v) {
      return v?.waiting ? '测试中…' : v?.delay != null ? v.delay + ' ms' : v?.error ? '未测得' : '';
    }
    function recordDelay(name, value) {
      results.set(name, value);
      const label = latencyLabels.get(name);
      if (label) label.textContent = delayText(value);
    }
    function empty(list, text) {
      const item = el('li');
      item.append(el('p', 'hint', text));
      list.append(item);
    }
    function groupIcon(name) {
      if (/视频|流媒体|stream/i.test(name)) return 'play';
      if (/通讯|聊天|telegram/i.test(name)) return 'chat';
      if (aiGroup(name)) return 'star';
      if (/全局|global/i.test(name)) return 'globe';
      return 'bolt';
    }
    function render() {
      $('run-state').setAttribute('data-live',String(status?.running === true));
      set('run-state', status ? (status.running ? '定制版运行中' : '内核未运行') : '运行状态未确认');
      $('actual-mode').textContent = currentMode ? labels[currentMode] : '模式未知';
      $('mode-hint').textContent = modeWritable ? '' :
        (currentMode ? '当前接口不支持在面板切换模式。' : '当前接口未报告运行模式，不能在面板切换。');
      for (const b of modes) {
        b.disabled = busy || !modeWritable || !modeName(b.dataset.mode);
        b.setAttribute('aria-pressed', String(currentMode !== null && b.dataset.mode === currentMode));
      }
      set('sync-time', status?.applied ? '当前配置应用时间 · ' + fmtTime(status.applied) : '当前配置应用时间未确认');
      const shown = visibleGroups();
      set('group-count', groupReady ? shown.length + ' 组' : '策略组未确认');
      set('node-count', groupReady ? poolFor(shown, null).length + ' 个节点' : '节点未确认');
      $('groups').replaceChildren();
      for (const g of shown) {
        const row = el('li'), b = button('row', undefined, () => showGroupPicker(g.name));
        b.setAttribute('aria-haspopup', 'dialog');
        const ico = el('span', 'gicon');
        ico.append(icon(groupIcon(g.name)));
        const title = el('span');
        title.append(el('strong', '', g.name));
        const current = el('span', 'value', g.now || '未报告');
        if (aiGroup(g.name)) current.append(el('span', 'tag', '专线'));
        b.append(ico, title, current, icon('chev','chev'));
        b.disabled = busy || !groupReady;
        row.append(b);
        $('groups').append(row);
      }
      if (shown.length === 0) empty($('groups'), !groupReady ? '未读到策略组。' : '没有可手动切换的策略组。');
      $('nodes').replaceChildren();
      latencyLabels.clear();
      const candidates = poolFor(shown, null);
      $('measure').disabled = measuring || busy || !groupReady || !candidates.length;
      for (const data of candidates) {
        const item = el('li'), b = button('row', undefined, () => selectNode(data.name));
        b.disabled = busy || !groupReady;
        const body = el('span');
        body.append(el('strong', '', data.name), el('span','detail',
          data.using.join(' · ') || '未使用'));
        const latency = el('span', 'value', delayText(results.get(data.name)));
        latencyLabels.set(data.name, latency);
        b.append(body, latency, icon('chev', 'chev'));
        item.append(b);
        $('nodes').append(item);
      }
      if (candidates.length === 0) empty($('nodes'), !groupReady ? '未读到节点。' : shown.length ?
        '未读到明确标为节点的选项。可在首页按策略组选择。' : '没有可手动切换的节点。');
      for (const b of actions) {
        switch (b.dataset.action) {
          case 'sync': b.disabled = busy || !status?.slot; break;
          case 'rollback': b.disabled = busy || status?.rollback !== true; break;
          case 'rules': b.disabled = busy || status?.running !== true; break;
          case 'core':
          case 'status': b.disabled = busy; break;
        }
      }
      if ($('reload')) $('reload').disabled = busy;
      if ($('subscription-url')) $('subscription-url').disabled = busy || !status;
      if ($('subscription-apply')) $('subscription-apply').disabled = busy || !status;
    }
    function navigate(to) {
      if (!['overview','pool','manage'].includes(to)) return;
      tab = to;
      for (const x of ['overview','pool','manage']) $(x).hidden = x !== tab;
      for (const b of tabs) {
        if (b.dataset.tab === tab) b.setAttribute('aria-current','page');
        else b.removeAttribute('aria-current');
      }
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
      page = touchY = null;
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
      const end = dialog.scrollHeight - dialog.clientHeight;
      if (e.cancelable && (e.target === dialog || end <= 0 ||
          (dy > 0 && dialog.scrollTop <= 0) || (dy < 0 && dialog.scrollTop >= end - 1))) {
        e.preventDefault();
      }
    }, {passive:false});
    function sheet(title, text, content = [], controls = []) {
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
      dialog.scrollTop = 0;
    }
    function closeSheet() {
      dialog.close();
      releaseSheet();
    }
    dialog.addEventListener('close', releaseSheet);
    function confirm(title, text, message, fn) {
      const yes = button('button primary', message, () => { closeSheet(); fn(); });
      yes.id = 'yes';
      sheet(title, text, [], [button('button','取消', () => closeSheet()), yes]);
    }
    async function reload() {
      groupReady = false;
      let issue = null;
      const [info, list, mode] = await Promise.allSettled([api('status'),api('groups'),api('mode')]);
      status = info.status === 'fulfilled' ? info.value : null;
      if (!status) issue = readError('status', info.reason);
      if (status?.running !== true) {
        groups = [];
        currentMode = status?.mode || null;
        modeWritable = false;
        groupReady = Boolean(status);
      } else {
        groups = list.status === 'fulfilled' ? list.value : [];
        groupReady = list.status === 'fulfilled';
        if (!groupReady) issue = readError('groups', list.reason);
        modeWritable = mode.status === 'fulfilled';
        currentMode = modeWritable ? mode.value : status.mode;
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
    function showGroupPicker(name) {
      if (busy || !groupReady) return;
      const group = visibleGroups().find(g => g.name === name);
      if (!group) return;
      const list = el('ul', 'list');
      const knownGroups = new Set(groups.map(g => g.name));
      for (const node of group.choices) {
        const row = el('li');
        const pick = button('row', undefined, () => {
          if (busy || !groupReady || !dialog.open) return;
          closeSheet();
          if (node !== group.now) changeSelection(node, [name]);
        });
        pick.append(el('strong', '', node));
        const kind = choiceKind(group, node, knownGroups);
        const current = node === group.now;
        if (current) {
          pick.classList.add('selected');
          pick.setAttribute('aria-current', 'true');
        }
        const annotation = [current ? '当前使用' : '', kind === 'node' ? delayText(results.get(node)) : '', {
          group:'跟随策略组', action:'内置动作', unknown:'类别未确认'
        }[kind]].filter(Boolean).join(' · ');
        if (annotation) pick.append(el('span', 'value', annotation));
        row.append(pick);
        list.append(row);
      }
      sheet(name, '只切换这个策略组。', [list], [button('button', '取消', () => closeSheet())]);
    }
    function selectNode(name) {
      if (busy || !groupReady) return;
      const knownGroups = new Set(groups.map(g => g.name));
      const list = visibleGroups().filter(g => g.choices.includes(name) && choiceKind(g,name,knownGroups) === 'node');
      if (!list.length) return;
      const box = el('div','list');
      const checks = [];
      const doIt = button('button primary', '应用到所选组', () => {
        const selected = checks.filter(x => !x.disabled && x.checked).map(x => x.value);
        if (!selected.length) return;
        closeSheet();
        changeSelection(name,selected,true);
      });
      doIt.disabled = true;
      for (const g of list) {
        const label = el('label','choice');
        const c = el('input');
        c.type = 'checkbox';
        c.value = g.name;
        c.checked = false;
        c.disabled = g.now === name;
        c.onchange = () => doIt.disabled = !checks.some(x => x.checked && !x.disabled);
        label.append(c, el('span','',g.name + (c.disabled ? '（已在用）' :
          aiGroup(g.name) ? '（专线，需明确勾选）' : '')));
        checks.push(c); box.append(label);
      }
      sheet(name,'只切换勾选的组，不会默认勾选 AI 或其他策略组。',[box],
        [button('button','取消', () => closeSheet()),doIt]);
    }
    function changeSelection(node, names, nodesOnly = false) {
      // The CGI validates membership and reads the group back after PUT.
      if (!nodesOnly && names.length === 1) return task('正在切换至 ' + node, async () => {
        const group = names[0];
        let result;
        try { result = await api('select', {group,node}); }
        catch (err) {
          try { groups = await api('groups'); }
          catch { groupReady = false; groups = []; }
          throw err;
        }
        groups = groups.map(g => g.name === group ? {...g,now:node} : g);
        const unsaved = result === 'selected_not_saved';
        note(group + ' · ' + node + (unsaved ? ' 已切换，但未保存到重启后的选择。' : ''),unsaved);
      });
      return task('正在逐组切换并核对…', async () => {
        const r = await applySelected(api,node,names,name => note('正在核对「' + name + '」…',false,true),nodesOnly);
        groups = r.groups || groups;
        groupReady = r.groups !== null;
        const confirmed = r.outcome.filter(x => x.result === 'confirmed').length;
        const same = r.outcome.filter(x => x.result === 'unchanged').length;
        const notSaved = r.outcome.filter(x => x.result === 'confirmed' && x.notSaved).map(x => x.name);
        const skipped = r.outcome.filter(x => x.result === 'unavailable').map(x => x.name);
        const pending = r.outcome.filter(x => ['not-selected','unknown'].includes(x.result)).map(x => x.name);
        let message = '已确认切换 ' + confirmed + ' 组。';
        if (same) message += ' ' + same + ' 组本来就在用。';
        if (notSaved.length) message += ' ' + notSaved.join('、') + ' 已切换，但未保存到重启后的选择。';
        if (skipped.length) message += ' 已跳过 ' + skipped.join('、') + '（当前不可用）。';
        if (pending.length) message += ' 未确认：' + pending.join('、') + '。';
        if (!groupReady) message += ' 读回失败，请重新读取。';
        note(message,!groupReady || pending.length > 0 || skipped.length > 0 || notSaved.length > 0);
      });
    }
    $('measure').onclick = async () => {
      if (busy || measuring || !groupReady) return;
      measuring = true;
      const epoch = generation;
      const nodes = poolFor(visibleGroups(), null);
      $('measure').disabled = true;
      set('measure','测速中…');
      for (const node of nodes) recordDelay(node.name,null);
      try {
        const measured = await measurePool((op,item) => {
          if (epoch !== generation) throw fail('invalid');
          return api(op,item);
        }, nodes, (name,value) => { if (epoch === generation) recordDelay(name,value); });
        if (!busy && !dialog.open && tab === 'pool' && epoch === generation)
          note('已测 ' + measured.total + ' 个节点，' + measured.passed + ' 个返回延迟。');
      } finally {
        measuring = false;
        set('measure','测延迟');
        $('measure').disabled = busy || !groupReady || !latencyLabels.size;
      }
    };
    for (const b of tabs) b.onclick = () => navigate(b.dataset.tab);
    for (const b of modes) b.onclick = () => {
      const wanted = modeName(b.dataset.mode);
      if (busy || !modeWritable || !wanted || wanted === currentMode) return;
      confirm('切换到' + labels[wanted] + '？', '这会影响通过路由器的流量，不改保存的配置。',
        '确认切换', () => task('正在切换运行模式并读回…', async () => {
          try { currentMode = await applyMode(api,wanted); }
          catch (err) { currentMode = err.observedMode || null; modeWritable = Boolean(currentMode); throw err; }
          note('已确认当前为' + labels[currentMode] + '模式。');
        }));
    };
    function statusDetails(core, coreVersion = null) {
      const lines = [
        status?.running ? '定制版正在运行。' : status ? '内核未运行。' : '运行状态未确认。',
        core ? (coreVersion ? 'Mihomo 版本：' + coreVersion : '没有读到内核版本。') :
          (status?.panelVersion ? '运行包版本：' + status.panelVersion : '当前状态接口没有报告运行包版本。'),
        '当前配置应用时间：' + fmtTime(status?.applied),
        status?.rollback ? '本地有可恢复的上一版。' : '没有确认可恢复的上一版。'
      ];
      return lines.map(x => el('p','detail',x));
    }
    function showStatus(core) {
      return task('正在读取路由器状态…', async () => {
        let issue = null, coreVersion = null;
        if (core) {
          try { coreVersion = await api('core-version'); } catch (err) { issue = err; }
          if (coreVersion) set('core-note', '当前 ' + coreVersion + ' · 可检查新版');
        } else issue = await reload();
        sheet(core ? 'Mihomo 内核' : '运行状态',
          core ? '只读检查，不下载、不升级。' : '只显示后端实际返回的状态，不推测回退原因。',
          statusDetails(core,coreVersion), core ?
            [button('button primary','检查新版',checkCore)] : []);
        note(issue ? (core ? '未读到内核版本，请检查当前接口。' : issue) : '', Boolean(issue));
      });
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
    async function readRules() {
      const rules = await api('rules');
      set('rules-time', rules.length + ' 个规则集，' + rules.filter(rule=>rule.updatable).length + ' 个可独立更新');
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
          (rule.updatable ? '可独立更新' : '不会更新') + ' · 更新时间：' +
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
          sheet('规则集', '只刷新当前支持的规则，不重新同步配置，也不切换服务。', ruleDetails(rules), [update]);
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
        try {
          const rules = await readRules(); // Status read only, never reissue the update.
          details.push(...ruleDetails(rules));
        } catch (err) { details.push(el('p','detail',readError('rules',err))); }
        sheet('规则集更新结果', result.uncertain.length ? '有未确认的结果，不会自动重试。' :
          '只更新规则集，未重新同步配置。', details);
        note(summary.join('，') + '。',Boolean(result.failed.length || result.uncertain.length));
      });
    }
    function syncOrRollback(op, item) {
      return task(op === 'rollback' ? '正在恢复上一版，请保持页面打开…' : '正在同步配置，请保持页面打开…', async () => {
        generation++;
        let result;
        let rejected = null;
        try { result = await api(op,item); } catch (err) { rejected = err; }
        results.clear();
        const issue = await reload();
        if (rejected) {
          note((errors[rejected.code] || errors.failed) + (issue ? ' 当前状态也未确认。' : ''), true);
        } else {
          const msg = result === 'unchanged' ? '配置未变，无需重启。' :
            op === 'rollback' ? '后端已确认恢复上一版。' : '后端已确认应用配置。';
          note(msg + (issue ? ' 本次没有读回全部状态。' : ''), Boolean(issue));
        }
      });
    }
    for (const b of actions) b.onclick = () => {
      if (busy || b.disabled) return;
      switch (b.dataset.action) {
        case 'status': showStatus(false); break;
        case 'core': showStatus(true); break;
        case 'rules': showRules(); break;
        case 'sync': confirm('同步配置？','从已保存的地址下载并校验。配置变化时可能短暂中断代理。','确认同步',() => syncOrRollback('refresh')); break;
        case 'rollback': confirm('恢复上一版？','会恢复已保存的上一版配置和对应链接。','确认恢复',() => syncOrRollback('rollback')); break;
      }
    };
    if ($('subscription-url') && $('subscription-apply')) {
      const field = $('subscription-url');
      const apply = $('subscription-apply');
      apply.onclick = () => {
        if (busy || !status || apply.disabled) return;
        const url = field.value;
        if (!validUrl(url)) { note('请输入有效的 HTTPS 配置直链（最长 4095 字节）。',true); return; }
        // Clear even before confirmation; cancellation/close/escape cannot leave
        // the new sensitive address displayed, stored, or copied into the sheet.
        field.value = '';
        confirm('替换配置地址？','会下载和校验新配置。此处不显示链接。', '确认替换并同步',
          () => syncOrRollback('apply',url));
      };
      field.form?.addEventListener('submit', event => { event.preventDefault(); apply.click(); });
    }
    $('close').onclick = closeSheet;
    function readPanel(successMessage) {
      return task('正在读取路由器状态…', async () => {
        const issue = await reload();
        note(issue || successMessage, Boolean(issue));
      });
    }
    $('reload').onclick = () => readPanel('状态已重新读取。');
    doc.documentElement.setAttribute('data-panel-boot', PANEL_VERSION);
    navigate('overview');
    const ready = readPanel('');
    return { ready };
  }

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = { createApi, applySelected, applyMode, poolFor, measurePool, init, labels, validUrl, PANEL_VERSION };
  } else if (root.document) {
    if (root.document.readyState === 'loading') {
      root.document.addEventListener('DOMContentLoaded', () => init(root.document, root), { once: true });
    } else init(root.document, root);
  }
})(globalThis);
