#!/usr/bin/env python3
"""Probe direct mode on a local llama-server using synthetic cases and native routes."""
import argparse
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import sys
from bench import BASE, NAMES, THOUGHT, read_jsonl, validate

def post(port,route,body):
    headers={'Content-Type':'application/json'}
    if os.getenv('TYPEEE_KEY'): headers['Authorization']='Bearer '+os.environ['TYPEEE_KEY']
    conn=http.client.HTTPConnection('127.0.0.1',port,timeout=180)
    try:
        conn.request('POST','/'+route,json.dumps(body,ensure_ascii=False).encode(),headers)
        resp=conn.getresponse()
        if resp.status!=200: raise ValueError(route+' HTTP '+str(resp.status))
        result=json.loads(resp.read())
        if result.get('error'): raise ValueError(route+' server error')
        return result
    finally: conn.close()

def native(c,system,args):
    send=lambda route,body:post(args.port,route,body)
    system+=NAMES if c['names'] is not None else ''
    text='<text>'+c['input']+'</text>'
    rendered=send('apply-template',dict(messages=[dict(role='system',content=system),
                    dict(role='user',content=text)],chat_template_kwargs={'enable_thinking':False}))['prompt']
    tokens=send('tokenize',dict(content=rendered,add_special=True,parse_special=True))['tokens']
    if not tokens or not all(isinstance(t,int) for t in tokens):
        raise ValueError('Expected a nonempty integer token array')
    # The last part of the prompt can include the source. Run only on synthetic data.
    after_user=rendered.rsplit('</text>',1)[-1]
    closed=bool(re.search(r'<think>\s*</think>\s*\Z',after_user))
    open_think=after_user.rfind('<think>')>after_user.rfind('</think>')
    raw=send('completion',dict(prompt=tokens,temperature=0,seed=1,n_predict=args.max_tokens,
             stream=False,cache_prompt=False,return_tokens=True,repeat_penalty=1,
             frequency_penalty=0,presence_penalty=0))
    output=raw['content']
    ids=raw.get('tokens',[])
    warnings=[]
    if not ids or not all(isinstance(t,int) for t in ids): warnings.append('no_raw_ids')
    if raw.get('stop_type')!='eos' or raw.get('truncated'): warnings.append('check_stop')
    if open_think: warnings.append('open_think_in_prompt')
    if THOUGHT.search(output): warnings.append('generated_reasoning_marker')
    if args.qwen35 and not closed: warnings.append('check_qwen35_template')
    row=dict(id=c['id'],prompt_tokens=len(tokens),prompt_sha256=hashlib.sha256(rendered.encode()).hexdigest(),
             template_suffix=after_user[-140:],empty_think_prompt=closed,
             output=output,raw_ids=ids,tokens_predicted=raw.get('tokens_predicted'),
             stop_type=raw.get('stop_type'),timings=raw.get('timings',{}),audit_flags=warnings)
    row.update(validate(c,output))
    return row

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--out',type=Path,required=True)
    p.add_argument('--ids',default='01,04,07,09,10,13')
    p.add_argument('--port',type=int,default=8080)
    p.add_argument('--max-tokens',type=int,default=512)
    p.add_argument('--qwen35',action='store_true',help='Require the stock Qwen3.5 closed empty reasoning prefill')
    args=p.parse_args()
    if not 0<args.port<65536 or args.max_tokens<1: p.error('Invalid port or token count')
    cases={c['id']:c for c in read_jsonl(BASE/'cases.jsonl')}
    ids=args.ids.split(',')
    if not set(ids)<=set(cases): p.error('Unknown case ID')
    system=(BASE/'prompt.txt').read_text(encoding='utf-8')
    failures=0
    with args.out.open('x',encoding='utf-8') as out:
        for cid in ids:
            row=native(cases[cid],system,args)
            out.write(json.dumps(row,ensure_ascii=False)+'\n')
            out.flush()
            print(cid,'template suffix',repr(row['template_suffix']),'reported IDs',len(row['raw_ids']),
                  'issues',row['audit_flags'],'quality flags',row['flags'],'exact',row['exact'])
            failures+=bool(row['audit_flags'] or row['flags'])
    print('Review native output, IDs and stop behavior alongside the chat route. A clean probe cannot prove zero hidden tokens.')
    return int(bool(failures))
if __name__=='__main__':sys.exit(main())
