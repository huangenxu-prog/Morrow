import os, tempfile, subprocess, urllib.request, urllib.error, json, time, pathlib, sqlite3
root=pathlib.Path(__file__).parent
with tempfile.TemporaryDirectory() as d:
    exe=pathlib.Path(d)/'morrow'; subprocess.run(['go','build','-o',str(exe),'.'],cwd=root,check=True)
    env=dict(os.environ,MORROW_DATA=d,MORROW_TOKEN_1='a'*40,MORROW_TOKEN_2='b'*40,MORROW_LISTEN='127.0.0.1:28765')
    p=subprocess.Popen([str(exe)],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    def call(path,token='a'*40,data=None,raw=False):
        if data is not None and not isinstance(data,bytes):data=json.dumps(data).encode()
        req=urllib.request.Request('http://127.0.0.1:28765'+path,data=data,headers={'Authorization':'Bearer '+token})
        with urllib.request.urlopen(req,timeout=3) as r:return r.read() if raw else json.load(r)
    try:
        for _ in range(30):
            try:call('/healthz');break
            except OSError:time.sleep(.1)
        try:call('/v1/messages','bad');raise AssertionError('auth')
        except urllib.error.HTTPError as e:assert e.code==401
        m=dict(id='message-000000001',kind='text',body='朝暮')
        assert call('/v1/messages',data=m)['author']=='1'
        call('/v1/messages',data=m)
        assert len(call('/v1/messages','b'*40))==1
        cutoff=call('/v1/clock')['now'];assert not [x for x in call('/v1/messages') if x['created']>cutoff]
        assert len(call('/v1/messages','b'*40))==1
        call('/v1/messages','b'*40,dict(id='message-000000002',kind='text',body='你好'))
        assert len([x for x in call('/v1/messages') if x['created']>cutoff])==1
        media=call('/v1/media?kind=image',data=b'fake-image-test')['id'];assert call('/v1/media/'+media,'b'*40,raw=True)==b'fake-image-test'
        call('/v1/posts',data=dict(id='post-000000000001',kind='image',body=media));assert len(call('/v1/posts','b'*40))==1
        city=dict(id='CN/浙江省/杭州市',name='杭州市');call('/v1/presence',data=city);assert call('/v1/cities')==[]
        call('/v1/presence','b'*40,city);assert len(call('/v1/cities'))==1
        call('/v1/presence','b'*40,city);assert len(call('/v1/cities'))==1
        f=pathlib.Path(d)/'history.json';f.write_text(json.dumps([dict(id='CN/浙江省/绍兴市',name='绍兴市',first='')]))
        subprocess.run([str(exe),'import-cities',str(f)],env=env,check=True)
        assert len(call('/v1/cities'))==2
        p.terminate();p.wait();p=subprocess.Popen([str(exe)],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL);time.sleep(.3)
        assert len(call('/v1/messages'))==2 and len(call('/v1/cities'))==2
        # Cross the legacy 200-row boundary and simulate a local clear cursor.
        for i in range(205):
            call('/v1/messages',data=dict(id=f'history-test-{i:06}',kind='text',body=str(i)))
        first=call('/v1/messages?after=0','b'*40)
        assert len(first['items'])==200 and first['more'] and first['next']==200
        second=call('/v1/messages?after='+str(first['next']),'b'*40)
        assert len(second['items'])==7 and not second['more'] and second['next']==207
        ids=[x['id'] for x in first['items']+second['items']]
        assert len(ids)==len(set(ids))==207
        clear_cursor=second['next']
        assert call('/v1/messages?after='+str(clear_cursor))==dict(items=[],next=207,more=False)
        call('/v1/messages','b'*40,dict(id='after-clear-000001',kind='text',body='new'))
        new=call('/v1/messages?after='+str(clear_cursor))
        assert len(new['items'])==1 and new['items'][0]['body']=='new' and new['next']==208
        assert len(call('/v1/messages?after=0','b'*40)['items'])==200
        assert len(call('/v1/messages','b'*40))==200  # legacy API unchanged
        for invalid in ('-1','bad',''):
            try:call('/v1/messages?after='+invalid);raise AssertionError('cursor')
            except urllib.error.HTTPError as e:assert e.code==400
        print('PASS: sequence pagination, 208 retained rows, cursor clear semantics, incremental catch-up')
        print('PASS: auth, idempotency, two-device sync, local cutoff semantics, media bytes, posts, same-city lighting, historical import, restart persistence')
    finally:p.terminate();p.wait()
