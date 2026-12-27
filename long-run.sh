#!/bin/zsh
# The cost measurement, then the 4-hour soak. Finished runs of own-cost are kept on a retry.
cd "${0:A:h}/source"
app=$PWD/App/.build/DarwinScope.app/Contents/MacOS/DarwinScope
for try in 1 2 3 4; do
    print "$(date '+%F %T') own-cost, try $try"
    .build/release/ExperimentRunner own-cost ../data --app $app && break
    (( try == 4 )) && exit 1
done
for try in 1 2 3; do
    print "$(date '+%F %T') soak, try $try"
    .build/release/ExperimentRunner soak ../data --app $app --seconds 14400 && break
    (( try == 3 )) && exit 1
done
print "$(date '+%F %T') finished"
