from fastapi import FastAPI, HTTPException, Request, Form
from fastapi.responses import HTMLResponse
from fastapi.staticfiles import StaticFiles
from fastapi.templating import Jinja2Templates
from pydantic import BaseModel
import psycopg2
import psycopg2.errors
from psycopg2.extras import RealDictCursor
import os
import logging
from datetime import datetime
import uuid
import time

# State variables to cache database failures (10 seconds ttl)
LAST_MASTER_FAIL_TIME = 0.0
LAST_REPLICA_FAIL_TIME = 0.0

# Setup logging
logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s [%(levelname)s] %(message)s',
    handlers=[logging.StreamHandler()]
)
logger = logging.getLogger("distributed_app")

app = FastAPI()
templates = Jinja2Templates(directory="templates")
app.mount("/static", StaticFiles(directory="static"), name="static")

# Environment variables
MASTER_DATABASE_URL = os.getenv("MASTER_DATABASE_URL")
REPLICA_DATABASE_URL = os.getenv("REPLICA_DATABASE_URL")
FAILOVER_DATABASE_URL = os.getenv("FAILOVER_DATABASE_URL")
APP_ID = os.getenv("APP_ID", "unknown")

REQUESTS_COUNTER = 0

@app.middleware("http")
async def count_requests(request: Request, call_next):
    global REQUESTS_COUNTER
    # Ignorar health check, arquivos estáticos e rotas internas na contagem de requisições de usuário
    if not request.url.path.startswith("/health") and not request.url.path.startswith("/static") and not request.url.path.startswith("/internal/"):
        REQUESTS_COUNTER += 1
    response = await call_next(request)
    return response

class Registro(BaseModel):
    nome: str
    data: str
    aceita_compartilhar: bool = False

def get_db_connection(url, timeout=1):
    try:
        conn = psycopg2.connect(url, cursor_factory=RealDictCursor, connect_timeout=timeout)
        return conn
    except Exception as e:
        logger.error(f"Database connection error: {e} | URL: {url}")
        return None

def get_db_stats(url):
    conn = get_db_connection(url, timeout=1)
    if not conn:
        return {"status": "OFFLINE", "connections": 0, "reads": 0, "writes": 0}
    try:
        with conn.cursor() as cur:
            cur.execute("""
                SELECT numbackends, 
                       tup_returned AS reads, 
                       tup_inserted + tup_updated + tup_deleted AS writes 
                FROM pg_stat_database 
                WHERE datname = 'sddb';
            """)
            row = cur.fetchone()
            if row:
                return {
                    "status": "ONLINE",
                    "connections": int(row["numbackends"]),
                    "reads": int(row["reads"] or 0),
                    "writes": int(row["writes"] or 0)
                }
            return {"status": "ONLINE", "connections": 0, "reads": 0, "writes": 0}
    except Exception as e:
        logger.error(f"Error querying DB stats: {e}")
        return {"status": "ONLINE", "connections": 0, "reads": 0, "writes": 0}
    finally:
        conn.close()

def get_app_stats_sync(target_app_id):
    if target_app_id == APP_ID:
        return {"status": "ONLINE", "requests": REQUESTS_COUNTER}
    try:
        import urllib.request
        import json
        url = f"http://{target_app_id}:8000/internal/stats"
        with urllib.request.urlopen(url, timeout=0.8) as response:
            if response.status == 200:
                data = json.loads(response.read().decode())
                return {"status": "ONLINE", "requests": data.get("requests", 0)}
    except Exception:
        pass
    return {"status": "OFFLINE", "requests": 0}

@app.get("/internal/stats")
def get_internal_stats():
    return {"requests": REQUESTS_COUNTER}

@app.get("/api/status")
def get_cluster_status():
    app1_stats = get_app_stats_sync("app1")
    app2_stats = get_app_stats_sync("app2")
    
    db_master_stats = get_db_stats(MASTER_DATABASE_URL)
    db_replica1_stats = get_db_stats(REPLICA_DATABASE_URL)
    db_failover_stats = get_db_stats(FAILOVER_DATABASE_URL)
    
    return {
        "apps": {
            "app1": app1_stats,
            "app2": app2_stats
        },
        "dbs": {
            "db-master": db_master_stats,
            "db-replica1": db_replica1_stats,
            "db-failover": db_failover_stats
        }
    }

import threading

MASTER_CONN_LOCK = threading.Lock()
REPLICA_CONN_LOCK = threading.Lock()

def get_fallback_read_connection():
    conn = get_db_connection(FAILOVER_DATABASE_URL)
    if conn:
        return conn, "failover"
    conn = get_db_connection(MASTER_DATABASE_URL)
    if conn:
        return conn, "master"
    # Ultimate fallback to replica1 just in case
    conn = get_db_connection(REPLICA_DATABASE_URL)
    if conn:
        return conn, "replica1"
    return None, None

def get_read_connection():
    """Returns (conn, db_used). Tries replica1 first, falls back to failover, then master."""
    global LAST_REPLICA_FAIL_TIME
    
    now = time.time()
    if now - LAST_REPLICA_FAIL_TIME < 5.0:
        # Replica1 was offline recently, bypass it
        return get_fallback_read_connection()
        
    # Non-blocking lock check to prevent thundering herd / threadpool exhaustion
    acquired = REPLICA_CONN_LOCK.acquire(blocking=False)
    if not acquired:
        logger.info(f"[{APP_ID}] Replica1 connection check in progress by another thread. Bypassing to fallback.")
        return get_fallback_read_connection()
        
    try:
        conn = get_db_connection(REPLICA_DATABASE_URL)
        if conn:
            return conn, "replica1"
            
        logger.warning("Replica1 offline, falling back to db-failover for read...")
        LAST_REPLICA_FAIL_TIME = time.time()
        return get_fallback_read_connection()
    finally:
        REPLICA_CONN_LOCK.release()


def get_failover_write_connection():
    conn = get_db_connection(FAILOVER_DATABASE_URL)
    if conn:
        return conn, "failover"
    
    # Fallback to master if failover is also down
    conn = get_db_connection(MASTER_DATABASE_URL)
    if conn:
        return conn, "master"
    return None, None

def get_write_connection():
    """Returns (conn, db_used). Tries master first, falls back to failover."""
    global LAST_MASTER_FAIL_TIME
    
    now = time.time()
    if now - LAST_MASTER_FAIL_TIME < 5.0:
        # Master was offline recently, bypass and try failover first
        return get_failover_write_connection()

    # Non-blocking lock check to prevent thundering herd / threadpool exhaustion
    acquired = MASTER_CONN_LOCK.acquire(blocking=False)
    if not acquired:
        logger.info(f"[{APP_ID}] Master connection check in progress by another thread. Bypassing to db-failover.")
        return get_failover_write_connection()
        
    try:
        conn = get_db_connection(MASTER_DATABASE_URL)
        if conn:
            return conn, "master"
            
        logger.warning(f"[{APP_ID}] Master offline, tentando db-failover para escrita...")
        LAST_MASTER_FAIL_TIME = time.time()
        return get_failover_write_connection()
    finally:
        MASTER_CONN_LOCK.release()


@app.get("/", response_class=HTMLResponse)
def read_root(request: Request):
    conn, db_source = get_read_connection()
    records = []
    if conn:
        try:
            with conn.cursor() as cur:
                # Filter only shared records
                cur.execute("SELECT id, nome, ip, data, criado_em FROM registros WHERE aceita_compartilhar = TRUE ORDER BY criado_em DESC LIMIT 10")
                records = cur.fetchall()
        except Exception as e:
            logger.error(f"Read error: {e}")
        finally:
            conn.close()
    
    return templates.TemplateResponse(
        request,
        "index.html",
        {"app_id": APP_ID, "records": records}
    )


@app.post("/web/add")
def web_add(request: Request, nome: str = Form(...), data: str = Form(...), aceita_compartilhar: bool = Form(False)):
    client_ip = request.client.host
    forwarded = request.headers.get("X-Forwarded-For")
    if forwarded:
        client_ip = forwarded.split(",")[0]

    conn, db_used = get_write_connection()
    if not conn:
        logger.critical(f"[{APP_ID}] FAILED: master e failover offline para escrita.")
        raise HTTPException(status_code=503, detail="Master e Failover offline")
    
    try:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO registros (nome, ip, data, aceita_compartilhar) VALUES (%s, %s, %s, %s)",
                (nome, client_ip, data, aceita_compartilhar)
            )
            conn.commit()
            logger.info(f"[{APP_ID}] Escrita OK via {db_used}: '{nome}'")
    except psycopg2.errors.ReadOnlySqlTransaction:
        conn.rollback()
        logger.warning(f"[{APP_ID}] db-failover ainda em standby (nao promovido). Aguarde promocao.")
        raise HTTPException(status_code=503, detail="Failover ainda em standby, aguarde promocao")
    except Exception as e:
        conn.rollback()
        logger.error(f"[{APP_ID}] WRITE ERROR via {db_used}: {e}")
        raise HTTPException(status_code=500, detail="Write Failed")
    finally:
        conn.close()
    
    return HTMLResponse("<script>window.location.href='/';</script>")

@app.get("/health")
def health_check():
    return {"status": "ok", "app_id": APP_ID}

# REST API endpoints (Updated for compatibility)
@app.post("/dados")
def create_registro(registro: Registro, request: Request):
    client_ip = request.client.host
    forwarded = request.headers.get("X-Forwarded-For")
    if forwarded: client_ip = forwarded.split(",")[0]

    conn, db_used = get_write_connection()
    if not conn:
        raise HTTPException(status_code=503, detail="Master e Failover offline")
    try:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO registros (nome, ip, data, aceita_compartilhar) VALUES (%s, %s, %s, %s) RETURNING id, nome, ip, data, aceita_compartilhar, criado_em",
                (registro.nome, client_ip, registro.data, registro.aceita_compartilhar)
            )
            new_record = cur.fetchone()
            conn.commit()
            return {"record": new_record, "app_id": APP_ID, "processed_by_db": db_used}
    except psycopg2.errors.ReadOnlySqlTransaction:
        conn.rollback()
        raise HTTPException(status_code=503, detail="Failover ainda em standby, aguarde promocao")
    except Exception as e:
        conn.rollback()
        raise HTTPException(status_code=500, detail=str(e))
    finally:
        conn.close()

@app.get("/dados")
def read_registros(page: int = 1, limit: int = 10):
    conn, db_source = get_read_connection()
    if not conn:
        raise HTTPException(status_code=503, detail="All databases offline")
    try:
        offset = (page - 1) * limit
        with conn.cursor() as cur:
            # Aspect of data: only shared records
            cur.execute("SELECT COUNT(*) as count FROM registros WHERE aceita_compartilhar = TRUE")
            total_count = cur.fetchone()["count"]
            
            cur.execute(
                "SELECT id, nome, ip, data, criado_em FROM registros WHERE aceita_compartilhar = TRUE ORDER BY criado_em DESC LIMIT %s OFFSET %s",
                (limit, offset)
            )
            records = cur.fetchall()
            return {
                "records": records,
                "total": total_count,
                "page": page,
                "limit": limit,
                "app_id": APP_ID,
                "processed_by_db": db_source
            }
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))
    finally:
        conn.close()
