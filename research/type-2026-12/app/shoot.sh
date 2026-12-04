#!/bin/sh
# shoot.sh NAME: photographs the simulator's screen in the light and the dark look, as shots/NAME-light.png and shots/NAME-dark.png
U=702F5597-A0E5-4FF0-8ED4-67C972C2CF6A
cd "$(dirname "$0")" && mkdir -p shots
for look in dark light; do
  xcrun simctl ui $U appearance $look
  python3 -c "import time; time.sleep(1.6)"
  xcrun simctl io $U screenshot "shots/$1-$look.png" >/dev/null 2>&1
done
ls -la shots | grep "$1"
