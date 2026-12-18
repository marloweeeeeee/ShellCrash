"""Derive the separately-versioned permanent runtime from the preview.

Only exact, reviewed integration points may differ. The v0.4.3 preview and
its trial installer are not modified and are still the default build.
"""
from pathlib import Path


VERSION = "0.4.5-permanent-preview"
NAME = f"ShellCrash-BE6500Pro-v{VERSION}.tar.gz"


def replace(data, old, new):
    if data.count(old) != 1:
        raise ValueError(f"Permanent runtime integration point changed: {old!r}")
    return data.replace(old, new, 1)


def collect_permanent(preview, source_dir=None):
    source_dir = source_dir or Path(__file__).resolve().parent
    files = dict(preview)
    files["be6500.version"] = (VERSION + "\n").encode()
    files["be6500-permanent.abi"] = b"1\n"
    path = "menus/6_core_config.sh"
    script = files[path].decode()
    script = replace(script, "direct_apply() (\n",
                     "direct_apply() { permanent_with_lock permanent_direct_apply \"$@\"; }\n\n"
                     "permanent_direct_apply() (\n")
    script = replace(script, 'direct_publish() {\n    index_tmp=',
                     'direct_publish() {\n    permanent_slots before-index "$direct_root" || return 1\n    index_tmp=')
    script = replace(script,
                     '        direct_reclaim_candidate "$dest" || { echo "候选槽路径无法确认，未更新。"; exit 1; }\n',
                     '        url_bytes=$(printf \'%s\\n\' "$url" | wc -c) || exit 1\n'
                     '        permanent_slots before-write "$direct_root" "$file_tmp" "$url_bytes" "$next" || exit 1\n'
                     '        direct_reclaim_candidate "$dest" || { echo "候选槽路径无法确认，未更新。"; exit 1; }\n'
                     '        permanent_slots before-write "$direct_root" "$file_tmp" "$url_bytes" "$next" || exit 1\n')
    script = replace(script, '    running=no\n',
                     '    permanent_slots before-index "$direct_root" || exit 1\n    running=no\n')
    script = replace(script, 'direct_nodes() (\n',
                     'direct_nodes() {\n'
                     '    if [ "$1" = select ]; then permanent_with_lock permanent_direct_nodes "$@";\n'
                     '    else permanent_direct_nodes "$@"; fi\n'
                     '}\n\npermanent_direct_nodes() (\n')
    script = replace(script, '            echo \'{"result":"selected"}\' ;;',
                     '            if permanent_record_selection; then\n'
                     '                echo \'{"result":"selected"}\'\n'
                     '            else\n'
                     '                echo \'{"result":"selected_not_saved"}\'\n'
                     '            fi ;;')
    files[path] = ((source_dir / "permanent-runtime.sh").read_text() + "\n" + script).encode()
    path = "web/cgi-bin/profile"
    files[path] = replace(files[path].decode(),
                          "|'{\"result\":\"selected\"}') reply",
                          "|'{\"result\":\"selected\"}'|'{\"result\":\"selected_not_saved\"}') reply").encode()
    path = "web/app.js"
    files[path] = replace(files[path].decode(),
                          "        await api('select',g.name+'\\n'+name+'\\n');\n"
                          "        g.now=name;showGroup();note('已切换到 '+name);",
                          "        const result=await api('select',g.name+'\\n'+name+'\\n');\n"
                          "        g.now=name;showGroup();\n"
                          "        note(result.result==='selected_not_saved'\n"
                          "          ? '已切换，但未保存到重启后的选择。' : '已切换到 '+name,"
                          "result.result==='selected_not_saved');").encode()
    return files
