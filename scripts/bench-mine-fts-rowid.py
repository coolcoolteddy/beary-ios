#!/usr/bin/env python3
"""10WH: reproduce FTS5 rowid vs UNINDEXED delete, synthetic local fixture only.
Run: python3 scripts/bench-mine-fts-rowid.py --sizes 5000 100000 --repeats 3
Never reads the app database; all temporary databases are automatically removed.
"""
import argparse,sqlite3,pathlib,json,time,statistics,shutil,hashlib,random,tempfile,math
SCHEMA="""CREATE VIRTUAL TABLE mine_fts USING fts5(entry_id UNINDEXED, title, tags, body, created_at UNINDEXED, tokenize='trigram');
CREATE TABLE mine_meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE mine_entry_fp(entry_id TEXT PRIMARY KEY, fp TEXT);"""
TEXT=["今天醒来以后喝了一杯温水","朋友约我在附近吃饭","下班路上看见树影和微风","晚上整理房间发现旧照片","记下几件令人开心的小事","午后在书桌旁读完一章书","雨停了以后出门买面包","准备晚餐时放了熟悉的音乐","给自己留一点安静时间","看见路边花开得特别好","简单写下这段生活的感受","沿着街边走了一会儿","把明天要做的事情列在纸上","听到窗外的鸟鸣和脚步","想起以前和同学聊天的时候","做了饭也收拾了厨房","今天的天空颜色很温柔","有一点疲惫但心情还不错","散步回家时路灯已经亮了","随手留了一张照片作为纪念"]
def connection(p):return sqlite3.connect(p,cached_statements=0)
def rows(n):
    rnd=random.Random(683)
    for i in range(n):
        title='周末' if i%4==0 else '今日记录'+str(i%13)
        tags='示例标签'+str(i%97)
        body=('周末散步' if i%2==0 else '阅读记录')+('樱花展览' if i%100==0 else '普通场景')+'。'.join(rnd.choices(TEXT,k=rnd.randint(8,18)))+'。'
        yield (f'e{i:08d}',title,tags,body,1700000000000+i*1000)
def fp(row):return hashlib.sha256(repr(row).encode()).hexdigest()
INSERT="INSERT INTO mine_fts(entry_id,title,tags,body,created_at) VALUES(?,?,?,?,?)"
FP="INSERT OR REPLACE INTO mine_entry_fp(entry_id,fp) VALUES(?,?)"
def build(n):
    p=ROOT/f"fixture-{n}.sqlite"
    if p.exists():raise FileExistsError(p)
    c=connection(p);c.executescript(SCHEMA)
    start=time.perf_counter()
    data=list(rows(n));c.executemany(INSERT,data);c.executemany(FP,[(r[0],fp(r)) for r in data])
    c.executemany("INSERT INTO mine_meta VALUES(?,?)",[("schema_version","6"),("fingerprint","synthetic"),("indexed_count",str(n)),("revision","1"),("partial_archive","0")])
    c.commit();c.close()
    return p,data,{"n":n,"body_mean_chars":sum(len(r[3])for r in data)/n,"body_mean_bytes":sum(len(r[3].encode())for r in data)/n,"build_s":time.perf_counter()-start,"bytes":p.stat().st_size}

OLD="DELETE FROM mine_fts WHERE entry_id = ?"
NEW="DELETE FROM mine_fts WHERE rowid = ? AND entry_id = ?"
def connect(p):return sqlite3.connect(p,cached_statements=32)
def verify(c,expected):
    assert dict(c.execute("SELECT entry_id,fp FROM mine_entry_fp"))==expected
    ids=[r[0] for r in c.execute("SELECT entry_id FROM mine_fts")]
    assert len(ids)==len(expected)==len(set(ids)) and set(ids)==expected.keys()
def run(c,expected,newrows,mode,revision):
    stages={}
    start=time.perf_counter_ns()
    def phase(name,fn):
        t=time.perf_counter_ns();v=fn();stages[name]=(time.perf_counter_ns()-t)/1e6;return v
    phase("begin",lambda:c.execute("BEGIN IMMEDIATE"))
    old=phase("pre_fp",lambda:dict(c.execute("SELECT entry_id,fp FROM mine_entry_fp")))
    loc={}
    use_rowid=mode=="new" and len(newrows)>1
    if mode=="new":
        changed=phase("find_changed",lambda:[id for id,v in old.items() if expected.get(id)!=v])
        changed_set=set(changed) if use_rowid else set()
    def pre_ids():
        ids=set()
        if use_rowid:
            for id,rid in c.execute("SELECT entry_id,rowid FROM mine_fts"):
                assert id and id not in ids
                ids.add(id)
                if id in changed_set: loc[id]=rid
        else:
            for id, in c.execute("SELECT entry_id FROM mine_fts"):
                assert id and id not in ids
                ids.add(id)
        return ids
    pre=phase("pre_ids",pre_ids)
    assert pre==old.keys()
    assert phase("count",lambda:c.execute("SELECT COUNT(*) FROM mine_fts").fetchone()[0])==len(old)
    phase("pre_meta",lambda:[c.execute("SELECT value FROM mine_meta WHERE key=?",(k,)).fetchone() for k in ("schema_version","fingerprint","indexed_count")])
    if mode=="old":changed=phase("find_changed",lambda:[id for id,v in old.items() if expected.get(id)!=v])
    assert len(changed)==len(newrows)
    def delete():
        for id in changed:
            if use_rowid:
                cur=c.execute(NEW,(loc[id],id))
                assert cur.rowcount==1
            else:
                cur=c.execute(OLD,(id,))
                if mode=="new": assert cur.rowcount==1
    phase("delete_fts",delete)
    phase("delete_fp",lambda:[c.execute("DELETE FROM mine_entry_fp WHERE entry_id=?",(id,)) for id in changed])
    phase("insert",lambda:c.executemany(INSERT,newrows))
    phase("insert_fp",lambda:c.executemany(FP,[(r[0],expected[r[0]])for r in newrows]))
    postfp=phase("post_fp",lambda:dict(c.execute("SELECT entry_id,fp FROM mine_entry_fp")))
    def post_ids():
        ids=set()
        for id, in c.execute("SELECT entry_id FROM mine_fts"):
            assert id and id not in ids
            ids.add(id)
        return ids
    post=phase("post_ids",post_ids)
    assert postfp==expected and post==expected.keys()
    def metadata():
        d=[("schema_version","6"),("fingerprint","ab-"+str(revision)),("indexed_count",str(len(expected))),("revision",str(revision)),("partial_archive","0")]
        c.executemany("INSERT OR REPLACE INTO mine_meta VALUES(?,?)",d)
        assert all(c.execute("SELECT value FROM mine_meta WHERE key=?",(k,)).fetchone()[0]==v for k,v in d)
    phase("metadata",metadata);phase("commit",c.commit)
    total=(time.perf_counter_ns()-start)/1e6
    return {"total_ms":round(total,3),"stages_ms":{k:round(v,3)for k,v in stages.items()}}
def digest(c):
    h=hashlib.sha256()
    for row in c.execute("SELECT entry_id,title,tags,body,created_at FROM mine_fts ORDER BY entry_id"):
        h.update(repr(row).encode());h.update(b'\n')
    return h.hexdigest()
def cancellation(c):
    id,rid=c.execute("SELECT entry_id,rowid FROM mine_fts LIMIT 1").fetchone()
    orig=tuple(c.execute("SELECT title,tags,body,created_at FROM mine_fts WHERE rowid=?",(rid,)).fetchone())
    oldfp=c.execute("SELECT fp FROM mine_entry_fp WHERE entry_id=?",(id,)).fetchone()
    c.execute("BEGIN IMMEDIATE")
    wrongrid=c.execute("SELECT rowid FROM mine_fts WHERE rowid<>? LIMIT 1",(rid,)).fetchone()[0]
    assert c.execute(NEW,(wrongrid,id)).rowcount==0
    assert c.execute(NEW,(rid,id+'-wrong')).rowcount==0
    assert c.execute(NEW,(rid,id)).rowcount==1
    c.execute("DELETE FROM mine_entry_fp WHERE entry_id=?",(id,))
    c.rollback()
    assert tuple(c.execute("SELECT title,tags,body,created_at FROM mine_fts WHERE rowid=?",(rid,)).fetchone())==orig
    assert c.execute("SELECT fp FROM mine_entry_fp WHERE entry_id=?",(id,)).fetchone()==oldfp
def experiment(n):
    source=ROOT/f"fixture-{n}.sqlite";paths={mode:ROOT/f"adaptive-{n}-{mode}.sqlite"for mode in ("old","new")}
    for p in paths.values():
        if p.exists():raise FileExistsError(p)
        shutil.copyfile(source,p)
    cs={mode:connect(p)for mode,p in paths.items()}
    expected=dict(cs["old"].execute("SELECT entry_id,fp FROM mine_entry_fp"))
    synthetic=list(rows(n))
    stride=997 if math.gcd(997,n)==1 else 1
    rev=1000;out=[]
    plans={mode:cs[mode].execute("EXPLAIN QUERY PLAN "+sql,("e00000000",) if mode=="old" else (1,"e00000000")).fetchall()for mode,sql in [("old",OLD),("new",NEW)]}
    print(json.dumps({"n":n,"plans":plans}),flush=True)
    for batch in [b for b in (0, 1, 10, 100, 250) if b <= n]:
        values=[]
        for rep in range(REPEATS):
            rev+=1
            updates=[]
            for j in range(batch):
                o=synthetic[(j*stride+batch*111+rep*37)%n]
                r=(o[0],o[1],o[2],o[3]+" 修订版本 "+str(rev),o[4])
                updates.append(r);expected[r[0]]=fp(r)
            result={}
            for mode in (("old","new")if rep%2==0 else("new","old")):
                result[mode]=run(cs[mode],expected,updates,mode,rev)
            values.append(result)
            print(json.dumps({"n":n,"batch":batch,"repeat":rep,**result}),flush=True)
        def med(mode,key):
            return statistics.median(v[mode]["total_ms"] if key=="total" else v[mode]["stages_ms"][key] for v in values)
        summary={"batch":batch,"repeats":values,"median_total_old_ms":med("old","total"),"median_total_new_ms":med("new","total"),"total_speedup":med("old","total")/med("new","total"),"delete_old_ms":med("old","delete_fts"),"delete_new_ms":med("new","delete_fts"),"delete_speedup":(med("old","delete_fts")/med("new","delete_fts") if batch and med("new","delete_fts") else None)}
        out.append(summary);print(json.dumps({"n":n,"summary":{k:v for k,v in summary.items() if k!="repeats"}}),flush=True)
    for c in cs.values():verify(c,expected)
    assert digest(cs["old"])==digest(cs["new"])
    cancellation(cs["new"]);verify(cs["new"],expected)
    assert digest(cs["old"])==digest(cs["new"])
    for c in cs.values():c.close()
    return {"n":n,"queries":plans,"result":out,"ftsid_fp_payload_equivalence":True,"wrong_row_identity_guard_and_rollback":True}

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Beary FTS rowid SQL-only synthetic microbenchmark")
    parser.add_argument("--sizes", type=int, nargs="+", default=[5000, 100000])
    parser.add_argument("--repeats", type=int, default=3)
    args = parser.parse_args()
    assert args.repeats > 0 and all(n >= 1000 and n % 100 == 0 for n in args.sizes)
    REPEATS = args.repeats
    with tempfile.TemporaryDirectory(prefix="beary-fts-synthetic-") as temp:
        ROOT = pathlib.Path(temp)
        print(json.dumps({"sqlite": sqlite3.sqlite_version, "repeats": REPEATS,
            "scope": "on-disk synthetic SQL only; OS cache not flushed, no real diary or iOS UI"}), flush=True)
        for n in args.sizes:
            _, _, fixture = build(n)
            print(json.dumps(fixture), flush=True)
            result = experiment(n)
            print(json.dumps({"n": n, "content_id_fp_equal": result["ftsid_fp_payload_equivalence"],
                "identity_guard_and_rollback": result["wrong_row_identity_guard_and_rollback"]}), flush=True)
