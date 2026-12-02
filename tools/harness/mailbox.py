"""File mailbox to the in-game harness (mod_dev/lua/ge/extensions/hwTrafficDev/harness.lua).

The game polls <user>/settings/hwTraffic/harness/inbox/<n>.json every 0.25 s and answers in outbox/<n>.json.
Every file is written to a temp name and renamed, so neither side reads half a file.
"""
import json
import os
import time

SUBDIR = os.path.join('settings', 'hwTraffic', 'harness')


class HarnessError(RuntimeError):
    pass


def write_atomic(path, text):
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    for i in range(50):   # Windows: the target may be open in the reader for a moment (WinError 5)
        try:
            os.replace(tmp, path)
            return
        except PermissionError:
            if i == 49:
                raise
            time.sleep(0.02)


def find_harness_dir(user_root, timeout=0):
    """The harness dir: <user_root>/settings/hwTraffic/harness, or the same under a version folder
    (<user_root>/current/..., <user_root>/0.xx/...) when BeamNG nests the user folder. Waits for hello.json."""
    t_end = time.time() + timeout
    while True:
        cands = [os.path.join(user_root, SUBDIR)]
        if os.path.isdir(user_root):
            for d in sorted(os.listdir(user_root)):
                cands.append(os.path.join(user_root, d, SUBDIR))
        for c in cands:
            if os.path.isfile(os.path.join(c, 'hello.json')):
                return c
        if time.time() >= t_end:
            return None
        time.sleep(0.5)


class Mailbox:
    def __init__(self, hdir, run_id):
        self.dir = hdir
        self.run_id = run_id
        self.seq = 0
        for sub in ('inbox', 'outbox', 'runs'):
            os.makedirs(os.path.join(hdir, sub), exist_ok=True)
        # a new run: old commands and replies would confuse the sequence
        for sub in ('inbox', 'outbox'):
            for f in os.listdir(os.path.join(hdir, sub)):
                os.remove(os.path.join(hdir, sub, f))
        write_atomic(os.path.join(hdir, 'key.txt'), run_id)

    @property
    def run_dir(self):
        return os.path.join(self.dir, 'runs', self.run_id)

    def heartbeat(self):
        p = os.path.join(self.dir, 'heartbeat.json')
        try:
            with open(p, encoding='utf-8') as f:
                hb = json.load(f)
        except (OSError, ValueError):
            return None
        hb['_age_s'] = time.time() - os.path.getmtime(p)
        return hb

    def wait_heartbeat(self, timeout=120, check=None):
        """Waits for a heartbeat of this run (and check(hb) true). Returns it or raises."""
        t_end = time.time() + timeout
        last = None
        while time.time() < t_end:
            hb = self.heartbeat()
            if hb and hb.get('run') == self.run_id and hb['_age_s'] < 5:
                last = hb
                if check is None or check(hb):
                    return hb
            time.sleep(0.5)
        raise HarnessError(f'no heartbeat{" passing the check" if check else ""} within {timeout} s; last: {last}')

    def send(self, cmd, timeout=30, **args):
        self.seq += 1
        n = self.seq
        msg = dict(args, key=self.run_id, cmd=cmd)
        write_atomic(os.path.join(self.dir, 'inbox', f'{n}.json'), json.dumps(msg))
        out = os.path.join(self.dir, 'outbox', f'{n}.json')
        t_end = time.time() + timeout
        while time.time() < t_end:
            if os.path.isfile(out):
                try:
                    with open(out, encoding='utf-8') as f:
                        reply = json.load(f)
                except ValueError:
                    time.sleep(0.05)
                    continue
                os.remove(out)
                return reply
            time.sleep(0.05)
        raise HarnessError(f'no reply to {cmd} (#{n}) within {timeout} s')

    def call(self, cmd, timeout=30, **args):
        """send() that raises when the reply is not ok."""
        r = self.send(cmd, timeout=timeout, **args)
        if not r.get('ok'):
            raise HarnessError(f'{cmd} failed: {r.get("err") or r}')
        return r

    def close(self):
        """Deletes the key: the harness stops taking commands and writing heartbeats."""
        try:
            os.remove(os.path.join(self.dir, 'key.txt'))
        except OSError:
            pass
