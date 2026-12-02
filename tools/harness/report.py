"""Writes report.json (everything) and report.md (what an agent reads first) for one run folder, and finds the
baseline to compare with (the last passing, valid run of the same suite)."""
import json
import os
from collections import Counter

from harness import checkers

PASS, FAIL, INVALID, REFUSED = 0, 1, 2, 3
VERDICT = {PASS: 'PASS', FAIL: 'FAIL', INVALID: 'INVALID', REFUSED: 'REFUSED'}


def read(path):
    """The checks of a run folder (or report.json)."""
    p = os.path.join(path, 'report.json') if os.path.isdir(path) else path
    with open(p, encoding='utf-8') as f:
        return json.load(f).get('checks')


def read_meta(path):
    p = os.path.join(path, 'report.json')
    if os.path.isfile(p):
        with open(p, encoding='utf-8') as f:
            r = json.load(f)
        m = r.get('meta') or {}
        m['steps'] = r.get('steps')
        return m
    return {'run': os.path.basename(os.path.abspath(path))}


def find_baseline(runs_dir, suite, exclude=None):
    if not os.path.isdir(runs_dir):
        return None
    for name in sorted(os.listdir(runs_dir), reverse=True):
        if name == exclude:
            continue
        p = os.path.join(runs_dir, name, 'report.json')
        if not os.path.isfile(p):
            continue
        try:
            with open(p, encoding='utf-8') as f:
                r = json.load(f)
        except ValueError:
            continue
        if (r.get('meta') or {}).get('suite') == suite and r.get('verdict') == 'PASS':
            c = r.get('checks')
            c['_run'] = name
            return c
    return None


def log_errors(out_dir):
    """E lines of the mod's log and Lua errors mentioning hwTraffic in beamng.log, counted by message."""
    errs = Counter()
    p = os.path.join(out_dir, 'log.jsonl')
    if os.path.isfile(p):
        with open(p, encoding='utf-8', errors='replace') as f:
            for line in f:
                try:
                    l = json.loads(line)
                except ValueError:
                    continue
                if l.get('lvl') == 'E':
                    errs[f'{l.get("mod")}: {str(l.get("msg"))[:200]}'] += 1
    p = os.path.join(out_dir, 'beamng.log')
    if os.path.isfile(p):
        with open(p, encoding='utf-8', errors='replace') as f:
            for line in f:
                if ('hwTraffic' in line) and ('|E|' in line or 'error' in line.lower()):
                    errs['beamng.log: ' + line.strip()[-200:]] += 1
    return errs


def write(out_dir, meta, checks, baseline, steps=None):
    meta = dict(meta)
    meta.pop('steps', None)
    errs = log_errors(out_dir)
    d = checkers.diff(checks, baseline) if checks else {}
    if meta.get('refused'):
        code = REFUSED
    elif meta.get('crashed') or not checks or not checks['validity']['valid']:
        code = INVALID
    elif errs or any(v['status'] == 'regressed' for v in d.values()):
        code = FAIL
    else:
        code = PASS
    rep = {'verdict': VERDICT[code], 'meta': meta, 'checks': checks, 'diff': d,
           'baseline_run': baseline and baseline.get('_run'), 'log_errors': errs.most_common(20), 'steps': steps}
    with open(os.path.join(out_dir, 'report.json'), 'w', encoding='utf-8') as f:
        json.dump(rep, f, indent=1, default=str)
    with open(os.path.join(out_dir, 'report.md'), 'w', encoding='utf-8') as f:
        f.write(markdown(rep))
    return code


def _fmt(v):
    return '-' if v is None else (f'{v:g}' if isinstance(v, (int, float)) else str(v))


def markdown(rep):
    m = rep['meta']
    lines = [f'# {VERDICT_LINE(rep)}', '',
             f'run `{m.get("run")}` · suite `{m.get("suite")}` · code `{m.get("sha")}` ({m.get("branch")}) · '
             f'mod {m.get("version")} · baseline `{rep.get("baseline_run") or "none"}`', '']
    if m.get('refused'):
        lines += [f'Refused: {m["refused"]}', '']
        return '\n'.join(lines)
    if m.get('crashed'):
        lines += [f'**Run failed:** {m["crashed"]}', '']
    c = rep.get('checks')
    if c:
        v = c['validity']
        lines += [f'Ready time {v["ready_s"]} s of {v["span_s"]} s · fps p50 {_fmt(v["fps_p50"])}, p5 {_fmt(v["fps_p05"])}'
                  + ('' if v['valid'] else ' · **invalid: ' + '; '.join(v['reasons']) + '**'), '']
        lines += ['| check | value | unit | baseline | status | sample |', '| --- | --- | --- | --- | --- | --- |']
        for name, x in c['metrics'].items():
            dd = rep['diff'].get(name, {})
            lines.append(f'| {name} | {_fmt(x["value"])} | {x["unit"]} | {_fmt(dd.get("baseline"))} | '
                         f'{dd.get("status", "-")} | n={_fmt(x.get("n"))} |')
        lines.append('')
        for name, x in c['metrics'].items():
            if x.get('events'):
                lines.append(f'**{name}**: {x["count"]} events; worst:')
                for e in x['events'][:5]:
                    lines.append('- ' + ', '.join(f'{k} {_fmt(v)}' for k, v in e.items() if k != 'severity'))
                lines.append('')
    if rep.get('log_errors'):
        lines += ['**Errors in the logs**', '']
        lines += [f'- {n} x {msg}' for msg, n in rep['log_errors'][:10]]
        lines.append('')
    return '\n'.join(lines)


def VERDICT_LINE(rep):  # noqa: N802 - reads like a constant in the template
    regs = [k for k, v in (rep.get('diff') or {}).items() if v['status'] == 'regressed']
    tail = f': regressed {", ".join(regs)}' if regs else ''
    return f'{rep["verdict"]}{tail}'
