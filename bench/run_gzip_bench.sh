#!/usr/bin/env bash
# THROWAWAY CI EXPERIMENT -- do not merge.
# Isolated Virtuoso + Ruby 3.4 client on a private Docker network (service-name DNS,
# like Compose). Runs each mode twice, interleaved, and records Virtuoso's CPU time.
set -euo pipefail
IMG="${RUBY_IMAGE:-ontoportal/testkit-base:ruby3.4-bookworm}"
VO_IMG="${VO_IMAGE:-openlink/virtuoso-opensource-7:7.2.16}"
DIR="$(cd "$(dirname "$0")" && pwd)"
NET=vobench; VO=vobench-vo
cleanup() { docker rm -f "$VO" >/dev/null 2>&1 || true; docker network rm "$NET" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup
docker network create "$NET" >/dev/null
docker run -d --name "$VO" --network "$NET" -e DBA_PASSWORD=dba -e SPARQL_UPDATE=true -v "$DIR/initdb":/initdb.d:ro "$VO_IMG" >/dev/null
for i in $(seq 1 60); do docker exec "$VO" sh -c "echo 'status();' | isql localhost:1111 dba dba" >/dev/null 2>&1 && break; sleep 2; done
echo "BENCH virtuoso EnabledGzipContent: $(docker exec "$VO" grep -E '^EnabledGzipContent' /database/virtuoso.ini | tr -s ' ')"
rb() { docker run --rm --network "$NET" -e VO_HOST="$VO" -v "$DIR":/b:ro "$IMG" ruby /b/vo_gzip_bench.rb "$@"; }
srv_cpu_us() { docker exec "$VO" awk '/^usage_usec/{print $2}' /sys/fs/cgroup/cpu.stat; }
rb load
for round in 1 2; do
  for mode in gzip identity identity_newconn; do
    before=$(srv_cpu_us); rb "$mode" | sed "s/^BENCH /BENCH round=$round /"; after=$(srv_cpu_us)
    echo "BENCH round=$round mode=$mode server_cpu_total=$(( (after - before) / 1000 ))ms"
  done
done
