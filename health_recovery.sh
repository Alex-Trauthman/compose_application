#!/bin/sh

echo "Starting Health Recovery Daemon..."
# Delay to let other containers start up initially
sleep 15

is_container_running() {
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = "true" ]
}

# Timestamps of when containers went offline
offline_app1=0
offline_app2=0
offline_db_master=0
offline_db_replica1=0
offline_db_failover=0

while true; do
    now=$(date +%s)
    
    # Monitor app1
    if is_container_running app1; then
        offline_app1=0
    else
        if [ "$offline_app1" -eq 0 ]; then
            offline_app1=$now
        elif [ $((now - offline_app1)) -ge 60 ]; then
            echo "[Health Recovery] app1 offline for 60s. Restarting..."
            docker start app1 >/dev/null 2>&1
            offline_app1=0
        fi
    fi

    # Monitor app2
    if is_container_running app2; then
        offline_app2=0
    else
        if [ "$offline_app2" -eq 0 ]; then
            offline_app2=$now
        elif [ $((now - offline_app2)) -ge 60 ]; then
            echo "[Health Recovery] app2 offline for 60s. Restarting..."
            docker start app2 >/dev/null 2>&1
            offline_app2=0
        fi
    fi

    # Monitor db-replica1
    if is_container_running db-replica1; then
        offline_db_replica1=0
    else
        if [ "$offline_db_replica1" -eq 0 ]; then
            offline_db_replica1=$now
        elif [ $((now - offline_db_replica1)) -ge 60 ]; then
            echo "[Health Recovery] db-replica1 offline for 60s. Restarting..."
            docker start db-replica1 >/dev/null 2>&1
            offline_db_replica1=0
        fi
    fi

    # Monitor db-failover
    if is_container_running db-failover; then
        offline_db_failover=0
    else
        if [ "$offline_db_failover" -eq 0 ]; then
            offline_db_failover=$now
        elif [ $((now - offline_db_failover)) -ge 60 ]; then
            echo "[Health Recovery] db-failover offline for 60s. Restarting..."
            docker start db-failover >/dev/null 2>&1
            offline_db_failover=0
        fi
    fi

    # Monitor db-master
    # Master is recovered after 20 seconds, allowing failover monitor to promote standby first
    if is_container_running db-master; then
        offline_db_master=0
    else
        if [ "$offline_db_master" -eq 0 ]; then
            offline_db_master=$now
        elif [ $((now - offline_db_master)) -ge 20 ]; then
            echo "[Health Recovery] db-master offline for 20s. Restarting..."
            docker start db-master >/dev/null 2>&1
            offline_db_master=0
        fi
    fi

    sleep 5
done
