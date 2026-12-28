#!/bin/sh
# Runs the package's tests against a real RabbitMQ in Docker, with
# coverage: ./test.sh [binx test arguments]
#
# RabbitMQ 4.4 by default; 4.3 with RABBITMQ_VERSION=4.3 ./test.sh, and
# both, one after the other, with ./test.sh --all.
#
# The server listens on 127.0.0.1:55772 (AMQP) and 127.0.0.1:55773 (the
# management API), with the user binx (tests/data/rabbitmq.conf).
set -eu
cd "$(dirname "$0")"

if [ "${1:-}" = "--all" ]; then
  shift
  for v in 4.3 4.4; do
    echo "== rabbitmq $v"
    RABBITMQ_VERSION=$v ./test.sh "$@" || exit 1
  done
  exit 0
fi

case "${RABBITMQ_VERSION:-4.4}" in
  4.3) image=rabbitmq:4.3.9-alpine ;;
  4.4) image=rabbitmq:4.4.2-alpine ;;
  *) echo "test.sh: RabbitMQ 4.3 or 4.4" >&2; exit 2 ;;
esac

name=binx-queue-rabbitmq-test
docker rm -fv "$name" >/dev/null 2>&1 || true
docker run -d --name "$name" -p 127.0.0.1:55772:5672 -p 127.0.0.1:55773:15672 \
  -v "$PWD/tests/data/rabbitmq.conf:/etc/rabbitmq/rabbitmq.conf:ro" \
  -v "$PWD/tests/data/enabled_plugins:/etc/rabbitmq/enabled_plugins:ro" \
  -v "$PWD/tests/data/metrics.conf:/etc/rabbitmq/conf.d/90-binx-metrics.conf:ro" \
  "$image" >/dev/null

# KEEP=1 leaves the server running afterwards, to run single test files.
if [ -z "${KEEP:-}" ]; then
  trap 'docker rm -fv "$name" >/dev/null 2>&1' EXIT
fi

# Ready when it accepts AMQP connections.
tries=0
until docker exec -u rabbitmq "$name" rabbitmq-diagnostics -q check_port_connectivity >/dev/null 2>&1; do
  tries=$((tries + 1))
  if [ "$tries" -gt 90 ]; then
    echo "test.sh: RabbitMQ didn't start" >&2
    docker logs "$name" >&2
    exit 1
  fi
  sleep 1
done

binx test --coverage --min 100 --timeout 60 "$@"
