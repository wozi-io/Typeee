#!/usr/bin/env python3
"""Compare two matched bench.py files without normalizing output or printing text."""
import argparse
from collections import defaultdict
from pathlib import Path
import statistics
import sys
from bench import read_jsonl

def keyrows(path):
    rows={}
    renditions=defaultdict(set)
    for r in read_jsonl(path):
        key=(r['id'],r['repeat'])
        if key in rows: raise ValueError(f'{path} has duplicate case/repetition {key}')
        rows[key]=r
        renditions[key[0]].add((r['output'],r.get('finish')))
    if not rows: raise ValueError(f'{path} has no rows')
    return rows,sorted(k for k,x in renditions.items() if len(x)>1)

def compare(left,right):
    a,unstable_a=keyrows(left)
    b,unstable_b=keyrows(right)
    if a.keys()!=b.keys(): raise ValueError('Different case or repetition sets')
    deltas=[]
    flagged=0
    bad=0
    print('Unstable repeated case IDs in first run:',unstable_a)
    print('Unstable repeated case IDs in second run:',unstable_b)
    groups=defaultdict(list)
    for key, x in a.items():
        y=b[key]
        flagged+=bool(x['flags'] or y['flags'])
        if any(r.get('error') or r.get('transport_flags') or r.get('finish')!='stop' for r in (x,y)):
            print('Incomplete or transport-flagged',key)
            bad+=1
            continue
        for field in ['system_sha256','input_sha256','words','requested_thinking']:
            if field not in x or field not in y or x[field]!=y[field]:
                raise ValueError(f'{key} missing or different {field}')
        if x['output'].encode('utf-8')!=y['output'].encode('utf-8'):
            deltas.append(key)
        words=x['words']
        group='short' if 15<=words<=30 else 'medium' if 150<=words<=300 else 'other'
        for kind in ['total_ms','first_nonspace_ms','max_interchunk_ms']:
            ax,by=x.get(kind),y.get(kind)
            if ax is not None and by is not None and by>0: groups[group,kind].append(ax/by)
    print('Unequal UTF-8 (id, repeat):',deltas)
    print('Pairs:',len(a),'transport failures:',bad,'pairs with quality or transport flags:',flagged)
    for (group,kind),vals in sorted(groups.items()):
        print(f'{group}  {kind}  n={len(vals)}  median first/second time ratio={statistics.median(vals):.3f}')
    print('Equal bytes can still be equally wrong. Inspect quality flags and review intent.')
    return int(bool(deltas or bad or unstable_a or unstable_b))

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('left',type=Path)
    p.add_argument('right',type=Path)
    a=p.parse_args()
    sys.exit(compare(a.left,a.right))
