"""Run the generated CLI with private storage and a fake loopback controller."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import build
import permanent_build
import panel_v2_build


class Dashboard(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = root = Path(work.name)
        files = panel_v2_build.collect_panel_v2(permanent_build.collect_permanent(build.collect()))
        (root/'libs').mkdir()
        for name in ['local.lua','nodes.lua', 'dashboard.lua', 'panel-v2-control.lua', 'web_restore.sh', 'web_save.sh']:
            (root/'libs'/name).write_bytes(files['libs/'+name])
        body = files['menus/6_core_config.sh'].decode()
        for a,b in [('/data/other_vol/ShellCrash', str(root)),
                    ('/data/userdisk/shellcrash-be6500/state', str(root/'state')),
                    ('/tmp/ShellCrash', str(root/'tmp')), ('/tmp/sc-trial.lock', str(root/'life')),
                    ('0:700', str(os.getuid())+':700'),
                    ('0:600:1', str(os.getuid())+':600:1')]:
            body=body.replace(a,b)
        (root/'menu').write_text(body)
        (root/'.permanent-managed').touch()
        (root/'tmp').mkdir()
        (root/'tmp/crash_start_time').write_text('12345\n')
        (root/'configs').mkdir()
        (root/'state/direct/a').mkdir(parents=True)
        (root/'configs/direct').symlink_to(root/'state/local9')
        (root/'state/direct/a/config.yaml').write_text('fixture')
        (root/'state/direct/active').write_text('a\n\n10\n')
        (root/'state/local9').mkdir(mode=0o700)
        for name,data in [('private.json','{}'),('config.yaml','fixture'),('subscription.url','https://example.org/sub\n')]:
            dest=root/'state/local9'/name
            dest.write_text(data)
            dest.chmod(0o600)
        (root/'run').write_text(r'''
CRASHDIR=$PWD TMPDIR=$PWD/tmp db_port=9999 secret=stub
. ./menu
permanent_slots() { [ ! -f bad ]; }
permanent_record_selection() { [ ! -f refuse ]; }
pidof() { echo 123; }
direct_ready() { return 0; }
curl() {
    cat >/dev/null
    for u do :; done
    case "$u" in
        */configs) echo '{"mode":"rule"}' ;;
        *:9999/proxies) cat inventory ;;
        */providers/proxies/fleet)
            case " $* " in
                *' PUT '*) echo put >>puts; [ ! -f timeout ] || exit 28; echo 204 ;;
                *) echo '{"name":"fleet","updatedAt":"2026-12-20T06:15:00+08:00","url":"PRIVATE","proxies":[{"name":"LA 1"},{"name":"Tokyo"}]}' ;;
            esac ;;
        */providers/proxies) echo '{"providers":{}}' ;;
        */proxies/AI) echo "$*" >>writes; cp desired inventory ;;
        */delay\?*) echo '{"delay":42}' ;;
        *) exit 1 ;;
    esac
}
case "$1" in
    boot) direct_wait ;;
    hot) . ./libs/web_restore.sh; web_restore ;;
    *) direct_command "$1" ;;
esac
''')
        self.inv()
        (root/'desired').write_bytes((root/'inventory').read_bytes())

    def inv(self, now='LA 1', choices=('LA 1','Tokyo','DIRECT')):
        (self.root/'inventory').write_text(json.dumps({'proxies':{
            'AI':dict(type='Selector',now=now,all=choices),
            'LA 1':dict(type='Shadowsocks'),'Tokyo':dict(type='Vmess'),'DIRECT':dict(type='Direct')}}))

    def call(self, op, data='', ok=True):
        r=subprocess.run(['sh','run',op],cwd=self.root,input=data,text=True,capture_output=True,timeout=5)
        self.assertEqual(r.returncode==0,ok,(op,r.stdout,r.stderr))
        if ok and r.stdout.strip(): return json.loads(r.stdout)

    def test_runtime_group_order(self):
        names=['🚀 默认','🤖 AI','🎮 游戏','新增 #1','GLOBAL','自动','隐藏']
        providers={n:dict(type='Selector',now='LA',all=['LA']) for n in names}
        providers['自动']['type']='URLTest'
        providers['隐藏']['hidden']=True
        (self.root/'inventory').write_text(json.dumps({'proxies':providers}))
        cfg=self.root/'tmp/config.yaml'
        cfg.write_text("""proxy-providers:
  fleet:
    name: 🚀 默认
proxy-groups:
  - name: 🎮 游戏
    proxies:
      - name: 🚀 默认
  - name: '新增 #1' # comment
  - type: select
    name: "🤖 AI"
  - {name: 🚀 默认, type: select}
rules:
  - MATCH,DIRECT
""")
        def order(op='overview'):
            return [g['name'] for g in self.call(op)['groups']]
        self.assertEqual(order(),[names[2],names[3],names[1],names[0],'GLOBAL'])
        self.assertEqual(order('groups'),order())
        cfg.write_text("proxy-groups:\n- name: 🤖 AI\n- name: 🚀 默认\n")
        self.assertEqual(order()[:2], [names[1],names[0]])
        cfg.unlink()
        self.assertEqual(order(),sorted(names[:4])+['GLOBAL'])

    def test_lock_and_boot(self):
        self.assertEqual(self.call('overview')['pins'],{})
        self.call('pin','AI\nTokyo\n',False)
        self.inv('DIRECT')
        self.call('pin','AI\nDIRECT\n',False)
        self.inv()
        (self.root/'refuse').touch()
        self.call('pin','AI\nLA 1\n',False)
        (self.root/'refuse').unlink()
        self.assertEqual(self.call('pin','AI\nLA 1\n'),{'result':'pin'})
        self.assertEqual(self.call('overview')['pins'],{'AI':'LA 1'})
        self.call('select','AI\nTokyo\n',False)
        self.call('set-mode','global\n',False)
        self.call('unpin','AI\nTokyo\n',False)
        self.assertFalse((self.root/'writes').exists())
        self.inv('Tokyo')
        self.call('boot')
        self.assertIn('LA 1',(self.root/'writes').read_text())
        (self.root/'writes').unlink()
        (self.root/'configs/web_save').write_text('{"AI":"Tokyo"}')
        self.call('hot')
        self.assertFalse((self.root/'writes').exists())
        self.inv('Tokyo',['Tokyo'])
        self.call('boot')
        self.call('unpin','AI\nLA 1\n')
        self.call('boot')
        self.assertEqual(self.call('overview')['pins'],{})

    def test_feed(self):
        expected={'count':2,'updatedAt':'2026-12-20T06:15:00+08:00'}
        self.assertEqual(self.call('subscription'),expected)
        self.call('pin','AI\nLA 1\n')
        self.call('measure','AI\nLA 1\n')
        self.assertEqual(self.call('update-subscription'),expected)
        self.assertEqual(self.call('overview')['delays'],{})
        self.assertEqual(self.call('overview')['pins'],{'AI':'LA 1'})
        (self.root/'life').mkdir()
        self.call('update-subscription',ok=False)
        (self.root/'life').rmdir()
        (self.root/'timeout').touch()
        self.call('update-subscription',ok=False)
        self.assertEqual((self.root/'puts').read_text(),'put\nput\n')
        (self.root/'timeout').unlink()
        self.inv('Tokyo',['Tokyo'])
        self.assertEqual(self.call('update-subscription'),expected)
        self.assertEqual(self.call('overview')['pins'],{'AI':'LA 1'})
        for retired in ['refresh','apply','rollback']:
            self.call(retired,ok=False)

    def test_shared_cache_reads(self):
        # Exercise actual packaged Lua with five groups sharing seven cold nodes.
        script = self.root/'libs/dashboard.lua'
        original = script.read_text()
        script.write_text("""local real_open=io.open
io.open=function(path,mode)
  if path:find("/.ms-",1,true) then io.stderr:write("read-cache\\n") end
  return real_open(path,mode)
end
""" + original)
        kinds={str(i):"node" for i in range(7)}
        data=json.dumps({"groups":[{"kinds":kinds} for _ in range(5)]})
        payload='{"slot":"a","applied_at":10}\n{}\n'+data
        for cached in (None, 'invalid', '{"revision":"b-10","delay":40,"time":1}'):
            if cached:
                (self.root/'configs/.ms-30').write_text(cached)
            run=subprocess.run(['lua',str(script),'overview','-',str(self.root),'',str(self.root/'tmp')],
                               input=payload,text=True,capture_output=True,check=True)
            self.assertEqual(run.stderr.count('read-cache'),7)
            self.assertEqual(json.loads(run.stdout)['delays'],{})

    def test_cache_scope_and_locks(self):
        self.assertEqual(self.call('measure','AI\nLA 1\n'),{'delay':42})
        view=self.call('overview')
        self.assertEqual(view['delays']['LA 1']['delay'],42)
        self.assertEqual(view['status']['mode'],'rule')
        os.utime(self.root/'state/local9/config.yaml',(20,20))
        self.assertEqual(self.call('overview')['delays'],{})
        (self.root/'bad').touch()
        self.call('pin','AI\nLA 1\n',False)
        (self.root/'bad').unlink()
        (self.root/'state/pins.v1').symlink_to(self.root/'inventory')
        self.call('select','AI\nTokyo\n',False)
        self.call('boot')
        (self.root/'life').mkdir()
        self.call('overview',ok=False)


if __name__=='__main__':
    unittest.main()
