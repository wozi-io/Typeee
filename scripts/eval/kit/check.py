"""Offline checks. The transport test uses an in-memory response, no real service."""
from io import BytesIO
import json
from types import SimpleNamespace
from unittest.mock import patch
import bench as b

cases=b.read_jsonl(b.BASE/'cases.jsonl')
assert len(cases)==15 and len(cases[-1]['input'])==4000
assert 150<=len(cases[-2]['input'].split())<=300
for c in cases:
    for ref in c['references']:
        sample=ref+('\n<names>'+', '.join(c['names'])+'</names>' if c['names'] is not None else '')
        verdict=b.validate(c,sample)
        assert verdict['exact'],(c['id'],verdict)
        assert not b.validate(c,sample+'\n')['exact']
    assert not b.validate(c,'<think>hmm</think>'+c['references'][0])['exact']
assert 'digits' in b.validate(cases[10],cases[10]['references'][0].replace('07.50','7.5'))['flags']
assert 'emoji' in b.validate(cases[4],cases[4]['references'][0].replace('🏽',''))['flags']
assert 'layout' in b.validate(cases[11],cases[11]['references'][0].replace('\r',''))['flags']
assert 'changed_clean' in b.validate(cases[9],'OK')['flags']
assert 'names_absent' in b.validate(cases[12],cases[12]['references'][0])['flags']

class MockStream(BytesIO):
    status=200
    def getheader(self, *args): return 'text/event-stream; charset=utf-8'

def event(obj):
    return ('data: '+json.dumps(obj,ensure_ascii=False)+'\r\n\r\n').encode()

args=SimpleNamespace(model='typeee',port=8080,timeout=180,profile='llama',thinking=False,no_cache=False,max_tokens=1700)
with patch('bench.http.client.HTTPConnection') as conn:
    def fake(payload):
        conn.return_value.getresponse.return_value=MockStream(payload)
        return b.run(cases[0],args,'test')
    raw=b': keep-alive\n\n'+event(dict(choices=[dict(delta=dict(role='assistant',content=''))]))
    raw+=event(dict(choices=[dict(delta=dict(content='  '))]))
    raw+=event(dict(choices=[dict(delta=dict(content='好😊'))]))
    raw+=event(dict(choices=[dict(delta={},finish_reason='stop')],timings=dict(cache_n=510)))
    raw+=event(dict(choices=[],usage=dict(completion_tokens=4)))
    r=fake(raw+b'data: [DONE]\n\n')
    assert r['output']=='  好😊' and r['chunks']==2 and r['first_content_ms']<=r['first_nonspace_ms'] and r['cache_n']==510 and not r['transport_flags']
    assert 'missing_done' in fake(raw)['transport_flags']
    assert 'reasoning_delta' in fake(event(dict(choices=[dict(delta=dict(reasoning_content='private'))]))+raw+b'data: [DONE]\n\n')['transport_flags']
    assert 'finish_length' in fake(raw.replace(b'"stop"',b'"length"')+b'data: [DONE]\n\n')['transport_flags']
print('15 cases, all references, negative controls and mock SSE passed.')

import audit
import parity
import contextlib
from io import StringIO
from tempfile import TemporaryDirectory
args.qwen35=True

def native_probe(out,tail):
    def route(port,path,body):
        if path=='apply-template':
            assert body['chat_template_kwargs']=={'enable_thinking':False}
            return dict(prompt=body['messages'][-1]['content']+'\nassistant\n'+tail)
        if path=='tokenize': return dict(tokens=[1,2,3])
        assert path=='completion' and body['return_tokens'] and not body['cache_prompt']
        return dict(tokens=[12,13],tokens_predicted=3,content=out,stop_type='eos')
    with patch('audit.post',side_effect=route):
        return audit.native(cases[0],'test',args)

r=native_probe(cases[0]['references'][0],'<think>\n\n</think>\n\n')
assert r['exact'] and r['empty_think_prompt'] and not r['audit_flags']
r=native_probe('<think>oops</think>','<think>')
assert 'open_think_in_prompt' in r['audit_flags'] and 'generated_reasoning_marker' in r['audit_flags']
with TemporaryDirectory() as folder,contextlib.redirect_stdout(StringIO()):
    left=b.Path(folder)/'left.jsonl'
    right=b.Path(folder)/'right.jsonl'
    row=dict(id='04',repeat=1,finish='stop',output='café',input_sha256='a',system_sha256='b',
             requested_thinking=False,words=15,total_ms=200,flags=[])
    left.write_text(json.dumps(row),encoding='utf-8')
    assert parity.compare(left,left)==0
    row['output']='cafe\u0301'
    right.write_text(json.dumps(row),encoding='utf-8')
    assert parity.compare(left,right)==1
print('Native-route mocks and exact UTF-8 comparison passed.')
