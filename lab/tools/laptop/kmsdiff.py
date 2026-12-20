import sys,re
def parse(p):
    sec=None; d={}
    for l in open(p):
        m=re.match(r'=+([^=]+)=+',l.strip())
        if m: sec=m.group(1); continue
        m=re.match(r'(0x[0-9a-f]+) : (.*)',l.strip())
        if m and sec:
            base=int(m.group(1),16)
            for i,w in enumerate(m.group(2).split()): d[(sec,base+4*i)]=w
    return d
a=parse(sys.argv[1]); b=parse(sys.argv[2]); from collections import defaultdict
by=defaultdict(list)
for k in a:
    if k in b and a[k]!=b[k]: by[k[0]].append((k[1],a[k],b[k]))
order=[]
for l in open(sys.argv[1]):
    m=re.match(r'=+([^=]+)=+',l.strip())
    if m: order.append(m.group(1))
for s in order:
    if s in by:
        v=by[s]; print(f"{s}: {len(v)} regs differ")
        for off,x,y in v[:int(sys.argv[3]) if len(sys.argv)>3 else 6]: print(f"   {off:#06x}: {x} -> {y}")
