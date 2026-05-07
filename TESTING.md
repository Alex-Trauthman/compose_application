# Guia de Testes e Validação - Projeto SD

Este documento descreve como validar o funcionamento do cluster de sistemas distribuídos, incluindo balanceamento de carga, replicação de banco de dados e tolerância a falhas. É uma documentação gerada via IA mesmo, se quiser atualizar sinta-se livre.

## 1. Iniciando o Cluster

Certifique-se de que você está na raiz do projeto e execute:

```bash
docker-compose up -d --build
```

Aguarde alguns segundos para que todos os serviços passem nos *healthchecks*. Você pode verificar o status com:

```bash
docker-compose ps
```

## 2. Simulação de Carga com Locust

O Locust está configurado para rodar automaticamente.

1. Acesse a interface web do Locust: [http://localhost:8089](http://localhost:8089)
2. Configure o número de usuários (ex: 10) e a taxa de subida (spawn rate, ex: 2).
3. O Host deve ser `http://nginx` (dentro da rede do docker) ou `http://localhost` se estiver rodando localmente fora do docker (mas o container locust já aponta para o nginx internamente).
4. Clique em "Start swarming".

### O que o teste faz:
- **GET /dados**: Lê registros das réplicas (app1 lê de replica1, app2 de replica2).
- **POST /dados**: Insere novos registros no Master.
- **GET /health**: Verifica a saúde das instâncias.

## 3. Verificando o Balanceamento de Carga (50/50)

O Nginx está configurado para distribuir as requisições entre `app1` e `app2`. Para verificar se a distribuição está equilibrada, execute:

```bash
docker logs nginx 2>&1 | grep "upstream:" | awk -F'upstream: ' '{print $2}' | sort | uniq -c
```

Você deverá ver uma contagem aproximada de 50% para cada IP/Porta dos apps.

## 4. Verificando a Replicação de Dados

Quando você faz um `POST /dados`, o dado é gravado no `db-master`. As réplicas (`db-replica1` e `db-replica2`) devem receber esses dados quase instantaneamente.

Para verificar manualmente:

1. Insira um dado via `curl`:
   ```bash
   curl -X POST http://localhost/dados -H "Content-Type: application/json" -d '{"data": "Verificando Replicacao"}'
   ```
2. Verifique no Master:
   ```bash
   docker exec -it db-master psql -U user -d sddb -c "SELECT * FROM registros;"
   ```
3. Verifique na Réplica 1:
   ```bash
   docker exec -it db-replica1 psql -U user -d sddb -c "SELECT * FROM registros;"
   ```

## 5. Teste de Tolerância a Falhas (High Availability)

### Falha de uma Instância de App
1. Pare o `app1`:
   ```bash
   docker stop app1
   ```
2. Continue fazendo requisições para `http://localhost/dados`. O Nginx deve redirecionar tudo para o `app2` automaticamente.
3. Verifique os logs do Nginx para ver o redirecionamento.
4. Reinicie o app: `docker start app1`.

### Falha de uma Réplica de Banco
1. Pare o `db-replica1`:
   ```bash
   docker stop db-replica1
   ```
2. Tente ler dados. O `app1` (que usa a replica1) deve começar a falhar (retornar 500), mas o `app2` (que usa a replica2) continuará funcionando normalmente.
3. O Nginx detectará as falhas do `app1` (se configurado com max_fails) ou você verá erros intercalados.
4. Reinicie a réplica: `docker start db-replica1`.

## 6. Resumo dos Campos de Resposta

- `app_id`: Indica qual container processou a requisição (`app1` ou `app2`).
- `processed_by_db`: Indica se o dado veio do `master` (escrita) ou `replica` (leitura).
