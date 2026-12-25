# The pilot: section 7, step 2 of the methodology. 12 runs. Can be started again: finished runs are kept.
D=DARWINSCOPE/experiment-data; P=$D/pilot-1
cd $P/source || exit 1
state() { sh $D/state.sh | tee -a $P/state.txt; }
sw_vers -buildVersion | grep -qx 26B7131 || { echo "STOPPED: other macOS version than in tuning"; exit 1; }
{ date; sw_vers; uptime; swift --version 2>/dev/null; sysctl vm.swapusage kern.memorystatus_vm_pressure_level; } > $P/system.txt
S=$(state); echo "$S"
echo "$S" | grep "AC Power" | grep "low power mode: 0" | grep "display: off" | grep -q "locked: yes" || { echo "STOPPED: not in the same state as tuning"; exit 1; }
sleep 30
$P/bin/ExperimentRunner run pilot $P/data --tuned Experiments/tuned.json; R=$?
state; date; [ $R = 0 ] && echo FINISHED || echo "STOPPED: the runner ended with $R"
exit $R
