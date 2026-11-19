#!/bin/zsh
# goto.sh <target-space-id> <left|right>: press Ctrl-arrow until the active Space is the target.
T=${0:A:h}
for i in 1 2 3 4; do
  [[ "$($T/activespace)" == "$1" ]] && exit 0
  $T/ctrlarrow $2; sleep 1.4
done
[[ "$($T/activespace)" == "$1" ]]
