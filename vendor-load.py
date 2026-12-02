import os,struct,shutil,subprocess,sys
OLD="/b/root"; NEW="/b/fin"; OUT=sys.argv[1]; V="/opt/telstra"   # private folder in the new system
def elf(f):
    d=open(f,"rb").read()
    if d[:4]!=b"\x7fELF": return None
    ph,=struct.unpack_from("<Q",d,32); es,n=struct.unpack_from("<HH",d,54); L=[];dy=None
    for i in range(n):
        t,fl,o,va,pa,fs,ms,al=struct.unpack_from("<IIQQQQQQ",d,ph+i*es)
        if t==1:L.append((va,o,fs))
        if t==2:dy=(o,fs)
    if not dy: return []
    off=lambda v: next(o+v-a for a,o,s in L if a<=v<a+s); st=None;nd=[]
    for p in range(dy[0],dy[0]+dy[1],16):
        t,v=struct.unpack_from("<QQ",d,p)
        if t==0:break
        if t==1:nd.append(v)
        if t==5:st=off(v)
    return [d[st+x:d.index(b"\0",st+x)].decode() for x in nd]
def find(root,n):
    for p in ("lib","usr/lib"):
        f=f"{root}/{p}/{n}"
        if os.path.lexists(f):
            r=f
            for _ in range(5):
                if os.path.islink(r):
                    l=os.readlink(r); r=root+l if l.startswith("/") else os.path.join(os.path.dirname(r),l)
                else: break
            if os.path.isfile(r): return r
BIN=["usr/bin/ccci_fsd","usr/bin/ccci_mdinit","usr/bin/mtk_netagent","usr/bin/mipc_wan_cli","usr/bin/atcid","usr/bin/datconf","usr/bin/ql_ril_service","usr/bin/nvram_daemon","usr/bin/aqrd","usr/bin/switch","usr/bin/fibocom_dev_info","bin/ubus"]
os.makedirs(OUT+V+"/bin",exist_ok=True); os.makedirs(OUT+V+"/lib",exist_ok=True); priv={};sysl=set();miss=set();bins=[]
def need(f):
    for n in elf(f) or []:
        if n in priv or n in sysl or n in miss: continue
        if n=="libc.so" or find(NEW,n): sysl.add(n); continue
        o=find(OLD,n)
        if not o: miss.add(n); continue
        priv[n]=o; need(o)
for b in BIN:
    f=f"{OLD}/{b}"
    if os.path.islink(f) or not os.path.isfile(f): print("not a regular program in the old system:",b); continue
    e=elf(f)
    if e is None: print("not a compiled program:",b); continue
    need(f); t=f"{OUT}{V}/bin/{'old-ubus-test' if b=='bin/ubus' else os.path.basename(b)}"; shutil.copy2(f,t); bins.append(t)
for n,o in priv.items(): shutil.copy2(o,f"{OUT}{V}/lib/{n}"); os.chmod(f"{OUT}{V}/lib/{n}",0o755)
for t in bins+[f"{OUT}{V}/lib/{n}" for n in priv]:
    r=subprocess.run(["patchelf","--set-rpath",V+"/lib",t],capture_output=True,text=True)
    if r.returncode: print("could not set private path:",t,r.stderr[:100])
print("programs:",[os.path.basename(x) for x in bins]); print("private old libraries:",sorted(priv)); print("using the new system's:",sorted(sysl)); print("missing everywhere:",sorted(miss) or "none")
print("private files total:",round(sum(os.path.getsize(x) for x in bins+[f'{OUT}{V}/lib/{n}' for n in priv])/1e6,1),"MB")
