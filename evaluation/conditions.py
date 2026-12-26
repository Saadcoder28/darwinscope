# Condition report for one pass. Reads cost, timing and the Mac's state, never the errors.
import glob,json,collections,statistics as st,sys
s=sys.argv[1]; R=[]; out=[]
for f in sorted(glob.glob(f"data/{s}/{s}-*.json")):
    r=json.load(open(f)); c=r["run"]["condition"]; lv=[x["memoryPressureLevel"] for x in r["readings"]]
    o=dict(id=r["run"]["id"],seed=r["run"]["seed"],workload=c["workload"],policy=c.get("policy","unsampled"),budget=c.get("budget"),N=(r.get("configuration") or {}).get("targetSamples"),
      started=r["startedAt"],disturbed=r["isDisturbed"],replay=r.get("replayMatches"),thermalNominal=all(x["isThermallyNominal"] for x in r["readings"]),
      pressureReadings=len(lv),pressureWarning=sum(x==2 for x in lv),pressureCritical=sum(x==4 for x in lv),swapMaxBytes=max(x["swapUsedBytes"] for x in r["readings"]),
      maxSystemLoad=round(max(x["systemLoad"] for x in r["readings"]),3),quietReadings=len(r["quietReadings"]))
    if r.get("profilerShare") is not None:
        w=[json.loads(l) for l in open(f[:-5]+".windows.jsonl")]; d=[x["durationNanoseconds"]/1e6 for x in w]
        o.update(costPercent=round(100*r["profilerShare"],4),samplesPerSecond=round(sum(len(x["samples"]) for x in w)/sum(d)*1e3,2),windows=len(d),longestMs=round(max(d),2),over52=sum(x>52 for x in d))
        for i,x in enumerate(w):
            if d[i]>52: out.append((o["id"],i,len(w),round(d[i],2),x["rate"],len(x["samples"]),"neighbours",[round(y,2) for y in d[max(0,i-1):i+2]]))
    R.append(o)
json.dump(R,open(f"conditions-{s}.json","w"),indent=1)
S=[r for r in R if "windows" in r]
print("runs",len(R),"sampled",len(S),"windows",sum(r["windows"] for r in S),"over 52",sum(r["over52"] for r in S),out)
print("disturbed",sum(r["disturbed"] for r in R),"replay not matching",sum(r["replay"] is False for r in R),"thermal ok",all(r["thermalNominal"] for r in R))
print("pressure readings",sum(r["pressureReadings"] for r in R),"warning",sum(r["pressureWarning"] for r in R),"critical",sum(r["pressureCritical"] for r in R),"runs with warning",[r["id"] for r in R if r["pressureWarning"]])
print("swap max GB",round(max(r["swapMaxBytes"] for r in R)/1e9,2),"load max",max(r["maxSystemLoad"] for r in R),"extra quiet waits",sum(r["quietReadings"]>7 for r in R))
g=collections.defaultdict(dict)
for r in S:g[(r["workload"],r["budget"],r["policy"])][r["seed"]]=r
for (w,b,p),v in sorted(g.items()):
    base=g[(w,b,"fixed-segments")]; c=[x["costPercent"] for x in v.values()]; bc=[x["costPercent"] for x in base.values()]
    print(w,b,p,"n",len(v),f"rate {min(x['samplesPerSecond'] for x in v.values())}-{max(x['samplesPerSecond'] for x in v.values())} median cost {st.median(c):.4f}% against baseline {100*(st.median(c)/st.median(bc)-1):+.1f}%")
