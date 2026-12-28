#!/bin/sh
set -eu
REPS="${REPS:-5}"
VREPS="${VREPS:-3}"
uptime
./build/second-bench --model none --profile
./build/second-bench --model ear    --seconds 10 --reps "$REPS"  --threads 1,2,4
./build/second-bench --model ear4   --seconds 10 --reps "$REPS"  --threads 1,2,4
./build/second-bench --model scribe --seconds 10 --reps "$REPS"  --threads 1,2,4
./build/second-bench --model voice  --seconds 10 --reps "$VREPS" --threads 1,2,4
./build/second-bench --model voice4 --seconds 10 --reps "$VREPS" --threads 1,2,4
./build/second-bench --model stream --reps "$REPS"
uptime
