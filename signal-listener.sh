#!/bin/bash
# Container entrypoint: runs the stock docker-entrypoint.sh (which execs
# mysqld), forwards SIGINT (Ctrl+C) and SIGTERM (docker stop) to it as SIGTERM
# so that MySQL shuts down cleanly, and exits with mysqld's own exit status.
#
# See https://dev.to/mdemblani/docker-container-uncaught-kill-signal-10l6

pid=
stop=

# True once mysqld answers a ping (even one it refuses to authenticate).
ready() {
    mysqladmin ping -h 127.0.0.1 --silent >/dev/null 2>&1
}

forward() {
    stop=1
    # No child yet: the check after the launch below forwards the signal.
    [ -n "$pid" ] || return
    # A SIGTERM that arrives while mysqld is starting up kills it before it can
    # shut down in an orderly way (exit 143), so hold the signal until the
    # server is ready, or has gone.
    while kill -0 "$pid" 2>/dev/null && ! ready; do
        sleep 0.2
    done
    echo "Stopping PID $pid"
    kill -TERM "$pid" 2>/dev/null
}

# Trap before starting the child: with no trap set, a signal is either ignored
# (this shell is PID 1) or kills the shell, and the server never hears of it.
trap forward INT TERM

/usr/local/bin/docker-entrypoint.sh mysqld &
pid=$!
[ -z "$stop" ] || forward

# A trapped signal makes wait return early (status > 128) while the child is
# still shutting down, so wait until it is gone, then collect its real status.
while kill -0 "$pid" 2>/dev/null; do
    wait "$pid"
done
wait "$pid"
exit $?
