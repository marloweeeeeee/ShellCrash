"""Offline publisher helper. Requires PyYAML on the publisher, never the router."""
import argparse
import os
from pathlib import Path
import re
import sys
import yaml


def optimize(text):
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
            if value in seen and plain and eligible and not text[item.end_mark.index:end+1].strip():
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
    args = parser.parse_args()
    try:
        raw = args.source.read_bytes()
        if len(raw) > 2097152:
            raise ValueError
        out, changes = optimize(raw.decode('utf-8'))
        payload = out.encode()
        if len(payload) > 2097152:
            raise ValueError
        with os.fdopen(os.open(args.candidate, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as f:
            f.write(payload)
        print('edits:', len(changes), ','.join(sorted(set(changes))))
    except (OSError, ValueError, yaml.YAMLError, KeyError, TypeError, AttributeError, RecursionError):
        sys.exit('Candidate refused. Check block YAML, required exclusions, permissions and new output path.')
