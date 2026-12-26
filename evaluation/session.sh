# One session of the evaluation: section 7, steps 3 and 4 of the methodology.
# Argument: first or second. Start it again on another night to go on: finished runs are kept.
# To end a session, stop this script during the quiet wait between two runs.
stage=$1; case $stage in first|second) ;; *) echo "usage: session.sh first|second"; exit 1;; esac
D=DARWINSCOPE/experiment-data; B=$D/pilot-1; O=$D/evaluation
cd $B/source || exit 1
stop() { echo "$(date '+%F %T') STOPPED: $*"; exit 1; }
state() { sh $D/state.sh | tee -a $O/state.txt; }
commit=a8139c971f3072c49b0b9fefd5e95d90a8205e58
[ "$(git rev-parse HEAD)" = $commit ] && [ "$(cat $B/bin/commit.txt)" = $commit ] || stop "not the pilot's build"
(cd $B/bin && shasum -a 256 -c $O/build.sha256 >/dev/null) || stop "the programs have changed"
[ "$(sw_vers -buildVersion)" = 26B7131 ] || stop "other macOS version than in tuning"
{ date; sw_vers; uptime; swift --version 2>/dev/null; sysctl vm.swapusage kern.memorystatus_vm_pressure_level; } >> $O/system.txt
S=$(state); echo "$S"
echo "$S" | grep "AC Power" | grep "low power mode: 0" | grep "display: off" | grep -q "locked: yes" || stop "not in the same state as tuning"
sleep 30
echo "$(date '+%F %T') $stage pass"
$B/bin/ExperimentRunner run $stage $O/data --tuned Experiments/tuned.json; R=$?
state; [ $R = 0 ] || stop "the runner ended with $R"
echo "$(date '+%F %T') FINISHED"
