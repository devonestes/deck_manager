#!/bin/zsh
# Any set or cube, from its cards and nothing else, in one go: run.sh <env> ["Title"]
# It finds the decks, teaches every network of each, goes on until its picture of the set no longer changes (settled.py), plays the
# exam and writes the picture down (run/picture.md) with a checksum. Nobody has to help, however long it takes. Started again it
# goes on where it was (marks in $O/marks; $O/run.log tells what happened). Nothing here reads anybody else's results.
# Settings (the same for every set; for a try smaller ones): WORKERS, T (training folder), PUBLISH=no, SAVED, TINY=yes,
# MAX_BLOCKS (60: then it stops and says that it never settled), ROUNDS_ONLY=<n> (n blocks without the exam).
E=${1:?run.sh <env> [title]}; TITLE=${2:-$E}; HERE=${0:A:h}; cd ${ROOT:-$HERE/../..} || exit 1
T=${T:-data/train/$E}; O=$T/any_set; SAVED=${SAVED:-data/saved_drafts}; P=data/progress/$E.json; W=${WORKERS:-$(sysctl -n hw.ncpu 2>/dev/null || nproc)}
mkdir -p $O/marks data/progress || exit 1
export ELIXIR_ERL_OPTIONS=${ELIXIR_ERL_OPTIONS:-"+MIscs 8192 -doppelgang memory_limit_mb 15360"} SAVED
if [ -f $O/pid ] && ps -p $(cat $O/pid) -o command= | grep -q "run.sh $E"; then echo "runs already"; exit 1; fi; echo $$ > $O/pid
if [ "$TINY" = yes ]; then
  first=(--identify-hours 0.02 --draft-hours 0.05 --build-hours 0.03 --play-hours 0.06 --pods 3 --labels 8 --batch 3 --cap 3 --confirm-pairs 3 --league-pairs 3 --pop-pairs 3 --report-pairs 3
    --epochs 3 --testbed-pods 3 --play-games 60 --play-pairs 10)
  PRACTICE=2 CHECK=2 QUICK=200 LOOK=3 EXAM=3 EVEN=2 small=(--scale 0.04)
else first=(); PRACTICE=150 CHECK=225 QUICK=20000 LOOK=300 EXAM=600 EVEN=300; small=(); fi
SEARCHES=3; MAX_BLOCKS=${MAX_BLOCKS:-60}; own=(--dir $T --workers $W); [ "$PUBLISH" = no ] && own+=(--no-publish)
say() { echo "$(date '+%d %b %H:%M') $*" | tee -a $O/run.log; }
done_() { [ -f $O/marks/$1 ]; }
mark() { date > $O/marks/$1; say "$1 done"; }
stop() { say "STOPPED: $*"; exit 1; }
# The bar: what is running; how many blocks it will take nobody knows before.
progress() { python3 - "$1" "$2" "$O" "$P" "$TITLE" "$T" "$E" <<'PY'
import json,sys,time
now,minutes,O,P,title,T,E=sys.argv[1:]
json.dump({"title":title+", from its cards alone","process":"any_set/run.sh "+E,"log":f"{O}/{now}.log","output":O+"/run.log",
  "steps":[{"name":now.replace("_"," "),"minutes":int(minutes),"done":now+" done","started":int(time.time())}]},open(P,"w"))
PY
}

# 1. What the networks can't see of this set's choices: told, not stopped for.
if ! done_ inputs; then
  progress inputs 15; nice mix doppelgang.check_inputs $E --games 60 --minutes 10 --workers $W > $O/inputs.log 2>&1 </dev/null || say "the check of the inputs failed, see $O/inputs.log"
  mark inputs
fi

# 2. Its decks, each with every network.
if ! done_ bootstrap; then
  progress bootstrap 150; say "bootstrap"; tries=0
  until nice mix doppelgang.train $E --bootstrap $own $first >> $O/bootstrap.log 2>&1 </dev/null && nice mix run $HERE/networks.exs $E $T >> $O/bootstrap.log 2>&1 </dev/null; do
    tries=$((tries + 1)); [ $tries -lt 4 ] || stop "bootstrap, see $O/bootstrap.log"; say "bootstrap broke off ($tries), on from there"
    nice mix doppelgang.train $E --cycle --cycles 2 $own $first >> $O/bootstrap.log 2>&1 </dev/null
  done
  mark bootstrap
fi

ended() { elixir -e '[f, k] = System.argv(); s = case File.read(f) do {:ok, b} -> :erlang.binary_to_term(b); _ -> %{} end; IO.puts(if k == "turn", do: Map.get(s, :finished, length(Map.get(s, :ended, []))), else: length(Map.get(s, :standing, List.duplicate(0, 10))))' $T/improve/state.etf $1; }
# turns LOG COUNT: so many turns, each with fewer drafts when one breaks (it may have been memory).
turns() {
  local name=$1 tries=0 n end; n=$(ended turn); [ -f $O/marks/until_$name ] || echo $((n + $2)) > $O/marks/until_$name; end=$(cat $O/marks/until_$name)
  while [ $n -lt $end ]; do
    pods=$(( PRACTICE * (4 - tries) / 4 )); [ $pods -ge 1 ] || pods=1; also=(); [ -n "$(find $SAVED/$E -name run.json 2>/dev/null | head -1)" ] && also=(--also $SAVED)
    # Every block looks for decks nobody drafts yet.
    nice mix doppelgang.improve $E --hours 1000 --decks $((end - n)) --practice-pods $pods --check-pods $CHECK --check-every 2 --searches $SEARCHES --worse-by 0.43 \
      --quick-games $QUICK --hunt 4 $also $own $small >> $O/$name.log 2>&1 </dev/null; S=$?
    now=$(ended turn); say "$name: status $S, turn $now of $end"
    if [ $S -ne 0 ] || [ $now -le $n ]; then tries=$((tries + 1)); [ $tries -lt 4 ] || stop "$name broke $tries times, see $O/$name.log"; else tries=0; fi
    n=$now
  done
}
# drafts NAME COUNT FREE NETWORKS: finished bots draft and play, every game noted; kept for later training.
drafts() {
  $HERE/snap.sh $E $T $4 >> $O/$1.log 2>&1 || stop "no networks for $1"; mkdir -p $O/$1; try=1
  until FREE=$3 nice mix run $HERE/ours.exs $E $4 $2 $W $O/$1 >> $O/$1.log 2>&1 </dev/null; do
    say "$1 broke off ($try)"; try=$((try + 1)); [ $try -le 3 ] || stop "$1, see $O/$1.log"
  done
  python3 $HERE/read.py "$TITLE, $1" $O/$1 $O/$1.json $T/improve/log.md > $O/$1.md 2>&1 || stop "read.py $1"; cat $O/$1.md >> $O/run.log
}

# 3. Blocks: every deck has its cards searched once, all networks learn, then a look at the set. Until two looks in a row say that
#    nothing changes any more, each against the two before it (slow drifts too).
b=1; quiet=0
while :; do
  [ $b -le $MAX_BLOCKS ] || { say "NOT SETTLED after $MAX_BLOCKS blocks"; break; }
  if ! done_ block_$b; then
    decks=$(ended decks); n=$(( (decks + SEARCHES - 1) / SEARCHES )); n=$(( n + n % 2 ))
    progress block_$b $((n * 110)); say "block $b: $n turns for $decks decks"; turns block_$b $n; mark block_$b
  fi
  if ! done_ look_$b; then progress look_$b 110; drafts look_$b $LOOK yes $O/nets_look; rm -rf $O/nets_look; mark look_$b; fi
  if [ $b -ge 3 ]; then
    if python3 $HERE/settled.py $O/look_$b $O/look_$((b - 1)) $O/look_$((b - 2)) > $O/settled_$b.txt 2>&1; then quiet=$((quiet + 1)); else quiet=0; fi
    say "look $b: $(tr '\n' ';' < $O/settled_$b.txt)"
  fi
  [ -n "$ROUNDS_ONLY" ] && [ $b -ge $ROUNDS_ONLY ] && { say "ROUNDS DONE"; exit 0; }
  [ $quiet -ge 2 ] && { say "SETTLED after $b blocks"; break; }
  b=$((b + 1))
done

# 4. The exam, the picture, and a file nobody writes to again: only then may anybody look elsewhere.
for x in "exam_free $EXAM yes" "exam_even $EVEN no"; do set -- ${=x}; done_ $1 || { progress $1 $((EXAM / 3)); drafts $1 $2 $3 $O/nets_exam; mark $1; }; done
if ! done_ frozen; then
  F=priv/sets/$E.txt; [ -f $F ] || F=$(ls priv/cubes/$E*.txt 2>/dev/null | head -1)
  python3 $HERE/picture.py "$TITLE" $F $O/picture $O/exam_free $O/exam_even > $O/picture.log 2>&1 || stop "picture, see $O/picture.log"
  rm -f $O/frozen.tar.gz; { echo "code $(git rev-parse HEAD)"; date; find $O/nets_exam -type f | sort | xargs shasum -a 256; } > $O/exam_networks.txt
  tar czf $O/frozen.tmp -C $O picture.md picture.json exam_free.md exam_free.json exam_free exam_even.md exam_even.json exam_even exam_networks.txt || stop "tar"
  mv $O/frozen.tmp $O/frozen.tar.gz; chmod 444 $O/frozen.tar.gz; (cd $O && shasum -a 256 frozen.tar.gz > frozen.sha256 && shasum -c frozen.sha256) || stop "checksum"; mark frozen
fi
say "ALL DONE"
