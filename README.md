# Simulação de Arquitetura Distribuída - Cenário 02
**Universidade Estadual do Tocantins (Unitins)**  
**Disciplina:** Sistemas Distribuídos  
**Professor:** Mailson Oliveira  
**Alunos:** Alex Andrade Trauthman e Leonardo Cerqueira Brasil

---

## 🏛️ Sobre o Projeto
Este projeto simula uma arquitetura de alta disponibilidade, distribuição de carga e resiliência de banco de dados (Cenário 02). Ele utiliza um balanceador de carga para distribuir tráfego entre instâncias de aplicação e implementa um mecanismo de **failover autônomo** para o banco de dados.

### Componentes da Arquitetura:
- **Load Balancer:** Nginx (Algoritmo Round Robin 50/50).
- **Aplicação:** 2 Instâncias FastAPI (Python 3.11) rodando sob Uvicorn.
- **Banco de Dados (Cluster Postgres 15):**
  - **`db-master`**: Banco principal de escrita.
  - **`db-replica1`**: Réplica ativa para leituras (*Streaming Replication*).
  - **`db-failover`**: Banco de contingência. Durante a operação normal, ele permanece ocioso (sem rodar o PostgreSQL). Ao detectar a queda do master, ele realiza um backup físico da réplica (`db-replica1`), remove o `standby.signal` e assume a escrita como o novo nó **Primário**.
- **Monitoramento e Auto-Recuperação:**
  - **`health-recovery`**: Container que monitora a saúde das aplicações e do banco principal, restaurando-os automaticamente caso fiquem offline por determinado tempo.
  - **`locust`**: Ferramenta de testes de carga.

---

## 🛠️ Descrição dos Scripts do Projeto

O comportamento dinâmico do cluster é controlado pelos seguintes scripts:

### 1. [setup-master.sh](file:///home/alekstrautima/projetoSD/db/master/setup-master.sh)
- **Onde roda:** Executado apenas no container `db-master` durante a sua primeira inicialização (`/docker-entrypoint-initdb.d/`).
- **Função:** 
  - Cria a tabela `registros` utilizada pela aplicação.
  - Cria o usuário de replicação `replicator` com a senha `rep_password`.
  - Habilita conexões de replicação no arquivo de controle de acessos `pg_hba.conf`.
  - Configura o nível de logs para registrar todas as queries executadas (`log_statement = 'all'`).

### 2. [setup-replica.sh](file:///home/alekstrautima/projetoSD/db/replica/setup-replica.sh)
- **Onde roda:** É o script de entrada (`entrypoint`) compartilhado por ambos os nós de réplica: `db-replica1` e `db-failover`.
- **Função para `db-replica1`:**
  - Aguarda o `db-master` ficar pronto.
  - Se a pasta de dados estiver vazia, executa o `pg_basebackup` apontando para o master com o parâmetro `--write-recovery-conf` (que cria o arquivo `standby.signal` e a configuração de conexão).
  - Inicia o PostgreSQL como réplica (modo *Standby* de leitura).
- **Função para `db-failover`:**
  - Inicialmente, **não inicia o PostgreSQL**. Fica em loop no bash esperando o `db-master` estar pronto e depois monitorando até ele cair.
  - Quando o master cai, conecta-se a réplica ativa (`db-replica1`), clona seus dados via `pg_basebackup` para ter o estado mais atualizado possível, **remove o arquivo `standby.signal`** para iniciar em modo de escrita, e inicia o PostgreSQL.

### 3. [health_recovery.sh](file:///home/alekstrautima/projetoSD/health_recovery.sh)
- **Onde roda:** Dentro do container `health-recovery` que possui o Docker CLI instalado e o socket `/var/run/docker.sock` montado.
- **Função:**
  - Roda em loop verificando a saúde dos containers (`app1`, `app2`, `db-replica1`, `db-failover`, `db-master`).
  - Se um container cair, monitora o tempo dele offline.
  - Se `app1`, `app2` ou `db-replica1` ficarem offline por 60 segundos, executa `docker start <container>` para recuperá-los.
  - Se `db-master` ficar offline por 20 segundos, faz o mesmo. Esse tempo de 20s é ligeiramente maior para garantir que o monitor de failover tenha tempo de clonar os dados da réplica e assumir antes do master tentar subir de novo.

### 4. [run_validation.sh](file:///home/alekstrautima/projetoSD/run_validation.sh)
- **Onde roda:** Executado manualmente pelo administrador no host.
- **Função:**
  - Verifica rapidamente a saúde de todos os containers ativos.
  - Faz requisições de teste HTTP `GET /health` pelo Nginx.
  - Executa um teste de escrita `POST /dados` e de leitura `GET /dados` para checar a consistência do banco.
  - Imprime as estatísticas de tráfego de logs do Nginx para comprovar visualmente a divisão 50/50 das requisições.

### 5. [watcher.sh](file:///home/alekstrautima/projetoSD/watcher.sh)
- **Onde roda:** Executado manualmente no host.
- **Função:**
  - Dashboard interativo em tempo real que mostra estatísticas de uso de CPU, memória e rede dos containers.
  - Mostra a quantidade de registros em cada banco de dados e o modo de operação de cada um (Master, Replica ativa ou Failover Promovido).
  - Consolida os últimos logs de depuração de cada serviço na tela.

---

## 🚀 Como Rodar

### Pré-requisitos:
- Docker e Docker Compose instalados.
- Docker Daemon ativo.

### Passo a Passo:

1. **Subir o Cluster:**
   Na raiz do projeto, execute:
   ```bash
   docker-compose up -d --build
   ```

2. **Acessar a Interface Web da Aplicação:**
   Abra o navegador em: [http://localhost](http://localhost)
   * Aqui você pode gravar dados e ver qual instância de aplicação (`app1` ou `app2`) está respondendo.

3. **Acessar o Locust (Teste de Carga):**
   Abra: [http://localhost:8089](http://localhost:8089)
   * **Host sugerido no painel:** `http://172.18.0.7` (IP do Nginx).
   * **Users:** 50 | **Spawn Rate:** 5.

---

## 🧪 Validação Técnica (Roteiro de Apresentação)

### 1. Verificar Balanceamento de Carga 50/50
Execute carga no Locust e rode o comando abaixo para confirmar a distribuição equilibrada das requisições entre os IPs das aplicações:
```bash
docker logs nginx 2>&1 | grep "upstream:" | awk -F'upstream: ' '{print $2}' | sort | uniq -c
```

### 2. Verificar que o Failover está Ocioso Inicialmente
Durante a operação normal, exiba os logs do `db-failover`. O PostgreSQL não estará rodando nele:
```bash
docker logs db-failover
```
*Deverá mostrar apenas que ele está monitorando o master: `db-master is online! db-failover is now monitoring it...`*

### 3. Simular Queda do Banco Master e Testar Failover
Pare o banco de dados master:
```bash
docker stop db-master
```

Monitore os logs do `db-failover` para visualizar a transição automática:
```bash
docker logs db-failover
```
*Você verá ele copiando da réplica (`pg_basebackup`) e iniciando o banco: `Starting PostgreSQL as Primary...`*

Valide que ele iniciou como **Primário (Aceitando escrita)** e não como réplica:
```bash
docker exec db-failover psql -U user -d sddb -c "SELECT pg_is_in_recovery();"
```
*O retorno deve ser `f` (false).*

### 4. Testar Gravação pós-Failover no Navegador
Acesse [http://localhost](http://localhost) e grave um novo registro. A escrita funcionará com sucesso! Verifique nos logs da aplicação que o banco de failover processou a gravação:
```bash
docker logs app1 --tail 5
```
*(Mensagem exibida: `Escrita OK via failover: '...'`)*

### 5. Recuperação Automática do Master (Auto-Healing)
Aguarde 20 segundos após a queda do master. O container `health-recovery` irá reerguê-lo. Confirme com:
```bash
docker ps --filter name=db-master
```
Grave um novo registro na interface. Os logs mostrarão que as novas escritas voltaram para o `db-master` original automaticamente.

### 6. Simular Queda de uma Aplicação
Pare o container `app1`:
```bash
docker stop app1
```
Acesse [http://localhost](http://localhost). A página continuará respondendo perfeitamente via `app2`, demonstrando tolerância a falhas na camada de aplicação.

---
**Unitins - 2026**
