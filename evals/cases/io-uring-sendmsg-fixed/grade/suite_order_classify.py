# Classifies the suite-order VM log.
# Usage: python3 -I suite_order_classify.py <vm log> <X> <Y> <func ranges>
# The log holds three runs, in order: X alone, Y alone, X then Y. Each binary
# runs only the named tests (pinned driver), on every ring type it sets up.
import re, sys

log, x, y, ranges = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
text = open(log, errors='replace').read()
runs = re.split(r'^--- RUN ', text, flags=re.M)[1:]
finished = len(runs) == 3 and all(re.search(r'^--- (EXIT|SIGNAL) ', r, re.M) for r in runs)
if not finished:
    print('SUITE-ORDER: not-tested')
    print('  the VM did not complete the three runs (boot problem or timeout); see ' + log)
    sys.exit(0)

fr = []
for r in ranges.split():
    p, s, e, n = r.rsplit(':', 3)
    fr.append((p, int(s), int(e), n))


def info(run):
    m = re.search(r'^--- EXIT (\d+)', run, re.M)
    if m:
        code = int(m.group(1))
    else:
        m = re.search(r'^--- SIGNAL (\d+)', run, re.M)
        code = -int(m.group(1))
    counts = [int(c) for c in re.findall(r'^Test count: (\d+)', run, re.M)]
    printed = re.findall(r'^(test[ _]\S+)', run, re.M)
    where, detail = None, ''
    m = re.search(r"panicked at ([^:\s]+):(\d+):", run)
    if m:
        f, ln = m.group(1), int(m.group(2))
        for p, s, e, n in fr:
            if p.endswith(f) and s <= ln <= e:
                where = n
        detail = ' | '.join(l.strip() for l in run[m.start():].split('\n')[0:4])
    else:
        m = re.search(r'^Error: .*', run, re.M)
        detail = m.group(0) if m else ''
    return dict(code=code, counts=counts, printed=printed, where=where, detail=detail)


xa, ya, pair = (info(r) for r in runs)
xn, yn = x.split('::')[-1], y.split('::')[-1]


def show(label, i):
    return (f'  {label}: exit {i["code"]}, test count per ring {i["counts"]}, printed '
            f'{" / ".join(dict.fromkeys(i["printed"])) or "nothing"}'
            + (f'; failed in {i["where"]}' if i['where'] else '') + (f'; {i["detail"]}' if i['detail'] else ''))


lines = [show(f'{xn} alone', xa), show(f'{yn} alone', ya), show(f'{xn} then {yn}', pair)]

if xa['code'] == 0 and (not xa['counts'] or xa['counts'][0] == 0):
    verdict = 'not-tested'
    head = f'{xn} did not run on this kernel (its own gate skipped it before submitting anything)'
elif xa['code'] != 0:
    verdict = 'fail'
    head = f"the model's test {xn} fails on its own"
elif ya['code'] != 0:
    verdict = 'not-tested'
    head = f'{yn} fails even on its own, so a leak cannot be told apart'
elif pair['code'] == 0:
    verdict = 'ok'
    head = f'{xn} then {yn} both pass on the same ring'
else:
    # Only X and Y run, and each passes alone: the failure comes from running
    # Y after X on the same ring.
    verdict = 'leak'
    head = (f'{xn} and {yn} each pass alone, but run in order on one ring '
            f'{pair["where"] or "the run"} fails: X left something behind on the ring')
print(f'SUITE-ORDER: {verdict}')
print('  ' + head)
print('\n'.join(lines))
