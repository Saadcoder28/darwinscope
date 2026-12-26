# Condition report of the comparison: the Mac's state, sample counts and costs. Never shares.
import glob,json,statistics as st,collections
R=[]
for f in sorted(glob.glob("native/native-*[a-z0-9].json")):
    r=json.load(open(f)); c=r["run"]["condition"]; q=r["readings"]; t=r.get("tool") or {}
    a=r["measuredFrom"]; b=a+r["measuredSeconds"]*10**9; inside=[x["systemLoad"] for x in q if a<x["uptimeNanoseconds"]<=b]
    o=dict(id=r["run"]["id"],seed=r["run"]["seed"],condition=c.get("tool") or c.get("policy") or "unsampled",budget=c["budget"],repeat=r["run"]["isRepeat"],started=r["startedAt"],
      disturbed=r["isDisturbed"],replay=r.get("replayMatches"),thermalNominal=all(x["isThermallyNominal"] for x in q),pressure=sorted({x["memoryPressureLevel"] for x in q}),
      swapMaxBytes=max(x["swapUsedBytes"] for x in q),meanSystemLoad=round(st.mean(inside),4),quietReadings=len(r["quietReadings"]),lowestTargetShare=round(min(r["targetShares"]),3))
    if t: o.update(samples=t["samples"],expectedSamples=t["expectedSamples"],recordingStartedAfterLaunch=round((t["recordingStartedAt"]-a)/1e9+20,2),exitStatus=t["exitStatus"],coversMeasuredPart=t["coversMeasuredPart"],xctraceCpuSeconds=round(t["cpuNanoseconds"]/1e9,2))
    if r.get("profilerShare") is not None:
        w=[json.loads(l) for l in open(f[:-5]+".windows.jsonl")]; d=[x["durationNanoseconds"]/1e6 for x in w]
        o.update(costPercent=round(100*r["profilerShare"],4),samples=sum(len(x["samples"]) for x in w),windows=len(w),longestMs=round(max(d),2),over52=sum(x>52 for x in d))
    R.append(o)
json.dump(R,open("conditions-native.json","w"),indent=1)
for o in R: print(o["id"],o["seed"],*[f"{k}={o[k]}" for k in ("samples","expectedSamples","recordingStartedAfterLaunch","exitStatus","xctraceCpuSeconds","costPercent","longestMs","over52","replay","disturbed","pressure","thermalNominal","lowestTargetShare","quietReadings") if k in o])
print("runs",len(R),collections.Counter(o["condition"] for o in R),"repeats",sum(o["repeat"] for o in R),"disturbed",sum(o["disturbed"] for o in R),"swap max GB",round(max(o["swapMaxBytes"] for o in R)/1e9,2))
