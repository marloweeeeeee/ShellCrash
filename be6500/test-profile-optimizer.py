from pathlib import Path
import runpy
import unittest
import yaml

opt = runpy.run_path(str(Path(__file__).with_name('optimize-profile.py')))['optimize']
sample = """# keep
secret: '000012'
dns:
  enhanced-mode: fake-ip
  nameserver:
    - 223.5.5.5
    - 223.5.5.5
sniffer:
  enable: true
  skip-domain:
    - www.caltech.edu
    - +.googlevideo.com
rules:
  - SRC-IP-CIDR,192.168.31.208/32,DIRECT
  - DOMAIN,x.test,组
  - DOMAIN,x.test,组
  - RULE-SET,provider,组
  - MATCH,DIRECT
"""

class Profile(unittest.TestCase):
    def test_idempotent(self):
        out, changes = opt(sample)
        self.assertEqual(len(changes), 4)
        self.assertEqual(opt(out), (out, []))
        self.assertIn("secret: '000012'", out)
        self.assertIn('192.168.31.208/32,DIRECT', out)
        self.assertIn('RULE-SET,provider,组', out)
        self.assertFalse(yaml.safe_load(out)['sniffer']['force-dns-mapping'])

    def test_manual_only(self):
        profile = sample + """proxy-groups:
  - name: home
    type: select
    interval: 300
    use: [home-source]
proxy-providers:
  home-source:
    type: http
    interval: 600
    health-check:
      enable: true
      interval: 300
rule-providers:
  rules:
    interval: 600
"""
        out = yaml.safe_load(opt(profile)[0])
        self.assertEqual(out['proxy-groups'][0]['interval'], 0)
        provider = out['proxy-providers']['home-source']
        self.assertFalse(provider['health-check']['enable'])
        self.assertEqual(provider['interval'], 86400)
        self.assertEqual(out['rule-providers']['rules']['interval'], 600)
        auto = yaml.safe_load(opt(profile.replace('type: select','type: url-test'))[0])
        self.assertTrue(auto['proxy-providers']['home-source']['health-check']['enable'])
        self.assertEqual(auto['proxy-providers']['home-source']['interval'], 600)

    def test_router_rules(self):
        old = 'AND,((RULE-SET,youtube),(NETWORK,UDP),(DST-PORT,443)),REJECT'
        text = sample.replace('  - MATCH,DIRECT','  - '+old+'\n  - MATCH,DIRECT').replace(
            '  skip-domain:', '  sniff:\n    HTTP:\n      ports: [80, 8080-8880]\n  skip-domain:')
        text += """external-ui: ui
external-ui-url: https://example.invalid/old.zip
rule-providers:
  youtube:
    behavior: domain
"""
        out, _ = opt(text)
        actual = yaml.safe_load(out)
        self.assertNotIn('external-ui', actual)
        self.assertNotIn('external-ui-url', actual)
        self.assertEqual(actual['rules'][-2], 'AND,((NETWORK,UDP),(DST-PORT,443),(RULE-SET,youtube)),REJECT')
        self.assertEqual(actual['sniffer']['sniff']['HTTP']['ports'], [80,'8080-8880'])
        self.assertEqual(opt(out), (out, []))
        trimmed, _ = opt(text, True)
        self.assertEqual(yaml.safe_load(trimmed)['sniffer']['sniff']['HTTP']['ports'], [80,8080])
        self.assertEqual(opt(trimmed, True), (trimmed, []))

    def test_refuse(self):
        for value in [sample.replace('www.caltech.edu','other'),sample.replace('dns:', 'dns: &config'),
                      sample+'dns: {}\n',sample.replace('fake-ip','redir-host')]:
            with self.assertRaises(ValueError):
                opt(value)

if __name__ == '__main__':
    unittest.main()
