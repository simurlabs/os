W = '/workspace/work/os/wt/l2/'


def patch(path, pairs):
    p = W + path
    s = open(p).read()
    for old, new in pairs:
        assert s.count(old) >= 1, (path, old[:120])
        s = s.replace(old, new, 1)
    open(p, 'w').write(s)
