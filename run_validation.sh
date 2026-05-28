#!/bin/bash

# Cores para output
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m' # No Color

echo -e "${GREEN}Iniciando validação do sistema...${NC}"

# 1. Verificar se os containers estão rodando
echo -e "\n--- Verificando Containers ---"
containers=("nginx" "app1" "app2" "db-master" "db-replica1" "db-failover")
for c in "${containers[@]}"; do
    if [ "$(docker inspect -f '{{.State.Running}}' $c 2>/dev/null)" == "true" ]; then
        echo -e "$c: ${GREEN}RUNNING${NC}"
    else
        echo -e "$c: ${RED}DOWN${NC}"
    fi
done

# 2. Testar Health Check via Nginx
echo -e "\n--- Testando Endpoint /health via Nginx ---"
for i in {1..4}; do
    response=$(curl -s http://localhost/health)
    echo "Req $i: $response"
done

# 3. Testar Escrita (POST)
echo -e "\n--- Testando Escrita (POST /dados) ---"
post_resp=$(curl -s -X POST http://localhost/dados -H "Content-Type: application/json" -d '{"nome": "Validador", "data": "Validacao Automatica", "aceita_compartilhar": true}')
echo "Resposta POST: $post_resp"

# 4. Testar Leitura (GET)
echo -e "\n--- Testando Leitura (GET /dados) ---"
get_resp=$(curl -s http://localhost/dados)
# Verificar se o registro inserido aparece (simplificado)
if [[ $get_resp == *"Validacao Automatica"* ]]; then
    echo -e "${GREEN}Sucesso: Registro encontrado na leitura!${NC}"
else
    echo -e "${RED}Erro: Registro não encontrado na leitura.${NC}"
fi

# 5. Verificar Balanceamento
echo -e "\n--- Verificando Balanceamento de Carga (Logs Nginx) ---"
docker logs nginx 2>&1 | grep "upstream:" | tail -n 10 | awk -F'upstream: ' '{print $2}' | sort | uniq -c

echo -e "\n${GREEN}Validação concluída.${NC}"
