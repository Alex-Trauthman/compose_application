#!/bin/bash

# Cores para o dashboard
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Diretório exclusivo para estado do watcher (não polui /tmp do sistema)
WATCHER_STATE_DIR="$(dirname "$0")/.watcher_state"
mkdir -p "$WATCHER_STATE_DIR"

# Funcao para limpar a tela de forma limpa (evita artefatos ao copiar texto)
clear_screen() {
    clear 2>/dev/null || tput clear 2>/dev/null || echo -ne "\033[H\033[J"
}

# Validar se o Docker Daemon esta rodando
if ! docker info >/dev/null 2>&1; then
    echo -e "${RED}Erro: O Docker daemon não está rodando!${NC}"
    echo -e "Por favor, inicie o Docker antes de executar o watcher."
    echo -e "Exemplo: ${YELLOW}sudo systemctl start docker${NC}"
    exit 1
fi

# Funcao helper para verificar se um container esta rodando
is_container_running() {
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == "true" ]
}

# Cache de IPs dos apps para mapear mesmo se cairem
CACHE_IP_APP1=""
CACHE_IP_APP2=""

update_ips() {
    if is_container_running app1; then
        CACHE_IP_APP1=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' app1)
    fi
    if is_container_running app2; then
        CACHE_IP_APP2=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' app2)
    fi

    # Fallback por dedução se um dos apps estiver parado e não tiver IP em cache
    if [ -z "$CACHE_IP_APP1" ] && [ -n "$CACHE_IP_APP2" ]; then
        local other_ip=$(docker logs nginx 2>&1 | grep "upstream:" | tail -n 100 | \
                         sed -E 's/.*upstream: ([0-9.]+):8000.*/\1/' | \
                         grep -E "^[0-9.]+$" | grep -v "$CACHE_IP_APP2" | head -n 1)
        if [ -n "$other_ip" ]; then
            CACHE_IP_APP1="$other_ip"
        fi
    elif [ -z "$CACHE_IP_APP2" ] && [ -n "$CACHE_IP_APP1" ]; then
        local other_ip=$(docker logs nginx 2>&1 | grep "upstream:" | tail -n 100 | \
                         sed -E 's/.*upstream: ([0-9.]+):8000.*/\1/' | \
                         grep -E "^[0-9.]+$" | grep -v "$CACHE_IP_APP1" | head -n 1)
        if [ -n "$other_ip" ]; then
            CACHE_IP_APP2="$other_ip"
        fi
    fi
}

# Funcao para desenhar o header
draw_header() {
    echo -e "${CYAN}┌────────────────────────────────────────────────────────────────────┐"
    echo -e "│              COMMAND CENTER - DISTRIBUTED ARCHITECTURE             │"
    echo -e "└────────────────────────────────────────────────────────────────────┘${NC}"
    echo -e "Status: $(date)"
}

# Funcao para monitorar o Nginx (Balanceamento)
monitor_nginx() {
    echo -e "\n${YELLOW}[1] LOAD BALANCER (NGINX - ROUND ROBIN 50/50)${NC}"
    
    update_ips

    if ! is_container_running nginx; then
        echo -e "  -> ${RED}Nginx está OFFLINE (Não é possível obter estatísticas de balanceamento)${NC}"
        return
    fi

    local count_app1=0
    local count_app2=0
    
    while read -r count ip; do
        if [ -n "$CACHE_IP_APP1" ] && [ "$ip" == "$CACHE_IP_APP1" ]; then
            count_app1=$count
        elif [ -n "$CACHE_IP_APP2" ] && [ "$ip" == "$CACHE_IP_APP2" ]; then
            count_app2=$count
        fi
    done < <(docker logs nginx 2>&1 | grep "upstream:" | \
             sed -E 's/.*upstream: ([0-9.]+):8000.*/\1/' | \
             grep -E "^[0-9.]+$" | sort | uniq -c)
             
    local total=$((count_app1 + count_app2))
    
    # Exibir app1
    local status_app1=""
    if is_container_running app1; then status_app1=" (${GREEN}ONLINE${NC})"; else status_app1=" (${RED}OFFLINE${NC})"; fi
    local ip_app1_display=${CACHE_IP_APP1:-"IP Desconhecido"}
    local pct_app1="0.0"
    if [ "$total" -gt 0 ]; then
        pct_app1=$(awk -v r="$count_app1" -v t="$total" 'BEGIN { printf "%.1f", (r/t)*100 }')
    fi
    echo -e "  -> ${GREEN}app1 ($ip_app1_display)${NC}$status_app1: $count_app1 requisições ($pct_app1%)"

    # Exibir app2
    local status_app2=""
    if is_container_running app2; then status_app2=" (${GREEN}ONLINE${NC})"; else status_app2=" (${RED}OFFLINE${NC})"; fi
    local ip_app2_display=${CACHE_IP_APP2:-"IP Desconhecido"}
    local pct_app2="0.0"
    if [ "$total" -gt 0 ]; then
        pct_app2=$(awk -v r="$count_app2" -v t="$total" 'BEGIN { printf "%.1f", (r/t)*100 }')
    fi
    echo -e "  -> ${GREEN}app2 ($ip_app2_display)${NC}$status_app2: $count_app2 requisições ($pct_app2%)"
}

# Funcao para monitorar o Peso (Docker Stats)
monitor_resources() {
    echo -e "\n${YELLOW}[2] RESOURCE USAGE (CPU/MEM/NET)${NC}"
    
    running_containers=""
    for c in nginx app1 app2 db-master db-replica1 db-replica2 locust; do
        if is_container_running $c; then
            running_containers="$running_containers $c"
        fi
    done
    
    if [ -z "$running_containers" ]; then
        echo -e "  Nenhum container ativo no momento."
    else
        docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}" $running_containers 2>/dev/null
    fi
}

# Funcao para monitorar o Banco (Replicacao)
monitor_db() {
    echo -e "\n${YELLOW}[3] DATABASE CLUSTER (MASTER / REPLICA / FAILOVER)${NC}"
    
    # Master
    if is_container_running db-master; then
        count_master=$(docker exec db-master psql -U user -d sddb -t -c "SELECT count(*) FROM registros;" 2>/dev/null | xargs)
        echo -e "  Master   (db-master):   ${GREEN}ONLINE${NC}  | Registros: ${CYAN}$count_master${NC}"
    else
        echo -e "  Master   (db-master):   ${RED}OFFLINE${NC}"
    fi

    # Replica 1 (leitura normal)
    if is_container_running db-replica1; then
        count_rep1=$(docker exec db-replica1 psql -U user -d sddb -t -c "SELECT count(*) FROM registros;" 2>/dev/null | xargs)
        echo -e "  Replica  (db-replica1): ${GREEN}ONLINE${NC}  | Registros: ${CYAN}$count_rep1${NC} ${GREEN}[leitura ativa]${NC}"
    else
        echo -e "  Replica  (db-replica1): ${RED}OFFLINE${NC}"
    fi

    # db-failover (standby — só ativa quando master/replica falham)
    if is_container_running db-failover; then
        count_fo=$(docker exec db-failover psql -U user -d sddb -t -c "SELECT count(*) FROM registros;" 2>/dev/null | xargs)
        # Verificar se está em modo réplica (standby) ou promovido (leitura/escrita)
        is_standby=$(docker exec db-failover psql -U user -d sddb -t -c "SELECT pg_is_in_recovery();" 2>/dev/null | xargs)
        if [ "$is_standby" = "t" ]; then
            fo_mode="${YELLOW}[standby — aguardando]${NC}"
        else
            fo_mode="${RED}[PROMOVIDO — master temporário]${NC}"
        fi
        echo -e "  Failover (db-failover): ${GREEN}ONLINE${NC}  | Registros: ${CYAN}$count_fo${NC} $fo_mode"
    else
        echo -e "  Failover (db-failover): ${RED}OFFLINE${NC}"
    fi
    
    echo -e "\n  Replication Status:"
    if is_container_running db-master; then
        rep_status=$(docker exec db-master psql -U user -d sddb -x -c "SELECT client_addr, state, sent_lsn, write_lsn, flush_lsn, replay_lsn FROM pg_stat_replication;" 2>/dev/null | grep -E 'client_addr|state|replay_lsn')
        if [ -n "$rep_status" ]; then
            echo "$rep_status" | sed 's/^/    /'
        else
            echo -e "    ${YELLOW}Nenhuma réplica ativa conectada ao Master no momento.${NC}"
        fi
    else
        echo -e "    ${RED}Não é possível obter status de replicação (Master está OFFLINE)${NC}"
    fi
}

# Funcao para Logs em tempo real (Ultimas linhas de cada)
monitor_logs() {
    echo -e "\n${YELLOW}[4] CONSOLIDATED LIVE LOGS (Last 3 lines per service)${NC}"
    
    for c in app1 app2 db-master db-replica1 db-failover; do
        echo -e "${GREEN}--- $c ---${NC}"
        if is_container_running $c; then
            docker logs $c --tail 3 2>/dev/null
        else
            echo -e "${RED}[OFFLINE]${NC}"
        fi
    done
}

# Loop principal
while true; do
    OUTPUT=$(
        draw_header
        monitor_nginx
        monitor_resources
        monitor_db
        monitor_logs
        echo -e "\n${CYAN}──────────────────────────────────────────────────────────────────────"
        echo -e "Pressione CTRL+C para sair. Atualizando a cada 6 segundos...${NC}"
    )
    
    clear_screen
    echo "$OUTPUT"
    sleep 6
done
