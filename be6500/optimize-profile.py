"""Offline publisher helper. Requires PyYAML on the publisher, never the router."""
import argparse
import os
from pathlib import Path
import re
import sys
import yaml


def optimize(text, narrow_http=False):
    # Preserve quoted values, comments, credentials and indentation verbatim.
    # Refuse ambiguous syntax rather than reserializing a whole Mihomo profile.
    if any(e.anchor for e in yaml.parse(text, Loader=yaml.SafeLoader) if hasattr(e, 'anchor')):
        raise ValueError
    tree = yaml.compose(text, Loader=yaml.SafeLoader)
    data = yaml.safe_load(text)
    changes, edits = [], []

    def mapping(node):
        if not isinstance(node, yaml.MappingNode) or node.flow_style:
            raise ValueError
        result = {k.value: v for k, v in node.value}
        if len(result) != len(node.value) or '<<' in result:
            raise ValueError
        return result

    top = mapping(tree)
    dns = mapping(top['dns'])
    sniffer = mapping(top['sniffer'])
    if data['dns'].get('enhanced-mode') != 'fake-ip' or data['sniffer'].get('enable') is not True:
        raise ValueError

    def field(section, nodes, name, value):
        if section.get(name) == value:
            return
        literal = 'false' if value is False else str(value)
        if name in nodes:
            node = nodes[name]
            if not isinstance(node, yaml.ScalarNode):
                raise ValueError
            edits.append((node.start_mark.index, node.end_mark.index, literal))
        else:
            parent = top['sniffer'] if nodes is sniffer else tree
            mark = parent.value[0][0].start_mark
            edits.append((mark.index, mark.index, name + ': ' + literal + '\n' + ' '*mark.column))
        changes.append(name)
        section[name] = value

    if data.get('log-level', 'info') in ('info', 'debug'):
        field(data, top, 'log-level', 'warning')
    field(data['sniffer'], sniffer, 'force-dns-mapping', False)
    skip = data['sniffer'].get('skip-domain', [])
    if not isinstance(skip, list) or not {'www.caltech.edu', '+.googlevideo.com'} <= set(skip):
        raise ValueError

    # Keep independent rules on their own schedule. Never disable probes
    # when a group depends on health-based selection.
    groups = data.get('proxy-groups', [])
    if groups and all(g.get('type') == 'select' for g in groups):
        for group, node in zip(groups, top['proxy-groups'].value):
            if group.get('interval', 0) > 0:
                field(group, mapping(node), 'interval', 0)
        if 'proxy-providers' in top:
            for name, node in mapping(top['proxy-providers']).items():
                provider = data['proxy-providers'][name]
                fields = mapping(node)
                if provider.get('type') == 'http' and 0 < provider.get('interval', 0) < 86400:
                    field(provider, fields, 'interval', 86400)
                health = provider.get('health-check', {})
                if health.get('enable') is True:
                    field(health, mapping(fields['health-check']), 'enable', False)

    # The managed LAN panel is independent of Mihomo's dashboard.
    for name in ('external-ui', 'external-ui-url'):
        if name not in top:
            continue
        value = top[name]
        key = next(k for k, _ in tree.value if k.value == name)
        if not isinstance(value, yaml.ScalarNode) or key.start_mark.line != value.end_mark.line:
            raise ValueError
        edits.append((key.start_mark.index, value.end_mark.index, ''))
        del data[name]
        changes.append(name)

    # AND stops at its first false predicate. The rule remains in place.
    old = 'AND,((RULE-SET,youtube),(NETWORK,UDP),(DST-PORT,443)),REJECT'
    new = 'AND,((NETWORK,UDP),(DST-PORT,443),(RULE-SET,youtube)),REJECT'
    youtube = data.get('rule-providers', {}).get('youtube', {})
    if youtube.get('behavior') == 'domain' and old in data.get('rules', []):
        for i, rule in enumerate(data['rules']):
            if rule != old:
                continue
            item = top['rules'].value[i]
            if top['rules'].flow_style or item.start_mark.line != item.end_mark.line:
                raise ValueError
            edits.append((item.start_mark.index, item.end_mark.index, new))
            data['rules'][i] = new
            changes.append('youtube-udp-guard')

    if narrow_http:
        http = mapping(mapping(sniffer['sniff'])['HTTP'])
        ports = data['sniffer']['sniff']['HTTP']['ports']
        # Opt-in only: sites on other HTTP ports may rely on sniffing.
        if ports == [80, '8080-8880']:
            item = http['ports'].value[1]
            edits.append((item.start_mark.index, item.end_mark.index, '8080'))
            ports[1] = 8080
            changes.append('http-ports')
        elif ports != [80, 8080]:
            raise ValueError

    def dedup(nodes, section, name):
        node = nodes.get(name)
        if not isinstance(node, yaml.SequenceNode) or node.flow_style:
            return
        keep, seen = [], set()
        for item, value in zip(node.value, section[name]):
            if not isinstance(value, str) or item.start_mark.line != item.end_mark.line:
                return
            start = text.rfind('\n', 0, item.start_mark.index)+1
            end = text.find('\n', item.end_mark.index)
            if end == -1:
                end = len(text)-1
            plain = re.fullmatch(r' *- +', text[start:item.start_mark.index])
            # Limit rule removal to literal, deterministic predicates.
            eligible = name != 'rules' or value.startswith(('DOMAIN,','DOMAIN-SUFFIX,','DOMAIN-KEYWORD,','SRC-IP-CIDR,'))
            if '<NODE-IP>' not in value and value in seen and plain and eligible and not text[item.end_mark.index:end+1].strip():
                edits.append((start, end+1, ''))
                changes.append(name)
            else:
                keep.append(value)
            seen.add(value)
        section[name] = keep

    for name in ('nameserver', 'fallback', 'default-nameserver', 'proxy-server-nameserver',
                 'direct-nameserver', 'fake-ip-filter'):
        dedup(dns, data['dns'], name)
    dedup(sniffer, data['sniffer'], 'skip-domain')
    dedup(top, data, 'rules')
    for start, end, value in sorted(edits, reverse=True):
        text = text[:start] + value + text[end:]
    if yaml.safe_load(text) != data:
        raise ValueError
    return text, changes


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('--narrow-http', action='store_true',
                        help='restrict 80 + 8080-8880 HTTP sniffing to 80 and 8080')
    args = parser.parse_args()
    try:
        raw = args.source.read_bytes()
        if len(raw) > 2097152:
            raise ValueError
        if b'<NODE-IP>' in raw or b'<TOKEN>' in raw:
            raise ValueError
        out, changes = optimize(raw.decode('utf-8'), args.narrow_http)
        payload = out.encode()
        if len(payload) > 2097152:
            raise ValueError
        with os.fdopen(os.open(args.candidate, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as f:
            f.write(payload)
        print('edits:', len(changes), ','.join(sorted(set(changes))))
    except (OSError, ValueError, yaml.YAMLError, KeyError, TypeError, AttributeError, RecursionError):
        sys.exit('Candidate refused. Check block YAML, required exclusions, permissions and new output path.')
