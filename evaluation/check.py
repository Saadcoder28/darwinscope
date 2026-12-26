# Health of the finished runs, never their errors: windows up to 52 ms, fixed rates within 6%, matching replays.
import glob,json,os
bad=[]
for f in sorted(glob.glob(os.path.dirname(os.path.abspath(__file__))+"/data/*/*.windows.jsonl")):
    b=f[:-14]
    if not os.path.exists(b+".json"): continue
    r=json.load(open(b+".json")); w=[json.loads(l) for l in open(f)]; d=[x["durationNanoseconds"]/1e6 for x in w]
    rate=sum(len(x["samples"]) for x in w)/sum(d)*1e3; n=r["run"]["id"]
    m=[x.get("memoryPressureLevel") for x in r["readings"]]
    print(n,r["run"]["seed"],"N",r["configuration"].get("targetSamples"),f"{rate:.1f}/s longest {max(d):.2f} ms cost {100*r['profilerShare']:.4f}% disturbed {r['isDisturbed']} replay {r.get('replayMatches')} pressure {sorted(set(map(str,m)))} swap {'swapUsedBytes' in r['readings'][0]}")
    if max(d)>52: bad.append(n+": window over 52 ms")
    if "fixed" in n and abs(rate/r["run"]["condition"]["budget"]-1)>.06: bad.append(n+": rate")
    if r.get("replayMatches") is not True: bad.append(n+": replay")
    if r["isDisturbed"]: bad.append(n+": disturbed")
print("problems:",bad or "none")
