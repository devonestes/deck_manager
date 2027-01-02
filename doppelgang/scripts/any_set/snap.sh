#!/bin/sh
# The champion networks a training has now, copied to a folder of their own: snap.sh <env> <training folder> <folder>
# (A copy of compare_17lands/snap.sh for any set, from the training's folder: there they are whether it publishes or not.)
[ -f "$3/TAKEN" ] && exit 0
rm -rf "$3"
for s in draft build play; do mkdir -p $3/${s}_models; cp -R $2/$s/champion $3/${s}_models/${1}_champion || exit 1; done
mkdir -p $3/archetype_models; cp -R $2/identify/champion $3/archetype_models/${1}_champion || exit 1
date > $3/TAKEN; du -sh $3
