#!/usr/bin/env python3
"""The old name in new player-facing text: fails when a change ADDS "LAS Recomp" where players read it.

The app is ReAwakening (#926). What players read says so; the code, files, folders, IDs and logs keep lasrecomp.
Only the lines a change adds are checked, so text already in the repository never blocks anything.

Checked:
  runtime/ui/lang/*.inc          every added line (the menus' text, keys and translations)
  runtime/, android/app/src/     string literals on added lines (comments are fine): menus, dialogs, messages
  *.md (not third_party/, notes/) added lines: the README, docs, CONTRIBUTING

Kept on purpose (allowed):
  "LAS Recomp.app"               the old macOS bundle (runtime/ui/old_app.mm) and the iOS kit's Payload path
  "LAS Recomp" / "LAS Recomp/"   the folder: the Windows zip's, a data folder made inside a picked one
  log lines                      LOG(...), fprintf(stderr, ...), perror(...): logs keep the old name
  "LAS Recomp update 1"          the update manifest's header (runtime/update_core.h)
  "LAS Recomp saves <N>"         the saves bundle's format tag, lasrecomp-saves.txt's first line (runtime/saves.c):
                                 never shown, and older exports must keep importing
  runtime/ui/old_app.*, runtime/ui/update_tags.h, runtime/update_core.h, runtime/update.cpp: whole files
  Markdown: `LAS Recomp` in backticks (a folder or file name), "formerly LAS Recomp"
  any line with old-name-ok on it (a comment: // old-name-ok, <!-- old-name-ok -->)

Usage: tools/check_old_name.py [<git range>]   default origin/develop...HEAD; CI passes the pull request's range
       tools/check_old_name.py --self-test
"""
import re
import subprocess
import sys

OLD = 'LAS Recomp'
ALLOWED_FILES = {'runtime/ui/old_app.mm', 'runtime/ui/old_app.h', 'runtime/ui/update_tags.h', 'runtime/update_core.h',
                 'runtime/update.cpp'}
# (texts about the old app itself, by their English: the menu text and its translations, whose key is this English)
ALLOWED_TEXT = {'The old LAS Recomp app is still in Applications'}  # (macOS old-app card, runtime/ui/launcher.mm)
CODE_EXT = ('.c', '.cc', '.cpp', '.h', '.hpp', '.m', '.mm', '.java', '.kt', '.xml')
LOG_CALL = re.compile(r'\b(LOG|fprintf\s*\(\s*stderr|perror|LOGE|LOGW|LOGI|Log\.[dewiv])\s*[(,]')
STRING = re.compile(r'"((?:[^"\\]|\\.)*)"')
FOLDER = re.compile(r'^(?:LAS Recomp|LAS Recomp/.*|.*/LAS Recomp(?:/.*)?|\\"LAS Recomp\\")$')


def scanned(path):
    if path.startswith(('third_party/', 'notes/')):
        return None
    if re.match(r'runtime/ui/lang/[^/]+\.inc$', path):
        return 'lang'
    if path.endswith('.md'):
        return 'md'
    if path.startswith(('runtime/', 'android/app/src/')) and path.endswith(CODE_EXT):
        return 'code'
    return None


def strip_comments(line):
    """The line without its // and /* */ comments (strings kept whole: a // inside one isn't a comment)."""
    out, i, q = [], 0, None
    while i < len(line):
        c = line[i]
        if q:
            out.append(c)
            if c == '\\' and i + 1 < len(line):
                out.append(line[i + 1])
                i += 1
            elif c == q:
                q = None
        elif c in '"\'':
            q = c
            out.append(c)
        elif line.startswith('//', i):
            break
        elif line.startswith('/*', i):
            end = line.find('*/', i + 2)
            if end < 0:
                break
            i = end + 1
        else:
            out.append(c)
        i += 1
    return ''.join(out)


def code_problem(line):
    """The old name in a string literal of this code line, if it isn't one of the kept uses."""
    code = strip_comments(line)
    if LOG_CALL.search(code):
        return False
    for s in STRING.findall(code):
        if OLD in s and not ('LAS Recomp.app' in s or 'LAS Recomp update 1' in s or re.match(r'LAS Recomp saves (%d|\d+)(\\n|$)', s) or
                             FOLDER.match(s) or s in ALLOWED_TEXT):
            return True
    return False


def md_problem(line):
    text = re.sub(r'`[^`]*`', '', line)  # (a folder or file name in backticks)
    text = re.sub(r'(?i)formerly LAS Recomp', '', text)
    text = text.replace('LAS Recomp.app', '')
    return OLD in text


def problems(diff):
    """[(path, line number, text)] for the added lines of a unified diff (-U0) that bring the old name back."""
    out, path, kind, n = [], None, None, 0
    for raw in diff.splitlines():
        if raw.startswith('+++ '):
            path = raw[6:] if raw.startswith('+++ b/') else None
            kind = scanned(path) if path and path not in ALLOWED_FILES else None
            continue
        m = re.match(r'@@ -\S+ \+(\d+)(?:,\d+)? @@', raw)
        if m:
            n = int(m.group(1))
            continue
        if raw.startswith('+') and not raw.startswith('+++'):
            line = raw[1:]
            if kind and OLD in line and 'old-name-ok' not in line:
                key = STRING.search(line)  # (a translation line: its English, the first string)
                bad = ((kind == 'lang' and not (key and key.group(1) in ALLOWED_TEXT)) or
                       (kind == 'md' and md_problem(line)) or
                       (kind == 'code' and (code_problem(line) if not path.endswith('.xml') else
                                            OLD in re.sub(r'<!--.*?(-->|$)', '', line))))
                if bad:
                    out.append((path, n, line.strip()))
            n += 1
    return out


def self_test():
    def one(path, line):
        return bool(problems(f'+++ b/{path}\n@@ -0,0 +1 @@\n+{line}\n'))
    cases = [
        ('runtime/ui/lang/de.inc', '{"LAS Recomp has its own menu", "LAS Recomp hat ein eigenes Menü"},', True),
        ('runtime/ui/lang/de.inc', '{"ReAwakening has its own menu", "ReAwakening hat ein eigenes Menü"},', False),
        ('runtime/ui/lang/ja.inc', '{"The old LAS Recomp app is still in Applications", "古い LAS Recomp アプリが…"},', False),
        ('runtime/ui/launcher.mm', 'Text("%s", L("The old LAS Recomp app is still in Applications"));', False),
        ('runtime/ui/launcher.mm', 'ImGui::TextUnformatted(L("Restart LAS Recomp to apply."));', True),
        ('runtime/ui/launcher.mm', 'ImGui::TextUnformatted(L("Restart ReAwakening to apply."));', False),
        ('runtime/ui/launcher.mm', '// (LAS Recomp used to show this here)', False),
        ('runtime/ui/launcher.mm', 'x = 1;  // LAS Recomp did this before', False),
        ('runtime/ui/launcher.mm', 'x = 1;  // the "LAS Recomp" dialog said so', False),
        ('runtime/ui/launcher.mm', 'x = 1;  /* "LAS Recomp" */ y = L("ReAwakening");', False),
        ('runtime/ui/launcher.mm', 'url = L("see https://x.y/LAS Recomp help");', True),
        ('runtime/main.c', 'LOG("[boot] LAS Recomp %s\\n", v);', False),
        ('runtime/main.c', 'fprintf(stderr, "[info] LAS Recomp %s\\n", v);', False),
        ('runtime/platform/macos.c', 'msg = CFSTR("LAS Recomp could not start");', True),
        ('runtime/gamebuild.c', '#define KIT_APP "Payload/LAS Recomp.app"', False),
        ('runtime/saves.c', 'if (sscanf(t, "LAS Recomp saves %d", &fmt) != 1) {', False),
        ('runtime/saves.c', 'used = snprintf(man, cap, "LAS Recomp saves %d\\napp %s\\n", FORMAT, app);', False),
        ('runtime/saves.c', 'notice(L("LAS Recomp saves were imported"));', True),
        ('runtime/paths.c', 'join(t->path, sizeof t->path, r, "LAS Recomp");', False),
        ('runtime/update.cpp', 'zip_extract(z, "LAS Recomp", dir);', False),
        ('runtime/ui/old_app.mm', 'if (![name isEqual:@"LAS Recomp"]) return;', False),
        ('runtime/ui/menu.mm', 'opt_text(L("About LAS Recomp"));  // old-name-ok (test)', False),
        ('android/app/src/main/res/values/strings.xml', '<string name="title">LAS Recomp</string>', True),
        ('android/app/src/main/AndroidManifest.xml', '<!-- with LAS Recomp\'s activity -->', False),
        ('android/app/src/main/java/com/lasrecomp/X.java', 'toast("LAS Recomp needs storage access");', True),
        ('README.md', 'Download LAS Recomp from the releases page.', True),
        ('README.md', '*Formerly LAS Recomp.*', False),
        ('README.md', 'keep the `LAS Recomp` folder somewhere writable', False),
        ('docs/linux.md', 'Run `LAS Recomp/lasrecomp` from the tarball.', False),
        ('docs/linux.md', 'LAS Recomp runs on Linux.  <!-- old-name-ok -->', False),
        ('notes/x.md', 'LAS Recomp notes', False),
        ('third_party/foo/README.md', 'LAS Recomp', False),
        ('tools/nightly_publish.sh', 'cp "$f" "$d/LAS.Recomp-${new#ReAwakening-}"', False),
        ('runtime/ui/update_tags.h', 'for (const char *prefix : {"LAS.Recomp-", "ReAwakening-"}) {', False),
    ]
    bad = [(p, l, want) for p, l, want in cases if one(p, l) != want]
    for p, l, want in bad:
        print(f'FAIL {p}: {l!r}: expected {"flagged" if want else "allowed"}')
    print(f'check_old_name: {len(cases) - len(bad)} of {len(cases)} cases right')
    return 1 if bad else 0


def main():
    if sys.argv[1:] == ['--self-test']:
        return self_test()
    rng = sys.argv[1] if len(sys.argv) > 1 else 'origin/develop...HEAD'
    diff = subprocess.run(['git', 'diff', '-U0', '--no-color', '--no-ext-diff', rng], capture_output=True, text=True,
                          check=True).stdout
    found = problems(diff)
    for path, n, text in found:
        print(f'{path}:{n}: the old name: {text}')
    if found:
        print(f'\n{len(found)} added line(s) say "{OLD}" where players read it: the app is ReAwakening now (#926).\n'
              'Kept on purpose (folders, LAS Recomp.app, logs)? Add old-name-ok to the line, or see the top of '
              'tools/check_old_name.py.')
        return 1
    print(f'check_old_name: no new "{OLD}" in player-facing text ({rng})')
    return 0


if __name__ == '__main__':
    sys.exit(main())
