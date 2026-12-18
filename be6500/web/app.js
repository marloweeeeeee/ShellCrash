'use strict';
const $ = id => document.getElementById(id);
const dialog = document.querySelector('dialog');
const errors = {
  busy:'正在更新，请稍后再试。', validation:'配置校验失败，请检查 YAML、DNS、TUN 和端口设置。',
  download:'下载失败，请检查直链和文件大小。', storage:'未能写入配置，请检查剩余空间。',
  restore:'原服务未能恢复，请通过 SSH 检查启动日志。', start:'切换失败，已保留原配置选择。',
  failed:'操作失败，请检查配置和服务日志。', forbidden:'访问被拒绝，请使用指定的本机转发地址。',
  invalid:'请检查链接格式和长度。', status:'无法读取状态，请检查试装服务。'
};
let state, busy = false;
function controls() {
  $('refresh').disabled = busy || !state?.slot;
  $('rollback').disabled = busy || !state?.can_rollback;
  $('apply').disabled = busy || !state;
  $('url').disabled = busy;
  $('check').disabled = busy;
}
function note(text, error=false) {
  $('message').hidden = !text;
  $('message').textContent = text;
  $('message').classList.toggle('error',error);
}
async function api(op,body='') {
  const response = await fetch('/cgi-bin/profile?'+op,{
    method:'POST',headers:{'Content-Type':'application/x-shellcrash'},
    body,credentials:'omit',cache:'no-store',redirect:'error'
  });
  const data=await response.json();
  if (!response.ok || data.error) throw new Error(errors[data.error] || errors.failed);
  return data;
}
async function status() {
  state=await api('status');
  $('running').textContent = state.running?'运行中':'已停止';
  $('running').classList.toggle('up',state.running);
  $('time').textContent=state.applied_at?new Date(state.applied_at*1000).toLocaleString('zh-CN',{hour12:false,month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit'}):'暂无记录';
  $('history').textContent=state.can_rollback?'可从本地恢复配置和对应链接。':'暂无可恢复的版本。';
}
async function run(op,body='') {
  if (busy) return;
  busy=true; controls();
  note(op==='status'?'':'正在处理，请保持页面打开。首次加载规则可能需要几分钟。');
  let msg='', failed=false;
  try {
    if (op!=='status') {
      const data=await api(op,body);
      msg=data.result==='unchanged'?'配置未变，无需重启。':op==='rollback'?'已恢复上一版配置。':'配置已应用。';
    }
  } catch(e) {
    failed=true;
    msg=Object.values(errors).includes(e.message)?e.message:'连接中断，操作结果未知。请重新读取状态。';
  }
  try { await status(); }
  catch {
    state=null; failed=true;
    $('running').textContent='连接失败'; $('running').classList.remove('up');
    $('time').textContent='—'; $('history').textContent='状态未知。';
    msg=(msg+' '+errors.status).trim();
  }
  note(msg,failed); busy=false; controls();
}
if(window.top===window.self){
  document.querySelector('form').onsubmit=e=>{
    e.preventDefault();
    const link=$('url').value.trim();
    if(!/^https:\/\/[^\s"\\]+$/.test(link) || new TextEncoder().encode(link).length>4095)
      return note('请粘贴有效的 HTTPS 配置直链。',true);
    $('url').value='';
    run('apply',link+'\n');
  };
  $('check').onclick=()=>run('status');
  $('refresh').onclick=()=>run('refresh');
  $('rollback').onclick=()=>dialog.showModal();
  $('cancel').onclick=()=>dialog.close();
  $('confirm').onclick=()=>{dialog.close();run('rollback');};
  run('status');
}
