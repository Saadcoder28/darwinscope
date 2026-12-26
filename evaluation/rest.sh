# The rest of the evaluation in one session: second pass, L1, C1, H3.
# Argument: the end of the session, as in "2026-12-27 06:00". A part starts only if it should end
# by then. This never cuts off a running part. Start it again to go on: finished parts are kept.
D=DARWINSCOPE/experiment-data; B=$D/pilot-1; O=$D/evaluation; R=$B/bin/ExperimentRunner
end=$(date -j -f "%Y-%m-%d %H:%M" "$1" +%s) || { echo "usage: rest.sh '2026-12-27 06:00'"; exit 1; }
cd $B/source || exit 1
say() { echo "$(date '+%F %T') $*"; }
stop() { say "STOPPED: $*"; exit 1; }
state() { sh $D/state.sh | tee -a $O/state.txt; }
commit=a8139c971f3072c49b0b9fefd5e95d90a8205e58
[ "$(git rev-parse HEAD)" = $commit ] && [ "$(cat $B/bin/commit.txt)" = $commit ] || stop "not the pilot's build"
(cd $B/bin && shasum -a 256 -c $O/build.sha256 >/dev/null) || stop "the programs have changed"
[ "$(sw_vers -buildVersion)" = 26B7131 ] || stop "other macOS version than in tuning"
{ date; sw_vers; uptime; swift --version 2>/dev/null; sysctl vm.swapusage kern.memorystatus_vm_pressure_level; } >> $O/system.txt
ready() {
  S=$(state); echo "$S"
  echo "$S" | grep "AC Power" | grep "low power mode: 0" | grep "display: off" | grep -q "locked: yes" || stop "not in the same state as tuning"
}
# Name, minutes it takes, command. The bursts and counter-cost commands do not keep the Mac awake themselves.
part() {
  name=$1; minutes=$2; shift 2
  [ -e $O/$name.done ] && { say "$name: done before"; return; }
  [ $(($(date +%s) + minutes * 60)) -le $end ] || { say "$name: needs $minutes minutes, too late to start"; say "ENDED before $name"; exit 0; }
  ready; say "$name"; caffeinate -i "$@"; r=$?
  state; [ $r = 0 ] || stop "$name ended with $r"
  date > $O/$name.done; say "$name: finished"
}
ready; sleep 30
left=$((80 - $(ls $O/data/second 2>/dev/null | grep -E '^second-[0-9-]+-S.*[0-9]\.json$' | wc -l)))
part second $((left * 175 / 60 + 1)) $R run second $O/data --tuned Experiments/tuned.json
part L1 65 $R run sustained $O/data --tuned Experiments/tuned.json
part C1 12 $R bursts $O/data
part H3 4 $R counter-cost $O/data
say "FINISHED"
