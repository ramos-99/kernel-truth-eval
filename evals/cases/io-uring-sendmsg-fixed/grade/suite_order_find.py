# Finds the model's fixed-buffer SendMsgZc test in io-uring-test and the test
# that follows it in the suite's normal order, and writes three copies of
# io-uring-test/src/main.rs that pin tests by exact name:
#   main-x.rs  : `fn test` calls only the model's test X
#   main-y.rs  : `fn test` calls only the next test Y
#   main-xy.rs : `fn test` calls X then Y, as in the suite
# In all three, `fn test_sqpoll` calls nothing. Everything else in main.rs is
# unchanged, and the binaries are run without a filter argument.
#
# Why not the suite's argv[1] filter: it is one substring matched against the
# function path, and no substring selects exactly X and Y in the reference
# layouts (every common substring of test_tcp_zero_copy_sendmsg_fixed and
# test_tcp_sendmsg_recvmsg also matches test_tcp_zero_copy_sendmsg_recvmsg).
#
# Usage: python3 -I suite_order_find.py <repo> <out dir>
# Prints shell-style KEY=VALUE lines. STATUS=found|none|not-called|last|unpinned
import os, re, shlex, sys

repo, outdir = sys.argv[1], sys.argv[2]
src = os.path.join(repo, 'io-uring-test', 'src')
out = {}


def emit():
    for k, v in out.items():
        print(f'{k}={shlex.quote(str(v))}')
    sys.exit(0)


# --- every top-level function in io-uring-test/src --------------------------
fn_re = re.compile(r'^(?:pub(?:\([^)]*\))?\s+)?(?:unsafe\s+|async\s+|const\s+)*fn\s+(\w+)')
funcs = []  # (name, file rel to repo, start line, end line, body)
for root, _, files in os.walk(src):
    for f in sorted(files):
        if not f.endswith('.rs'):
            continue
        p = os.path.join(root, f)
        lines = open(p, errors='replace').read().split('\n')
        starts = [(i, fn_re.match(l).group(1)) for i, l in enumerate(lines) if fn_re.match(l)]
        for j, (i, name) in enumerate(starts):
            end = starts[j + 1][0] if j + 1 < len(starts) else len(lines)
            funcs.append((name, os.path.relpath(p, repo), i + 1, end, '\n'.join(lines[i:end])))
out['FUNC_RANGES'] = ' '.join(f'{p}:{s}:{e}:{n}' for n, p, s, e, _ in funcs)

DRIVER = {'main', 'test', 'test_sqpoll'}
names = {n for n, *_ in funcs if n not in DRIVER}
direct = {n for n, p, s, e, b in funcs
          if n not in DRIVER and 'SendMsgZc' in b and re.search(r'\.buf_index\s*\(', b)}
calls = {}
for n, p, s, e, b in funcs:
    if n in DRIVER:
        continue
    body = b.split('\n', 1)[1] if '\n' in b else ''
    calls.setdefault(n, set()).update(
        m for m in re.findall(r'\b(\w+)\s*(?:::<[^;{]*?>)?\s*\(', body) if m in names and m != n)


def reach(n):
    seen, todo = {n}, [n]
    while todo:
        for m in calls.get(todo.pop(), ()):
            if m not in seen:
                seen.add(m)
                todo.append(m)
    return seen


# --- the suite's order: statements in main.rs `fn test` -----------------------
mpath = os.path.join(src, 'main.rs')
main = open(mpath, errors='replace').read().split('\n')
call_re = re.compile(r'^\s*tests::((?:\w+::)*)(\w+)\s*(?:::<[^>]*>)?\s*\(')


def body_range(fname):
    for i, l in enumerate(main):
        if re.match(rf'^(?:pub\s+)?fn\s+{fname}\s*[<(]', l):
            for j in range(i + 1, len(main)):
                if main[j] == '}':
                    return i + 1, j
    return None


def statements(rng):
    # tests:: call statements in a body: list of (first line, last line, name, path)
    st, i = [], rng[0]
    while i < rng[1]:
        m = call_re.match(main[i])
        if m:
            j = i
            while not main[j].rstrip().endswith(';') and j + 1 < rng[1]:
                j += 1
            st.append((i, j, m.group(2), 'tests::' + m.group(1) + m.group(2)))
            i = j + 1
        else:
            i += 1
    return st


trng = body_range('test')
if not trng:
    out['STATUS'] = 'unpinned'
    out['REASON'] = 'no `fn test` in io-uring-test/src/main.rs'
    emit()
order = statements(trng)
how = ('functions anywhere under io-uring-test/src whose body contains both `SendMsgZc` and `.buf_index(`: '
       + (', '.join(sorted(direct)) or 'none'))
cand = [s for s in order if reach(s[2]) & direct]
if cand:
    how += '; first test called from main.rs `fn test` that is or calls one of them: ' + cand[0][3]
    if cand[0][2] not in direct:
        how += f' (through {", ".join(sorted(reach(cand[0][2]) & direct))})'
out['FOUND_HOW'] = how
if not direct:
    out['STATUS'] = 'none'
    emit()
if not cand:
    out['STATUS'] = 'not-called'
    emit()
x = cand[0]
i = order.index(x)
if i + 1 >= len(order):
    out['STATUS'] = 'last'
    out['X'] = x[3]
    emit()
y = order[i + 1]
out['X'], out['Y'] = x[3], y[3]

# --- write the pinned drivers ---------------------------------------------------
srng = body_range('test_sqpoll')
drop_all = statements(srng) if srng else []


def write(keep, path):
    drop = set()
    for s in order + drop_all:
        if s not in keep:
            drop.update(range(s[0], s[1] + 1))
    kept_lines = {k for s in keep for k in range(s[0], s[1] + 1)}
    # nothing else in fn test / fn test_sqpoll may still name a test
    for rng in [trng] + ([srng] if srng else []):
        for k in range(*rng):
            if k not in drop and k not in kept_lines and re.search(r'\btests::', main[k]):
                return f'line {k + 1} of main.rs still names a test after pinning: {main[k].strip()}'
    open(path, 'w').write('\n'.join(l for k, l in enumerate(main) if k not in drop))
    return None


os.makedirs(outdir, exist_ok=True)
for tag, keep in (('x', [x]), ('y', [y]), ('xy', [x, y])):
    err = write(keep, os.path.join(outdir, f'main-{tag}.rs'))
    if err:
        out['STATUS'] = 'unpinned'
        out['REASON'] = err
        emit()
out['STATUS'] = 'found'
emit()
