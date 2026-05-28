#!/bin/bash

# Cores para feedback visual
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Limpar tela inicial
echo -e "${CYAN}┌────────────────────────────────────────────────────────────────────┐"
echo -e "│            LOCUST LOAD TEST & BALANCE VALIDATOR (50/50)            │"
echo -e "└────────────────────────────────────────────────────────────────────┘${NC}"

# 1. Validar se o Docker daemon está ativo
if ! docker info >/dev/null 2>&1; then
    echo -e "${RED}Erro: O Docker daemon não está respondendo.${NC}"
    echo -e "Por favor, inicie o Docker: ${YELLOW}sudo systemctl start docker${NC}"
    exit 1
fi

# 2. Validar se os containers necessários estão rodando
for c in nginx app1 app2 locust; do
    if [ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" != "true" ]; then
        echo -e "${RED}Erro: O container '$c' não está rodando.${NC}"
        echo -e "Certifique-se de subir o cluster antes: ${YELLOW}docker-compose up -d --build${NC}"
        exit 1
    fi
done

# Parâmetros padrão (podem ser sobrescritos por variáveis de ambiente ou argumentos)
USERS=${1:-30}
SPAWN_RATE=${2:-10}
DURATION=${3:-6s}

echo -e "Configurações do teste:"
echo -e "  -> Usuários Simultâneos: ${CYAN}$USERS${NC}"
echo -e "  -> Taxa de Subida (Spawn Rate): ${CYAN}$SPAWN_RATE/s${NC}"
echo -e "  -> Duração do Teste: ${CYAN}$DURATION${NC}"
echo -e "  -> Host Alvo: ${CYAN}http://nginx${NC}"

echo -e "\n${YELLOW}[1/2] Disparando teste de carga no Locust (Headless Mode)...${NC}"

# Limpar logs anteriores do Nginx para obter estatísticas apenas do teste atual
# (Nginx não permite truncate direto nos logs facilmente sem reiniciar, então pegaremos a diferença de requisições ou o volume gerado)
REQ_START_APP1=0
REQ_START_APP2=0
IP_APP1=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' app1)
IP_APP2=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' app2)

get_current_counts() {
    local c1=0
    local c2=0
    while read -r count ip; do
        if [ "$ip" == "$IP_APP1" ]; then
            c1=$count
        elif [ "$ip" == "$IP_APP2" ]; then
            c2=$count
        fi
    done < <(docker logs nginx 2>&1 | grep "upstream:" | \
             sed -E 's/.*upstream: ([0-9.]+):8000.*/\1/' | \
             grep -E "^[0-9.]+$" | sort | uniq -c)
    echo "$c1 $c2"
}

# Pegar contadores iniciais
read -r REQ_START_APP1 REQ_START_APP2 < <(get_current_counts)

# Executar Locust headless dentro do container
docker exec locust locust -f /mnt/locust/locustfile.py --headless -u "$USERS" -r "$SPAWN_RATE" -t "$DURATION" --host http://nginx

if [ $? -ne 0 ]; then
    echo -e "${RED}Erro: A execução do Locust falhou.${NC}"
    exit 1
fi

echo -e "\n${YELLOW}[2/2] Analisando logs do Nginx e validando balanceamento...${NC}"

# Pegar contadores finais
REQ_END_APP1=0
REQ_END_APP2=0
read -r REQ_END_APP1 REQ_END_APP2 < <(get_current_counts)

# Calcular requisições processadas durante este teste específico
TEST_APP1=$((REQ_END_APP1 - REQ_START_APP1))
TEST_APP2=$((REQ_END_APP2 - REQ_START_APP2))
TOTAL=$((TEST_APP1 + TEST_APP2))

echo -e "\n──────────────────────────────────────────────────────────────────────"
echo -e "RESULTADOS DO BALANCEAMENTO DE CARGA (Apenas neste teste):"
echo -e "──────────────────────────────────────────────────────────────────────"
echo -e "Total de requisições processadas pelos Upstreams: ${CYAN}$TOTAL${NC}"

if [ $TOTAL -gt 0 ]; then
    # Calcular porcentagem usando awk (evita dependência de bc)
    PCT_APP1=$(awk -v r="$TEST_APP1" -v t="$TOTAL" 'BEGIN { printf "%.1f", (r/t)*100 }')
    PCT_APP2=$(awk -v r="$TEST_APP2" -v t="$TOTAL" 'BEGIN { printf "%.1f", (r/t)*100 }')
    
    echo -e "  -> ${GREEN}app1${NC} ($IP_APP1): ${CYAN}$TEST_APP1${NC} requisições (${YELLOW}$PCT_APP1%${NC})"
    echo -e "  -> ${GREEN}app2${NC} ($IP_APP2): ${CYAN}$TEST_APP2${NC} requisições (${YELLOW}$PCT_APP2%${NC})"
    
    # Avaliar se está equilibrado (tolerância de +/- 10% em relação aos 50%)
    IS_BALANCED=$(awk -v r1="$TEST_APP1" -v tot="$TOTAL" 'BEGIN {
        p1 = (r1/tot)*100;
        if (p1 >= 40.0 && p1 <= 60.0) { print "yes"; } else { print "no"; }
    }')
    
    echo -e "──────────────────────────────────────────────────────────────────────"
    if [ "$IS_BALANCED" == "yes" ]; then
        echo -e "Resultado: ${GREEN}✔ SUCESSO - Distribuição 50/50 está equilibrada e funcional!${NC}"
    else
        echo -e "Resultado: ${RED}✘ FALHA - Distribuição está desequilibrada! Verifique o Nginx.${NC}"
    fi
else
    echo -e "${RED}Erro: Nenhuma requisição foi capturada nos logs do Nginx durante o teste.${NC}"
    echo -e "Verifique se a rede do Docker ou a rota para o Nginx está ativa."
fi
echo -e "──────────────────────────────────────────────────────────────────────"
