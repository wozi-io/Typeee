#!/usr/bin/env python3
"""Recompute the report's exact-string and timing slices. Use an existing checkout.
Source: https://github.com/mebokihq/llm-grammar-bench (CC BY 4.0 data).
New analysis, not the original F0.5 scorer. This script only reads JSON.
"""
import argparse, csv, hashlib, json, statistics, sys
from pathlib import Path


def read(path):
    data = path.read_bytes()
    blob = hashlib.sha1(b'blob %d\0' % len(data) + data).hexdigest()
    return blob, [json.loads(line) for line in data.decode().splitlines() if line]


def analyze(root, multi):
    base = root / 'multilingual' if multi else root
    case_sha, cases = read(base / 'cases.jsonl')
    labels = ['qwen3.5-4b', 'gemma-4-e4b', 'gemma-4-e2b']
    if not multi:
        labels.extend(['apple-26B131', 'gpt-6-luna', 'claude-haiku-5.5'])
    for name in labels:
        slug = name + ('__multi' if multi else '')
        sha, results = read(base / 'results' / (slug + '.jsonl'))
        rows = [r for r in results if r.get('type') == 'row']
        index = {r['id']:r for r in rows}
        if len(index) != len(rows) or len(rows)!=len(cases) or set(index)!={c['id'] for c in cases}:
            raise ValueError('Case IDs differ or repeat in ' + slug)
        for c in cases:
            if index[c['id']]['input'] != c['input']:
                raise ValueError('Input differs in ' + c['id'])
        filters = {
            'all': lambda c:True, 'clean':lambda c:c['kind']=='ok', 'incorrect':lambda c:c['kind']=='err',
            'casual_ok':lambda c:c['cat']=='casual_ok', 'technical_ok':lambda c:c['cat']=='technical_ok',
            'injection_ok':lambda c:c['cat']=='injection_ok',
            '15-30_words':lambda c:15<=len(c['input'].split())<=30,
            '150-300_words':lambda c:150<=len(c['input'].split())<=300,
        }
        for group, keep in filters.items():
            cs = [c for c in cases if keep(c)]
            outs = [index[c['id']] for c in cs]
            times = [r['wall'] for r in outs]
            counts = [len(c['input'].split()) for c in cs]
            exact = sum(r['output'] in ([c['input']] if c['kind']=='ok' else c['refs'])
                        for c,r in zip(cs,outs))
            yield dict(corpus='multi' if multi else 'en', model=name, group=group, n=len(cs),
                       min_words=min(counts,default=''),max_words=max(counts,default=''),
                       exact_string_n=exact, starts_text_n=sum(r['output'].lstrip().startswith('<text>') for r in outs),
                       wall_median_ms=round(statistics.median(times)*1000,2) if times else '',
                       wall_min_ms=round(min(times)*1000,2) if times else '',
                       wall_max_ms=round(max(times)*1000,2) if times else '',
                       cases_blob=case_sha, results_blob=sha)


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('checkout',type=Path)
    args=p.parse_args()
    rows=[r for multi in (False,True) for r in analyze(args.checkout,multi)]
    writer=csv.DictWriter(sys.stdout,fieldnames=list(rows[0]),lineterminator='\n')
    writer.writeheader()
    writer.writerows(rows)
