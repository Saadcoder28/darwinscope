# Every tuning run: longest window, windows over 52 ms, sample rate, cost, load, disturbances.
import glob, json, collections
out=[]
for s in ["trace","floor","baseline","verify-1","verify-2","verify-3"]:
    for f in sorted(glob.glob(s+"/*.windows.jsonl")):
        b=f[:-len(".windows.jsonl")]; r=json.load(open(b+".json")); w=[json.loads(l) for l in open(f)]
        d=[x["durationNanoseconds"]/1e6 for x in w]
        out.append(dict(stage=s,id=r["run"]["id"],seed=r["run"]["seed"],target=r["configuration"].get("targetSamples"),windows=len(d),longestMs=round(max(d),2),over52=sum(x>52 for x in d),
          rate=round(sum(len(x["samples"]) for x in w)/(sum(d)/1e3),1),share=r["profilerShare"]*100,disturbed=r["isDisturbed"],replay=r.get("replayMatches"),
          maxLoad=round(max(x["systemLoad"] for x in r["readings"]),3),thermal=all(x["isThermallyNominal"] for x in r["readings"]),started=r["startedAt"]))
json.dump(out,open("runs-summary.json","w"),indent=1)
g=collections.defaultdict(list)
for o in out:g[o["stage"]].append(o)
for s,v in g.items():
    print(s,"runs",len(v),"windows",sum(o["windows"] for o in v),"over52",sum(o["over52"] for o in v),"longest",max(o["longestMs"] for o in v),"disturbed",sum(o["disturbed"] for o in v),"replay",collections.Counter(o["replay"] for o in v),"thermal ok",all(o["thermal"] for o in v),"load max",max(o["maxLoad"] for o in v))
for o in sorted(out,key=lambda o:-o["longestMs"])[:10]: print("long",o["id"],o["longestMs"],o["over52"])
print("baseline rates",[(o["id"][15:],o["rate"]) for o in out if o["stage"] in("floor","baseline")])
for o in out:
    if o["stage"].startswith("verify") and "S3" in o["id"]: print(o["stage"],o["id"],o["seed"],o["target"],round(o["share"],4),o["rate"])
m=[json.loads(l) for l in open("memory.jsonl")]
print("memory",len(m),collections.Counter(x["pressureLevel"] for x in m),"swap GB",m[0]["swapUsedBytes"]/1e9,m[-1]["swapUsedBytes"]/1e9,max(x["swapUsedBytes"] for x in m)/1e9)
