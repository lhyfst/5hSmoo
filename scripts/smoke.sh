#!/bin/bash
# Offline smoke test: uses the built `smoo` against synthetic Codex executables in a throw-away data dir.
# Never reads or writes your real configuration, never contacts a real Codex (QWS_REQUIRE_FAKE=1).
# Usage: scripts/smoke.sh [path/to/smoo]   (default .build/debug/smoo)
set -euo pipefail
cd "$(dirname "$0")/.."

SMOO="${1:-.build/debug/smoo}"
WORK="${QWS_SMOKE_DIR:-.build/smoke}"
mkdir -p "$WORK"
RUN="$(mktemp -d "$(cd "$WORK" && pwd)/run.XXXXXX")"
mkdir -p "$RUN/home" "$RUN/codex-home"
export QWS_HOME="$RUN/home" CODEX_HOME="$RUN/codex-home"
export QWS_CODEX="${QWS_SMOKE_CODEX:-$PWD/tools/fake-codex/codex}"
if [[ ! -x "$QWS_CODEX" || ! "$QWS_CODEX" -ef "$PWD/tools/fake-codex/codex" ]]; then
  echo 'smoke: only the bundled fake Codex may run' >&2; exit 1
fi
unset OPENAI_API_KEY CODEX_API_KEY OPENAI_BASE_URL
export QWS_REQUIRE_FAKE=1
export QWS_FAKE_STATE="$RUN/fake-state.json"
export QWS_FAKE_LOG="$RUN/fake-exec.log"

fail() { echo "smoke: FAIL — $*" >&2; exit 1; }
# Reads one value from JSON on stdin by a dotted path ("profiles.0.refreshTimes"); prints it as Python repr.
json() { python3 -c 'import json,sys
d=json.load(sys.stdin)
for k in sys.argv[1].split("."):
    d = d[int(k)] if isinstance(d, list) else d[k]
print(d)' "$1"; }

echo "smoke: $SMOO against fake Codex in $RUN"
# Exercise a path with spaces. Generated commands resolve smoo to this exact binary, never one on the host.
mkdir -p "$RUN/CLI tools"
ln -s "$(cd "$(dirname "$SMOO")" && pwd)/$(basename "$SMOO")" "$RUN/CLI tools/smoo"
SMOO="$RUN/CLI tools/smoo"
export PATH="$RUN/CLI tools:$PATH"

# Real CLI invocations only. No eval: parse generated shell-quoted commands into argument lists.
python3 - "$SMOO" <<'PY'
import json, os, shlex, subprocess, sys
from pathlib import Path
smoo = sys.argv[1]
def run_json(argv, code=0, env=None):
    p = subprocess.run([*argv, '--json'], text=True, capture_output=True, env=env)
    assert p.returncode == code, (argv, p.returncode, p.stdout, p.stderr)
    return json.loads(p.stdout)

def cli(*args, **kwargs): return run_json([smoo, *args], **kwargs)

mhome = Path(os.environ['QWS_HOME']).parent / 'opening-mode'
menv = dict(os.environ, QWS_HOME=str(mhome))
mode = ['--mode', 'automatic', '--continuation', 'on', '--hours', '22:00-06:00']
preview = cli('plan', 'preview', *mode, env=menv)
assert preview['opening']['restricted'] and not preview['applied'] and not preview['backgroundRequests']
cli('plan', 'apply', *mode, '--expect-revision', '0', code=2, env=menv)
cli('plan', 'apply', *mode, '--confirm', code=2, env=menv)
cli('plan', 'preview', *mode[:-1], '22:00-22:00', code=2, env=menv)
assert not (mhome / 'config.json').exists()
command = shlex.split(preview['applyCommand'])
assert command[:3] == ['smoo', 'plan', 'apply']
saved = run_json(command, env=menv)
assert saved['opening'] == preview['opening'] and saved['revision'] == 1 and saved['autoContinueOn']
run_json(command, code=3, env=menv)
assert cli('plan', 'show', env=menv)['profiles'] == []
assert cli('status', '--offline', env=menv)['opening']['mode'] == 'automatic'
cli('plan', 'apply', '--open', '05:00,20:00', '--continue-at', '20:00', env=menv)
before_mode = cli('plan', 'show', env=menv)
assert before_mode['opening']['mode'] == 'automatic'
change = cli('plan', 'preview', '--mode', 'scheduled', '--missed', 'skip', '--resume', 'every', '--continuation', 'off', env=menv)
assert run_json(shlex.split(change['applyCommand']), env=menv)['opening']['missed'] == 'skip'
after_mode = cli('plan', 'show', env=menv)
assert not after_mode['autoContinueOn'] and after_mode['profiles'] == before_mode['profiles']
assert not (mhome / 'anchors.json').exists()

def apply_command(preview):
    argv = shlex.split(preview['applyCommand'])
    assert argv[:3] == ['smoo', 'plan', 'apply'] and '--continue-at' in argv
    assert '--open' in argv and '--refresh' not in argv
    assert argv[argv.index('--expect-revision') + 1] == str(preview['revision'])
    return argv

for lang, usage in [('zh', '用法：smoo'), ('en', 'Usage: smoo')]:
    env = dict(os.environ, QWS_LANG=lang)
    help_text = subprocess.check_output([smoo, 'help'], text=True, env=env)
    assert help_text.startswith('smoo —') and usage in help_text and 'smoo plan preview' in help_text and 'qws ' not in help_text, help_text
    for args in [[], ['help'], ['--help'], ['-h']]:
        help_json = cli(*args, env=env)
        assert help_text == help_json['help'] + '\n' and help_json['version'] == cli('version', env=env)['version']
    error = subprocess.run([smoo, 'invalid-command'], text=True, capture_output=True, env=env)
    assert error.returncode == 2 and error.stderr.startswith('smoo: ') and 'smoo help' in error.stderr, error.stderr
assert cli('invalid-command', code=2)['error']['code'] == 'usage.unknown_command'
assert cli('version')['version'] == subprocess.check_output([smoo, '--version'], text=True).strip()
assert cli('plan', 'show')['profiles'] == []
assert all(s['meanUsedPercent'] is None and s['meanRemainingPercent'] is None for s in cli('usage')['slots'])
listing = cli('profile', 'list')
assert listing['activeProfileID'] is None and listing['windows'] == []
assert [(p['id'], p['isTemplate']) for p in listing['profiles']] == [('standard-day', True)]

blocks = '08:00-12:00,13:00-18:00,18:00-23:00'
opens = ['05:00', '10:00', '15:00', '20:00']
ends = ['01:00', '10:00', '15:00', '20:00']
assert listing['profiles'][0]['openingTimes'] == opens and listing['profiles'][0]['refreshTimes'] == ends
assert [(b['start'], b['end']) for b in listing['profiles'][0]['workBlocks']] == [tuple(b.split('-')) for b in blocks.split(',')]
current = cli('plan', 'apply', '--name', "A's plan", '--blocks', blocks, '--open', ','.join(opens[:-1]), '--continue-at', '05:00,15:00')
custom = current['profile']; assert custom['continueAt'] == ['05:00', '15:00']
assert [(p['time'], p['kind'], p['mode']) for p in current['points']] == [
    ('05:00', 'preOpen', 'openAndContinue'), ('10:00', 'relay', 'openOnly'),
    ('15:00', 'relay', 'openAndContinue'), ('20:00', 'refreshOnly', 'noOpening')]
assert [w['start'] for w in current['windows']] == custom['openingTimes'] == opens[:-1]
for opt in ['--open', '--refresh', '--continue-at']:
    for bad in ['24:00', '05::00', '05:00,', 'not-a-time', '']:
        assert cli('plan', 'apply', opt, bad, code=2)['error']['code'] == 'usage.plan'
    code = 'usage.plan' if opt == '--continue-at' else 'plan.invalid'
    assert cli('plan', 'apply', opt, '05:00,5:00', code=2)['error']['code'] == code
assert cli('plan', 'apply', '--open', 'none', '--refresh', '10:00', code=2)['error']['code'] == 'usage.plan'
assert cli('plan', 'apply', '--open', 'none', '--recommend', code=2)['error']['code'] == 'usage.plan'
assert cli('plan', 'apply', '--continue-at', '20:00', code=2)['error']['code'] == 'usage.plan'
assert cli('plan', 'apply', '--continue', '15:00', code=2)['error']['code'] == 'usage.continue_replaced'
close = cli('plan', 'preview', '--open', '21:00,01:30')
assert any(n['code'] == 'spacing.tight' for n in close['notes'])
boundary = cli('plan', 'preview', '--open', '23:59,00:00', '--continue-at', '23:59')
assert [(w['start'], w['refresh']) for w in boundary['windows']] == [('00:00', '05:00'), ('23:59', '04:59')]
assert cli('plan', 'show')['revision'] == current['revision']

tail = cli('plan', 'preview', '--open', ','.join(reversed(opens)), '--continue-at', '20:00', '--name', custom['name'])
assert tail['profile']['openingTimes'] == opens and tail['profile']['refreshTimes'] == ends
assert [(w['start'], w['refresh'], w['mode']) for w in tail['windows']] == [
    (t, end, 'openAndContinue' if t == '20:00' else 'openOnly') for t, end in zip(opens, ends[1:] + ends[:1])]
assert next(p for p in tail['points'] if p['time'] == '01:00')['kind'] == 'refreshOnly'
legacy = cli('plan', 'preview', '--refresh', ','.join(ends), '--continue-at', '20:00')
assert legacy['profile'] == tail['profile'] and legacy['windows'] == tail['windows']
assert cli('plan', 'show')['profiles'][0] == custom, 'preview must not save'
cmd = apply_command(tail)
# Two clients apply the same preview: exactly one wins; the stale write is rejected.
writes = [subprocess.Popen([*cmd, '--json'], text=True, stdout=subprocess.PIPE) for _ in range(2)]
outcomes = [(json.loads(p.communicate()[0]), p.returncode) for p in writes]
assert sorted(code for _, code in outcomes) == [0, 3], outcomes
assert next(out for out, code in outcomes if code == 3)['error']['code'] == 'config.revision_conflict'
tail = cli('plan', 'show')['profiles'][0]
assert tail['continueAt'] == ['20:00'] and tail['name'] == custom['name']
assert cli('plan', 'preview', '--open', '05:00,10:00,15:00,20:30')['profile']['continueAt'] == [], 'a moved opening loses its mark'
assert cli('plan', 'preview', '--open', ','.join(opens[1:]))['profile']['continueAt'] == ['20:00'], 'unchanged openings retain their own marks'
assert cli('plan', 'preview', '--continue-at', 'none')['profile']['continueAt'] == []
empty = cli('plan', 'preview', '--open', 'none')
assert empty['windows'] == empty['points'] == empty['profile']['continueAt'] == empty['profile']['refreshTimes'] == []
assert '--open none --continue-at none' in empty['applyCommand']
for lang, mode, marked in [('zh', '开窗', '开窗＋继续'), ('en', 'Open', 'Open + continue')]:
    shown = subprocess.check_output([smoo, 'plan', 'show'], env=dict(os.environ, QWS_LANG=lang), text=True)
    expected = [f'{t} · {marked if t == "20:00" else mode}' for t in opens]
    assert [line.strip() for line in shown.splitlines() if ' · ' in line] == expected, shown
    assert '01:00' not in shown, shown

assert cli('profile', 'new', 'Copy', '--copy')['profile']['continueAt'] == tail['continueAt']
assert cli('profile', 'use', 'standard-day')['activeProfileID'] == 'standard-day'
standard = cli('plan', 'apply', '--name', 'Edited template', '--refresh', '08:00')['profile']
assert standard['id'] == 'standard-day' and standard['continueAt'] == []
cli('profile', 'use', custom['id']); cli('profile', 'use', 'standard-day')
items = cli('profile', 'list')['profiles']
assert not any(p['isTemplate'] for p in items)
assert next(p for p in items if p['id'] == 'standard-day')['refreshTimes'] == ['08:00']
cli('profile', 'use', custom['id'])
assert next(p for p in cli('plan', 'show')['profiles'] if p['id'] == custom['id']) == tail
# A manual save with a tight gap must succeed, not just preview; keep work blocks for the redaction check.
assert any(n['code'] == 'spacing.tight' for n in cli('plan', 'apply', '--open', '21:00,01:30')['notes'])
rec = cli('plan', 'recommend', '--blocks', '09:00-13:00,19:00-23:00')
assert rec['openingTimes'] == ['06:00', '16:00'] and rec['anchorTimes'] == ['06:00', '16:00'] and rec['refreshTimes'] == ['11:00', '21:00']
# previewCommand remains an argument string; applyCommand must be directly executable on PATH.
preview = cli(*shlex.split(rec['previewCommand']))
assert preview['profile']['openingTimes'] == rec['openingTimes']
applied = run_json(apply_command(preview))
assert applied['profile'] == preview['profile'] and applied['revision'] == preview['revision'] + 1
assert run_json(apply_command(preview), code=3)['error']['code'] == 'config.revision_conflict'
# Render the recommendation the same way as the resulting preview, including any mark kept at the same clock time.
cli('plan', 'apply', '--open', '06:00', '--continue-at', '06:00')
for lang, labels, prefix in [('zh', ['06:00 · 开窗＋继续', '16:00 · 开窗'], '预览：'),
                             ('en', ['06:00 · Open + continue', '16:00 · Open'], 'Preview: ')]:
    env = dict(os.environ, QWS_LANG=lang)
    shown = subprocess.check_output([smoo, 'plan', 'recommend', '--blocks', '09:00-13:00,19:00-23:00'], env=env, text=True)
    assert [s.strip() for s in shown.splitlines() if ' · ' in s] == labels, shown
    assert any(s.startswith(prefix + 'smoo plan preview ') for s in shown.splitlines()), shown

# Read-only app-server fixture with real turn durations, which the bundled single-turn fake omits.
from datetime import datetime, timedelta, timezone
root = Path(os.environ['QWS_HOME']).parent
habit_home = root / 'habit-home'; habit_home.mkdir()
fake = root / 'habit-codex'
fake.write_text('''#!/usr/bin/env python3
import json, os, sys
assert sys.argv[1:] == ['app-server']
turns = json.load(open(os.environ['QWS_FAKE_STATE']))
for line in sys.stdin:
    msg = json.loads(line)
    if 'id' not in msg: continue
    method = msg['method']
    if method == 'initialize': result = {'userAgent': 'smoke'}
    elif method == 'thread/list': result = {'data': [{'id': 'synthetic'}]}
    elif method == 'thread/turns/list' and msg['params']['itemsView'] == 'notLoaded': result = {'data': turns}
    else: raise AssertionError(method)
    print(json.dumps({'id': msg['id'], 'jsonrpc': '2.0', 'result': result}), flush=True)
''')
fake.chmod(0o700)
now = datetime.now(timezone.utc)
turns = []
for day in range(1, 4):
    for hour in [9, 10, 11, 12, 19, 20, 21, 22]:
        for minute in [10, 40]:
            start = (now - timedelta(days=day)).replace(hour=hour, minute=minute, second=0, microsecond=0)
            turns.append({'startedAt': int(start.timestamp()), 'durationMs': 300_000})
state = root / 'habit-state.json'; state.write_text(json.dumps(turns))
henv = dict(os.environ, QWS_HOME=str(habit_home), QWS_CODEX=str(fake), QWS_FAKE_STATE=str(state))
def habitcli(sub, *args, code=0): return cli('plan', sub, *args, code=code, env=henv)
def block_strings(profile): return [b['start'] + '-' + b['end'] for b in profile['workBlocks']]
for sub, flags in [('recommend', []), ('preview', ['--recommend']), ('apply', ['--recommend'])]:
    assert habitcli(sub, *flags, '--habit', '--habit-scope', 'work', code=2)['error']['code'] == 'habit.no_work_blocks'
    assert habitcli(sub, *flags, '--habit-scope', 'work', code=2)['error']['code'] == 'usage.plan'
    assert habitcli(sub, *flags, '--habit', '--habit-scope', 'other', code=2)['error']['code'] == 'usage.plan'
    assert habitcli(sub, *flags, '--habit', '--days', 'bad', code=2)['error']['code'] == 'usage.plan'
    assert habitcli(sub, *flags, '--habit', '--blocks', '', code=2)['error']['code'] == 'usage.plan'
assert habitcli('show')['profiles'] == []
for sub, flags, source in [('apply', ['--open', '04:00'], 'workTime'),
                           ('apply', ['--expect-revision', '0'], 'workTime'),
                           ('apply', ['--open', '04:00', '--expect-revision', '0'], 'unknown'),
                           ('preview', ['--open', '04:00', '--expect-revision', '0'], 'workTime'),
                           ('apply', ['--open', '04:00', '--expect-revision', '0', '--recommend'], 'workTime')]:
    assert habitcli(sub, *flags, '--from-recommendation', source, code=2)['error']['code'] == 'usage.plan'
day, night = '08:00-14:00', '18:00-24:00'
busy = {day: '09:00-13:00', night: '19:00-23:00'}
initial = habitcli('apply', '--blocks', day, '--open', '04:00', '--timezone', 'UTC')
for flags, scope, expected_samples, expected_blocks, explicit in [
    ([], 'all', 48, day, False),
    (['--habit-scope', 'work'], 'work', 24, day, False),
    (['--habit-scope', 'work', '--blocks', night], 'work', 24, night, True),
    (['--habit-scope', 'all', '--blocks', 'none'], 'all', 48, 'none', True),
]:
    rec = habitcli('recommend', '--habit', '--days', '7', *flags)
    a = rec['habitAnalysis']; b = [] if expected_blocks == 'none' else [expected_blocks]
    assert (a['scope'], a['days'], a['activeDays'], a['sampleCount']) == (scope, 7, 3, expected_samples), a
    assert a['filterBlocks'] == (b if scope == 'work' else [])
    assert a['inferredBlocks'] == ([busy[expected_blocks]] if scope == 'work' else list(busy.values()))
    if scope == 'all': assert rec['openingTimes'] == ['06:00', '16:00']
    assert rec['modelWorkBlocks'] == a['inferredBlocks'] and rec['workBlocks'] == b and rec['writesWorkBlocks'] == explicit
    argv = shlex.split(rec['previewCommand']); assert argv[:2] == ['plan', 'preview']
    preview = habitcli(*argv[1:]); assert preview['habitAnalysis'] == a and preview['writesWorkBlocks'] == explicit
    assert block_strings(preview['profile']) == b and preview['profile']['openingTimes'] == rec['openingTimes']
    assert ('--blocks' in apply_command(preview)) == explicit
    assert preview['profile']['recommendationSource'] == ('habitWorkHours' if scope == 'work' else 'habitAllDay')
shifted = habitcli('preview', '--recommend', '--habit', '--habit-scope', 'work', '--timezone', 'Etc/GMT-2')['habitAnalysis']
assert shifted['sampleCount'] == 18 and shifted['inferredBlocks'] == ['11:00-14:00'], shifted
assert habitcli('show')['revision'] == initial['revision'], 'recommend and preview are read-only'
for sub, flags in [('recommend', []), ('preview', ['--recommend']), ('apply', ['--recommend'])]:
    short = habitcli(sub, '--habit', '--habit-scope', 'work', '--blocks', '09:00-09:30', *flags, code=1)
    assert short['error']['code'] == 'habit.not_enough'
    assert (short['habitAnalysis']['activeDays'], short['habitAnalysis']['sampleCount']) == (3, 3)
    assert habitcli(sub, '--habit', '--habit-scope', 'work', '--blocks', 'none', *flags, code=2)['error']['code'] == 'habit.no_work_blocks'
assert habitcli('show')['revision'] == initial['revision']
for flags, expected_blocks in [([], day), (['--blocks', night], night)]:
    applied = habitcli('apply', '--recommend', '--habit', '--habit-scope', 'work', *flags)
    assert applied['habitAnalysis']['filterBlocks'] == [expected_blocks] and applied['writesWorkBlocks'] == bool(flags)
    assert block_strings(applied['profile']) == [expected_blocks] and habitcli('show')['profiles'][0] == applied['profile']
    assert applied['profile']['recommendationSource'] == 'habitWorkHours'
# Matching openings do not pick a source. Explicit adoption can replace it even for identical results.
assert habitcli('apply', '--name', 'Same plan')['profile']['recommendationSource'] == 'habitWorkHours'
assert habitcli('apply', '--open', '04:00')['profile'].get('recommendationSource') is None
same = habitcli('apply', '--recommend', '--blocks', ','.join(busy.values()))['profile']
assert same['openingTimes'] == ['06:00', '16:00'] and same['recommendationSource'] == 'workTime'
preview = habitcli('preview', '--recommend', '--habit')
assert preview['profile']['openingTimes'] == same['openingTimes'] and preview['profile']['recommendationSource'] == 'habitAllDay'
assert habitcli('show')['profiles'][0] == same, 'preview must not adopt the source'
state.write_text('[]')  # the original analysis is no longer available
adopted = run_json(apply_command(preview), env=henv)['profile']
assert adopted == preview['profile'], 'apply the exact reviewed openings and source without rereading activity'
assert habitcli('apply', '--blocks', day)['profile'].get('recommendationSource') is None
for lang, sample_message in [('zh', '0 天、0 个回合'), ('en', '0 active days and 0 turns')]:
    command = [smoo, 'plan', 'recommend', '--habit', '--habit-scope', 'work']
    p = subprocess.run(command, text=True, capture_output=True, env=dict(henv, QWS_LANG=lang))
    assert p.returncode == 1 and sample_message in p.stderr and day in p.stderr, p.stderr

# Old end-of-window marks cannot authorize an opening, even when the clock time is also a real opening.
home = root / 'Library' / 'Application Support' / 'QuotaWindowScheduler'
home.mkdir(parents=True); env = dict(os.environ, QWS_HOME=str(home)); cfg = home / 'config.json'
old_mark = {'id':'old', 'name':'Legacy', 'refreshTimes':['11:00','16:00'], 'continueAfter':['06:00','11:00']}
since = '2001-01-01T00:00:00Z'
cfg.write_text(json.dumps({'revision':12, 'profiles':[old_mark], 'activeProfileID':'old', 'codexPath':os.environ['QWS_CODEX'],
                           'automation':{'autoContinue':True, 'autoContinueSince':since}}))
legacy = cli('plan', 'show', env=env)
assert legacy['revision'] == 12 and legacy['activeProfileID'] == 'old'
saved = legacy['profiles'][0]
assert saved['continueAt'] == [] and saved['openingTimes'] == ['06:00','11:00'] and 'continueAfter' not in saved
# The configured fallback is itself a fake: even on a regression this check need not run a real Codex.
missing = dict(env, QWS_CODEX=str(root / 'missing-codex'))
assert cli('threads', code=4, env=missing)['error']['code'] == 'codex.unavailable'
cli('continue', 'on', env=env); assert json.loads(cfg.read_text())['automation']['autoContinueSince'] == since
cli('continue', 'off', env=env); cli('continue', 'on', env=env)
assert json.loads(cfg.read_text())['automation']['autoContinueSince'] != since

# Floating estimates from a synthetic cached weekly reading never become a fixed reset in status.
reading = {'readAt': '2026-12-01T07:00:00Z', 'limitReached':False, 'weekly':{'usedPercent':0, 'windowMinutes':10080, 'resetsAt':'2026-12-08T07:00:00Z'}}
(home / 'state.json').write_text(json.dumps({'installSalt':'smoke-only', 'recentReadings':[reading]}))
assert cli('status', '--offline', env=env)['weeklyReset'] == {'kind':'floating', 'resetsAt':None}
PY

# Status really read the fake (not a cache) and reports the shared send verdict (review 12-26 v3: the smoke test
# used to pass even when the runtime was unusable).
STATUS="$("$SMOO" status --json)" || fail "status"
[[ "$(echo "$STATUS" | json source)" == "live" ]] || fail "status did not read the fake runtime live"
[[ "$(echo "$STATUS" | json account.type)" == "chatgpt" ]] || fail "unexpected account type from the fake runtime"
echo "$STATUS" | json automation.canSend >/dev/null || fail "status JSON contract"
[[ "$(echo "$STATUS" | json weeklyReset.kind)" == "fixed" ]] || fail "fixed weekly evidence"
"$SMOO" doctor --redact >/dev/null || fail "doctor --redact"
REDACTED="$("$SMOO" doctor --redact --json)"
python3 -c 'import json, sys
d = json.load(sys.stdin)
assert d["smoo"] == sys.argv[1] and "qws" not in d
assert d["workBlocks"] == "2" and all(block not in str(d) for block in ("09:00-13:00", "19:00-23:00"))' "$("$SMOO" --version)" <<< "$REDACTED" || fail "redacted version / schedule"

# Dry run reads twice (~25 s), must report a dry run and must send nothing.
if [[ "${QWS_SMOKE_FAST:-0}" != "1" ]]; then
  DRY="$("$SMOO" anchor --dry-run --json)" || fail "anchor --dry-run exited non-zero"
  [[ "$(echo "$DRY" | json outcome)" == "dry_run" ]] || fail "dry run outcome: $(echo "$DRY" | json outcome)"
  [[ ! -s "$QWS_FAKE_LOG" ]] || fail "dry run reached exec"
fi

# Simulation is fully offline.
"$SMOO" simulate --scenario heavy-alwayson --strategy natural,targets --days 7 --json >/dev/null || fail "simulate"

# Changing settings alone never dispatches a continuation or a tiny opener.
"$SMOO" continue on --hours 24 --json >/dev/null || fail "continue on"
[[ "$("$SMOO" continue status --json | json autoContinue)" == "True" ]] || fail "continue status"
"$SMOO" continue off --json >/dev/null || fail "continue off"
[[ ! -s "$QWS_FAKE_LOG" ]] || fail "configuration or read-only command reached the sender"

# Manual opening is separate consent. The bundled fake counts exactly one tiny request, never a thread message.
if [[ "${QWS_SMOKE_FAST:-0}" != "1" ]]; then
  printf '{"allowExec":true}\n' > "$QWS_FAKE_STATE"
  OPEN="$("$SMOO" anchor --yes --json)" || fail "manual fake opening"
  [[ "$(echo "$OPEN" | json attempt.status)" == "confirmed" ]] || fail "manual opening not confirmed"
  python3 - "$QWS_FAKE_LOG" <<'PY'
from pathlib import Path
import sys
lines = Path(sys.argv[1]).read_text().splitlines()
assert len(lines) == 1 and ' exec ' in lines[0] and lines[0].endswith('Reply with OK.'), lines
PY
fi

echo "smoke: OK"
