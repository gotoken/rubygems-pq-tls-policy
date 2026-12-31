# Usage: python3 -I normalize.py TRACE_DIR -- distinct events per process, in order.
# Collapse a trace into the order of distinct events per process.
def norm(path):
    out=[];pids={}
    for line in open(path):
        pid,ev=line.rstrip("\n").split(" ",1)
        p=pids.setdefault(pid,"P%d"%(len(pids)+1))
        if re.search(r"load_plugin_files$|SUBPROCESS Kernel\.`|load_file",ev): continue
        ev=re.sub(r"ppid=\d+ ","",ev); ev=re.sub(r"/tmp/s/[a-z-]*/","~/",ev)
        ev=ev.replace("#<Class:","").replace(">#",".")
        ev=ev.replace("Bundler::","B::").replace("Gem::","G::")
        x=p+" "+ev
        if out and out[-1]==x: continue
        out.append(x)
    return out
for f in sorted(glob.glob(sys.argv[1]+"/*.trace")):
    print("==",os.path.basename(f)[:-6]); print("\n".join(norm(f)))
