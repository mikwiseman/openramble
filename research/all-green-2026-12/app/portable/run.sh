#!/bin/sh
# Use only in the throwaway Linux kit produced by prepare.py.
set -eu
umask 077
cd "$(dirname "$0")"
test "$(uname -s)" = Linux && test -f SHA256SUMS || exit 2
case "$#" in 0) mode=--full ;; 1) mode=$1 ;; *) exit 2 ;; esac
case "$mode" in --full|--c-only|--unit) ;; *) exit 2 ;; esac
sha256sum --quiet -c SHA256SUMS
cc -std=c99 -O3 -ffp-contract=off -Wall -Wextra -Werror -pedantic unit.c -lm -o kernels
./kernels "$mode"
if test "$mode" != --full; then exit 0; fi

cc -std=c99 -O3 -ffp-contract=off -Wall -Wextra -Werror -pedantic -c speaker.c -o speaker.o
export CARGO_TARGET_DIR="$PWD/target" CARGO_NET_OFFLINE=true
cargo rustc --offline --release -j 1 -p ramble-core --example portable -- \
    -C "link-arg=$PWD/speaker.o" -C link-arg=-lm
"$CARGO_TARGET_DIR/release/examples/portable"
