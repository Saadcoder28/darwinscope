#!/bin/zsh
# The 4-hour memory check again, with main at 34a95c0 (PR 77 and 78).
cd "${0:A:h}/source"
app=$PWD/App/.build/DarwinScope.app/Contents/MacOS/DarwinScope
for try in 1 2 3; do
    print "$(date '+%F %T') soak, try $try"
    .build/release/ExperimentRunner soak ../data-after-fix --app $app --seconds 14400 && break
    (( try == 3 )) && exit 1
done
print "$(date '+%F %T') finished"
