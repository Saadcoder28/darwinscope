# The comparison with Time Profiler: 20 runs. Start it again to go on; finished runs are kept.
O=DARWINSCOPE/experiment-data; D=$O/native; B=$D/native-bin
cd $D/source || exit 1
stop() { echo "$(date '+%F %T') STOPPED: $*"; exit 1; }
[ "$(git rev-parse HEAD)" = "$(cat $B/commit.txt)" ] || stop "source and programs differ"
(cd $B && shasum -a 256 -c programs.sha256 >/dev/null) || stop "the programs have changed"
[ "$(sw_vers -buildVersion)" = 26B7131 ] || stop "other macOS version"
S=$(sh $O/state.sh); echo "$S"; echo "$S" >> $D/state.txt
echo "$S" | grep "AC Power" | grep "low power mode: 0" | grep -q "locked: yes" || stop "not charging and locked"
echo "$(date '+%F %T') start"
caffeinate -i $B/ExperimentRunner run native $D --tuned Experiments/tuned.json; r=$?
sh $O/state.sh | tee -a $D/state.txt
echo "$(date '+%F %T') ended with $r"; exit $r
