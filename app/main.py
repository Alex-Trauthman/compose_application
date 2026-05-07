import os
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel
import psycopg2
from psycopg2.extras import RealDictCursor
from datetime import datetime

app = FastAPI()

# Environment variables
MASTER_DATABASE_URL = os.getenv("MASTER_DATABASE_URL")
REPLICA_DATABASE_URL = os.getenv("REPLICA_DATABASE_URL")
APP_ID = os.getenv("APP_ID", "unknown")

class Registro(BaseModel):
    data: str

def get_db_connection(url):
    try:
        conn = psycopg2.connect(url, cursor_factory=RealDictCursor)
        return conn
    except Exception as e:
        print(f"Error connecting to database: {e}")
        return None

@app.get("/health")
def health_check():
    return {"status": "ok", "app_id": APP_ID}

@app.post("/dados")
def create_registro(registro: Registro):
    conn = get_db_connection(MASTER_DATABASE_URL)
    if not conn:
        raise HTTPException(status_code=500, detail="Could not connect to master database")
    
    try:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO registros (data) VALUES (%s) RETURNING id, data, criado_em",
                (registro.data,)
            )
            new_record = cur.fetchone()
            conn.commit()
            return {
                "record": new_record,
                "app_id": APP_ID,
                "processed_by_db": "master"
            }
    except Exception as e:
        conn.rollback()
        raise HTTPException(status_code=500, detail=str(e))
    finally:
        conn.close()

@app.get("/dados")
def read_registros():
    conn = get_db_connection(REPLICA_DATABASE_URL)
    if not conn:
        raise HTTPException(status_code=500, detail="Could not connect to replica database")
    
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT id, data, criado_em FROM registros ORDER BY criado_em DESC")
            records = cur.fetchall()
            return {
                "records": records,
                "app_id": APP_ID,
                "processed_by_db": "replica"
            }
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))
    finally:
        conn.close()
