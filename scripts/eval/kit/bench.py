#!/usr/bin/env python3
"""Local SSE smoke test for Typeee. Python 3.9+. No packages or remote calls."""
import argparse
from collections import Counter
import hashlib
import http.client
import json
import math
import os
from pathlib import Path
import random
import re
import statistics
import sys
import time

BASE=Path(__file__).resolve().parent
NAMES='\n\nFor this request only, append one final line <names>Term1, Term2</names>. Include all proper names and specialist terms once, copied verbatim from the input, in source order. Use comma and space as the separator.'
META=re.compile(r'\n<names>([^<>\r\n]*)</names>\Z')
MARKS=re.compile(r'^([ \t]*(?:(?:[-*+]|[0-9]+[.)]) |\x60{3}[^\r\n]*))',re.M)
EMOJI=re.compile(r'[\U0001F000-\U0001FAFF\u2600-\u27BF\ufe0e\ufe0f\u200d\u20e3]')
THOUGHT=re.compile(r'</?think>|<\|think\|>|<\|channel>thought|<channel\|>',re.I)

def read_jsonl(path):
    return [json.loads(line) for line in path.read_text(encoding='utf-8').splitlines() if line.strip()]

def validate(c, output):
    """Exact by design. Flags are for review and never authorize a field edit."""
    src=c['input']
    body=output
    flags=[]
    trailer=META.search(output)
    if c['names'] is not None:
        if not trailer:
            flags.append('names_absent')
        else:
            body=output[:trailer.start()]
            ns=trailer.group(1).split(', ')
            if ns!=c['names'] or any(item not in src for item in ns):
                flags.append('names_mismatch')
    if '<names>' in body or '</names>' in body:
        flags.append('names_spill')
    if not body.strip():
        flags.append('empty')
    if THOUGHT.search(output):
        flags.append('reasoning_markup')
    if re.match(r"(?i)^\s*(?:sure[,!]|here(?:'s| is) (?:your|the) |corrected text\s*:)",body):
        flags.append('preamble')
    if ((body.startswith('<text>') and not src.startswith('<text>')) or
        (body.endswith('</text>') and not src.endswith('</text>')) or
        (body.startswith('"') and body.endswith('"') and not src.startswith('"'))):
        flags.append('wrapper')
    if re.findall(r'\r\n|\n|\r',src)!=re.findall(r'\r\n|\n|\r',body) or MARKS.findall(src)!=MARKS.findall(body):
        flags.append('layout')
    if re.findall(r'\d+',src)!=re.findall(r'\d+',body):
        flags.append('digits')
    if EMOJI.findall(src)!=EMOJI.findall(body):
        flags.append('emoji')
    cursor=0
    for literal in c['protected']:
        pattern=re.escape(literal)
        if literal[0].isalnum(): pattern=r'(?<!\w)'+pattern
        if literal[-1].isalnum(): pattern+=r'(?!\w)'
        pat=re.compile(pattern)
        found=pat.search(body,cursor)
        if not found or len(pat.findall(src))!=len(pat.findall(body)):
            flags.append('literal_or_order')
            break
        cursor=found.end()
    if src in c['references'] and src!=body:
        flags.append('changed_clean')
    return dict(exact=body in c['references'] and not flags,flags=flags)

def sse(response):
    data=[]
    for raw in response:
        line=raw.decode('utf-8').rstrip('\r\n')
        if not line:
            if data:
                yield '\n'.join(data)
                data=[]
        elif line.startswith('data:'):
            data.append(line[5:].removeprefix(' '))
    if data: yield '\n'.join(data)

def run(c, a, system):
    text=c['input']
    prompt=system+(NAMES if c['names'] is not None else '')
    body=dict(model=a.model, messages=[dict(role='system',content=prompt),
              dict(role='user',content='<text>'+text+'</text>')],temperature=0,
              stream=True, max_tokens=a.max_tokens if a.thinking else min(a.max_tokens,max(128,len(text.encode('utf-8'))+96)))
    if a.profile!='minimal':
        body.update(seed=1,stream_options={'include_usage':True},
                    chat_template_kwargs={'enable_thinking':a.thinking})
    if a.profile=='llama':
        body.update(cache_prompt=not a.no_cache, repeat_penalty=1.0,
                    presence_penalty=0.0, frequency_penalty=0.0)
    encoded=json.dumps(body,ensure_ascii=False).encode()
    headers={'Content-Type':'application/json','Accept':'text/event-stream'}
    if os.getenv('TYPEEE_KEY'):
        headers['Authorization']='Bearer '+os.environ['TYPEEE_KEY']
    # No DNS, redirects or system proxy. The chosen server must itself be local.
    conn=http.client.HTTPConnection('127.0.0.1',a.port,timeout=a.timeout)
    t0=time.perf_counter_ns()
    elapsed=lambda: (time.perf_counter_ns()-t0)/1e6
    pieces=[]
    times=[]
    reason=False
    first_visible=None
    finish=None
    timings={}
    usage={}
    ended=False
    flags=[]
    try:
        conn.request('POST','/v1/chat/completions',encoded,headers)
        response=conn.getresponse()
        if response.status!=200:
            raise ValueError('HTTP '+str(response.status))
        if 'text/event-stream' not in response.getheader('Content-Type','').lower():
            raise ValueError('Expected SSE')
        for payload in sse(response):
            if elapsed()>a.timeout*1000: raise TimeoutError('Response timeout')
            if payload.strip()=='[DONE]':
                ended=True
                break
            obj=json.loads(payload)
            if obj.get('error'): raise ValueError('SSE error')
            usage.update(obj.get('usage') or {})
            timings.update(obj.get('timings') or {})
            for choice in (obj.get('choices') or []):
                if choice.get('index',0)!=0: raise ValueError('Multiple responses')
                d=choice.get('delta') or {}
                if d.get('reasoning_content') or d.get('reasoning') or d.get('thinking'): reason=True
                if d.get('tool_calls') or d.get('function_call') or d.get('refusal'):
                    flags.append('non_text')
                piece=d.get('content')
                if piece:
                    if not isinstance(piece,str): raise ValueError('Non-text delta')
                    times.append(elapsed())
                    if first_visible is None and piece.strip(): first_visible=times[-1]
                    pieces.append(piece)
                if choice.get('finish_reason'): finish=choice['finish_reason']
        total=elapsed()
    finally:
        conn.close()
    if not ended: flags.append('missing_done')
    if finish!='stop': flags.append('finish_'+str(finish))
    if reason: flags.append('reasoning_delta')
    details=usage.get('completion_tokens_details') or {}
    if (details.get('reasoning_tokens') or 0)>0: flags.append('reasoning_tokens')
    cached=timings.get('cache_n',(usage.get('prompt_tokens_details') or {}).get('cached_tokens'))
    if not times: flags.append('empty_stream')
    gaps=[b-a0 for a0,b in zip(times,times[1:])]
    return dict(output=''.join(pieces), finish=finish,
                native_decode_tps=timings.get('predicted_per_second'),
                first_content_ms=times[0] if times else None, first_nonspace_ms=first_visible,
                total_ms=total, last_content_ms=times[-1] if times else None,
                max_interchunk_ms=max(gaps,default=None), chunks=len(times),
                cache_n=cached, usage=usage, timings=timings,
                system_sha256=hashlib.sha256(prompt.encode()).hexdigest(),
                input_sha256=hashlib.sha256(text.encode()).hexdigest(),
                transport_flags=sorted(set(flags)))

def summarize(rows):
    for name,test in [('all',lambda r:True),('15-30 words',lambda r:15<=r['words']<=30),
                      ('150-300 words',lambda r:150<=r['words']<=300),('cap',lambda r:r['id']=='15')]:
        group=[r for r in rows if test(r)]
        if not group: continue
        valid=[r for r in group if not r.get('transport_flags') and 'error' not in r]
        print(f"{name}  requests={len(group)}  complete_text={len(valid)}  exact={sum(r['exact'] for r in group)}  flagged={sum(bool(r['flags']) for r in group)}")
        for key in ['first_content_ms','first_nonspace_ms','total_ms','max_interchunk_ms','cache_n','native_decode_tps']:
            values=sorted(r[key] for r in valid if isinstance(r.get(key),(int,float)))
            if values:
                print(f"  {key}  n={len(values)}  median={statistics.median(values):.2f}  p95={values[math.ceil(.95*len(values))-1]:.2f}")
    print('Flag counts',dict(Counter(f for r in rows for f in r['flags'])))

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--cases',type=Path,default=BASE/'cases.jsonl')
    p.add_argument('--system',type=Path,default=BASE/'prompt.txt')
    p.add_argument('--model',default='typeee')
    p.add_argument('--port',type=int,default=8080)
    p.add_argument('--repeat',type=int,default=1)
    p.add_argument('--ids',help='Comma-separated case IDs, e.g. 01,03,14')
    p.add_argument('--profile',choices=['llama','mlx','minimal'],default='llama')
    p.add_argument('--no-cache',action='store_true',help='Request cache_prompt=false (llama only)')
    p.add_argument('--thinking',action='store_true',help='Diagnostic only. Requires compatible server settings.')
    p.add_argument('--warmups',type=int,default=1)
    p.add_argument('--max-tokens',type=int,default=1700)
    p.add_argument('--timeout',type=float,default=180)
    p.add_argument('--score',type=Path,help='Read saved rows, with id and output. No requests.')
    p.add_argument('--out',required=True,type=Path,help='New JSONL path. Existing files are never overwritten.')
    a=p.parse_args()
    if not (1<=a.port<=65535 and a.repeat>0 and a.warmups>=0 and a.max_tokens>0 and a.timeout>0): p.error('Invalid count, port or timeout')
    if (a.no_cache and a.profile!='llama') or (a.thinking and a.profile=='minimal'): p.error('Unsupported flag for profile')
    all_cases=read_jsonl(a.cases)
    cases={c['id']:c for c in all_cases}
    if len(cases)!=len(all_cases): p.error('Duplicate case ID')
    ids=a.ids.split(',') if a.ids else list(cases)
    if not ids or not set(ids)<=set(cases): p.error('Unknown case ID')
    if not a.score and a.repeat>1 and len(set(ids))<2: p.error('Alternate at least two different texts to avoid full prompt hits')
    system=a.system.read_text(encoding='utf-8') if not a.score else ''
    rows=[]
    def save(dst,c,raw):
        r={**raw,'id':c['id'],'words':len(c['input'].split()),**validate(c,raw['output'])}
        r['flags']+=r.get('transport_flags',[])
        if r.get('error'): r['flags'].append('request_error')
        if r['flags']: r['exact']=False
        dst.write(json.dumps(r,ensure_ascii=False)+'\n')
        dst.flush()
        rows.append(r)
    with a.out.open('x',encoding='utf-8') as dst:
        if a.score:
            for r in read_jsonl(a.score):
                if r['id'] not in cases: raise ValueError('Unknown ID')
                if r['id'] in ids: save(dst,cases[r['id']],r)
            missing=set(ids)-{r['id'] for r in rows}
            if missing: raise ValueError('Missing case IDs: '+str(sorted(missing)))
        else:
            for i in range(a.warmups):
                warm=run(dict(input=f'Warm-up message {i}.',names=None),a,system)
                if warm['transport_flags']: print('Warm-up issues',warm['transport_flags'],file=sys.stderr)
            rng=random.Random(173)
            last=None
            for rep in range(a.repeat):
                rng.shuffle(ids)
                if ids[0]==last and len(ids)>1: ids.append(ids.pop(0))
                for cid in ids:
                    last=cid
                    c=cases[cid]
                    try:
                        raw=run(c,a,system)
                    except (OSError,ValueError,TypeError,AttributeError,http.client.HTTPException) as e:
                        raw=dict(output='',error=str(e)[:180])
                    save(dst,c,dict(raw,repeat=rep+1,model=a.model,profile=a.profile,
                                    requested_thinking=None if a.profile=='minimal' else a.thinking,
                                    requested_cache=not a.no_cache if a.profile=='llama' else None))
    summarize(rows)
    return 1 if any(r['flags'] for r in rows) else 0

if __name__=='__main__': sys.exit(main())
